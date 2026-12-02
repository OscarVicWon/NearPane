//! The relay transports the existing encrypted desktop protocol without
//! accessing credentials or screen data. Public traffic uses pinned TLS.
use hbb_common::{
    anyhow::{anyhow, bail, Context},
    base64::{engine::general_purpose::STANDARD, Engine},
    config::Config,
    lan::Endpoint,
    log,
    sodiumoxide::crypto::sign,
    tcp::FramedStream,
    tokio::{
        self,
        io::{copy_bidirectional, duplex, AsyncReadExt, AsyncWriteExt},
        net::TcpStream,
        task::JoinSet,
        time::{sleep, timeout},
    },
    ResultType, Stream,
};
use rustls::{pki_types::{CertificateDer, ServerName}, ClientConfig, RootCertStore};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{net::SocketAddr, sync::{Arc, Mutex}, time::Duration};
use tokio_rustls::{client::TlsStream, TlsConnector};

pub const CONFIG: &str = "nearpane-relay-config";
pub const STATUS: &str = "nearpane-relay-status";
const SUFFIX: &str = ".relay.nearpane.invalid";
const MAX_FRAME: usize = 4096;
const SETUP_TIMEOUT: Duration = Duration::from_secs(12);
const IDLE_TIMEOUT: Duration = Duration::from_secs(35);
const CHALLENGE_PREFIX: &[u8] = b"nearpane-relay-v1-host\0";

static HOST_STATUS: Mutex<&'static str> = Mutex::new("disabled");

#[derive(Deserialize)]
struct RelayConfig {
    address: String,
    token: String,
    ca: String,
    #[serde(default)]
    receive: bool,
}

#[derive(Deserialize)]
struct Reply {
    status: String,
    #[serde(default)]
    nonce: String,
    #[serde(default)]
    peer: String,
}

fn read_config(value: &str) -> ResultType<RelayConfig> {
    if value.len() > MAX_FRAME {
        bail!("Relay configuration is too large");
    }
    let config: RelayConfig =
        serde_json::from_str(value).map_err(|_| anyhow!("Invalid NearPane relay configuration"))?;
    if !crate::lan_devices::valid_fingerprint(&config.token)
        || config.token != config.token.to_ascii_lowercase()
        || !config.address.contains(':')
    {
        bail!("A relay address, port and access key are required");
    }
    Ok(config)
}

pub fn target_for_id(value: &str) -> Option<String> {
    let endpoint = value
        .strip_suffix(":21118")
        .unwrap_or(value);
    let (first, second) = endpoint.strip_suffix(SUFFIX)?.split_once('.')?;
    if first.len() != 32 || second.len() != 32 {
        return None;
    }
    let fingerprint = format!("{first}{second}");
    crate::lan_devices::valid_fingerprint(&fingerprint).then(|| fingerprint.to_ascii_lowercase())
}

fn set_status(state: &'static str) {
    if let Ok(mut status) = HOST_STATUS.lock() {
        *status = state;
    }
}

pub fn status() -> String {
    HOST_STATUS.lock().map(|state| (*state).to_owned()).unwrap_or_default()
}

async fn dial(config: &RelayConfig) -> ResultType<TlsStream<TcpStream>> {
    let endpoint = Endpoint::parse(&config.address)?;
    let ca = STANDARD.decode(&config.ca).context("Invalid relay certificate")?;
    let mut roots = RootCertStore::empty();
    roots.add(CertificateDer::from(ca)).context("Invalid relay certificate")?;
    let tls = ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
        .with_safe_default_protocol_versions()?
        .with_root_certificates(roots)
        .with_no_client_auth();
    let name = ServerName::try_from(endpoint.host().to_owned()).context("Invalid relay host")?;
    let stream = TcpStream::connect(endpoint.authority()).await.context("Cannot reach relay")?;
    stream.set_nodelay(true)?;
    Ok(TlsConnector::from(Arc::new(tls)).connect(name, stream).await
        .context("Relay certificate or TLS connection failed")?)
}

async fn send(stream: &mut TlsStream<TcpStream>, value: Value) -> ResultType<()> {
    let body = serde_json::to_vec(&value)?;
    if body.len() > MAX_FRAME {
        bail!("Relay control frame is too large");
    }
    stream.write_u32(body.len() as u32).await?;
    stream.write_all(&body).await?;
    stream.flush().await?;
    Ok(())
}

async fn receive(stream: &mut TlsStream<TcpStream>) -> ResultType<Reply> {
    let length = stream.read_u32().await? as usize;
    if length == 0 || length > MAX_FRAME {
        bail!("Invalid relay control frame");
    }
    let mut body = vec![0; length];
    stream.read_exact(&mut body).await?;
    Ok(serde_json::from_slice(&body)?)
}

fn framed(stream: TlsStream<TcpStream>) -> ResultType<Stream> {
    let local = stream.get_ref().0.local_addr()?;
    Ok(Stream::from_framed(FramedStream::from(stream, local)))
}

pub async fn connect(target: &str) -> ResultType<Stream> {
    let config = read_config(&crate::ui_interface::get_option(CONFIG))?;
    timeout(SETUP_TIMEOUT, async {
        let mut stream = dial(&config).await?;
        send(&mut stream, json!({
            "version": 1, "action": "join", "token": config.token, "target": target,
        })).await?;
        match receive(&mut stream).await?.status.as_str() {
            "ok" => framed(stream),
            "offline" => bail!("The device is offline on this relay"),
            _ => bail!("The relay rejected the access key"),
        }
    }).await?
}

async fn offer(config: &RelayConfig) -> ResultType<TlsStream<TcpStream>> {
    let mut stream = dial(config).await?;
    let (secret, public) = Config::get_key_pair();
    let key = sign::SecretKey::from_slice(&secret).context("Invalid device identity")?;
    send(&mut stream, json!({
        "version": 1, "action": "host", "token": config.token,
        "target": crate::lan_protocol::fingerprint(&public),
        "public_key": STANDARD.encode(public),
    })).await?;
    let challenge = receive(&mut stream).await?;
    if challenge.status != "challenge" {
        bail!("The relay rejected the access key or device ID");
    }
    let nonce = STANDARD.decode(challenge.nonce)?;
    if nonce.len() != 32 {
        bail!("Invalid relay challenge");
    }
    let transcript = [CHALLENGE_PREFIX, nonce.as_slice()].concat();
    let signature = sign::sign_detached(&transcript, &key);
    send(&mut stream, json!({ "signature": STANDARD.encode(signature.to_bytes()) })).await?;
    if receive(&mut stream).await?.status != "ok" {
        bail!("The relay rejected device registration");
    }
    Ok(stream)
}

async fn serve(server: crate::server::ServerPtr, config: RelayConfig) {
    let mut sessions = JoinSet::new();
    loop {
        while sessions.try_join_next().is_some() {}
        if sessions.len() >= 4 {
            set_status("busy");
            sessions.join_next().await;
        }
        let offered = timeout(SETUP_TIMEOUT, offer(&config)).await;
        let mut stream = match offered {
            Ok(Ok(stream)) => stream,
            _ => {
                set_status("unavailable");
                sleep(Duration::from_secs(4)).await;
                continue;
            }
        };
        set_status("online");
        let reply = match timeout(IDLE_TIMEOUT, receive(&mut stream)).await {
            Ok(Ok(reply)) => reply,
            _ => {
                set_status("unavailable");
                sleep(Duration::from_secs(2)).await;
                continue;
            }
        };
        if reply.status == "expired" {
            continue;
        }
        if reply.status != "paired" || !crate::lan_server::service_ready() {
            continue;
        }
        let Ok(peer) = reply.peer.parse::<SocketAddr>() else {
            continue;
        };
        let allowed = Config::get_option("lan-allowed-networks");
        if !allowed.trim().is_empty()
            && !crate::lan_server::source_allowed_with(peer.ip(), &allowed)
        {
            log::info!("Relay connection rejected by configured allowed networks");
            continue;
        }
        let Ok(local_addr) = stream.get_ref().0.local_addr() else {
            continue;
        };
        // Dropping the relay transport on revocation lets the desktop session
        // observe EOF and complete its normal cleanup.
        let (mut transport, desktop) = duplex(64 * 1024);
        let desktop = Stream::from_framed(FramedStream::from(desktop, local_addr));
        let server = server.clone();
        tokio::spawn(async move {
            if let Err(err) = crate::server::create_lan_connection(server, desktop, peer, false).await {
                log::debug!("Relayed desktop session ended: {err}");
            }
        });
        sessions.spawn(async move {
            if let Err(err) = copy_bidirectional(&mut stream, &mut transport).await {
                log::debug!("Relayed transport closed: {err}");
            }
        });
    }
}

// This supervisor is independent of the LAN listener's restart generation.
pub async fn supervise(server: crate::server::ServerPtr) {
    let mut current = String::new();
    let mut ready = false;
    let mut worker: Option<tokio::task::JoinHandle<()>> = None;
    while !crate::desktop_runtime::is_stopping() {
        let value = Config::get_option(CONFIG);
        let host_ready = crate::lan_server::service_ready();
        if value != current || ready != host_ready {
            if let Some(task) = worker.take() {
                task.abort();
                let _ = task.await;
            }
            current = value;
            ready = host_ready;
            if let Ok(config) = read_config(&current) {
                if config.receive && ready {
                    set_status("registering");
                    worker = Some(tokio::spawn(serve(server.clone(), config)));
                } else if config.receive {
                    set_status("needs_host");
                } else {
                    set_status("disabled");
                }
            } else {
                set_status("disabled");
            }
        }
        sleep(Duration::from_secs(1)).await;
    }
    if let Some(task) = worker {
        task.abort();
    }
    set_status("disabled");
}
