use hbb_common::{
    anyhow::{anyhow, bail, Context},
    config::Config,
    log,
    sodiumoxide::crypto::sign,
    tokio::sync::oneshot,
    ResultType,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    fs::{self, OpenOptions},
    io::{self, Write},
    sync::{Mutex, MutexGuard},
    time::{Duration, Instant},
};

pub(crate) const APPROVAL_TIMEOUT: Duration = Duration::from_secs(90);
const MAX_PENDING: usize = 6;
const MAX_TRUSTED: usize = 64;
const TRUST_FILE: &str = "web-trusted-browsers.json";

pub(crate) fn verify_browser_proof(
    key: &[u8],
    proof: &[u8],
    challenge: &[u8; 32],
) -> Option<String> {
    let public_key = sign::PublicKey::from_slice(key)?;
    if proof.len() != sign::SIGNATUREBYTES + challenge.len() {
        return None;
    }
    if sign::verify(proof, &public_key).ok()?.as_slice() != challenge {
        return None;
    }
    Some(crate::lan_protocol::fingerprint(key))
}

#[derive(Clone, Serialize, Deserialize)]
pub(crate) struct TrustedBrowser {
    id: String,
    name: String,
    address: String,
    grant: String,
}

struct Request {
    browser: TrustedBrowser,
    code: String,
    expires: Instant,
    credential_revision: u64,
    reply: oneshot::Sender<Option<TrustedBrowser>>,
}

#[derive(Default)]
struct TrustState {
    trusted: BTreeMap<String, TrustedBrowser>,
    pending: BTreeMap<String, Request>,
}

impl TrustState {
    fn is_trusted(&self, browser: &TrustedBrowser) -> bool {
        self.trusted
            .get(&browser.id)
            .is_some_and(|stored| stored.grant == browser.grant)
    }
}

lazy_static::lazy_static! {
static ref STATE: Mutex<TrustState> = {
    let trusted = match fs::read(Config::path(TRUST_FILE)) {
        Ok(bytes) => serde_json::from_slice(&bytes).unwrap_or_else(|err| {
            log::error!("Could not read web browser trust list: {err}");
            BTreeMap::new()
        }),
        Err(err) if err.kind() == io::ErrorKind::NotFound => BTreeMap::new(),
        Err(err) => {
            log::error!("Could not open web browser trust list: {err}");
            BTreeMap::new()
        }
    };
    Mutex::new(TrustState { trusted, pending: BTreeMap::new() })
};
}

fn state() -> ResultType<MutexGuard<'static, TrustState>> {
    STATE
        .lock()
        .map_err(|_| anyhow!("Web browser trust state is unavailable"))
}

fn random_id() -> String {
    crate::lan_protocol::fingerprint(&hbb_common::sodiumoxide::randombytes::randombytes(32))
}

fn save(trusted: &BTreeMap<String, TrustedBrowser>) -> ResultType<()> {
    let path = Config::path(TRUST_FILE);
    let temp_path = path.with_extension(format!("{}.tmp", random_id()));
    let bytes = serde_json::to_vec(trusted)?;
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(&temp_path)?;
    let result = file.write_all(&bytes).and_then(|()| file.sync_all());
    drop(file);
    if let Err(err) = result.and_then(|()| fs::rename(&temp_path, &path)) {
        if let Err(cleanup) = fs::remove_file(&temp_path) {
            log::debug!("Could not remove temporary browser trust list: {cleanup}");
        }
        return Err(err).context("Could not save the web browser trust list");
    }
    Ok(())
}

pub(crate) struct PendingApproval {
    id: String,
    pub code: String,
    pub reply: oneshot::Receiver<Option<TrustedBrowser>>,
}

impl Drop for PendingApproval {
    fn drop(&mut self) {
        if let Ok(mut state) = state() {
            state.pending.remove(&self.id);
        }
    }
}

pub(crate) enum Admission {
    Trusted(TrustedBrowser),
    Pending(PendingApproval),
}

pub(crate) fn admit(
    id: String,
    name: &str,
    address: String,
    revision: u64,
) -> ResultType<Admission> {
    if !is_enabled() || revision != Config::get_credential_revision() {
        bail!("Browser access or the host credentials changed");
    }
    let mut state = state()?;
    if let Some(browser) = state.trusted.get(&id) {
        return Ok(Admission::Trusted(browser.clone()));
    }
    state
        .pending
        .retain(|_, request| !request.reply.is_closed() && request.expires > Instant::now());
    if state.pending.len() >= MAX_PENDING
        || state
            .pending
            .values()
            .any(|request| request.browser.id == id)
    {
        bail!("Browser approval is busy. Try again shortly.");
    }
    if state.trusted.len() >= MAX_TRUSTED {
        bail!("The browser allowlist is full. Remove a browser on the host.");
    }
    let grant = random_id();
    let mut code_bytes = [0u8; 4];
    hbb_common::sodiumoxide::randombytes::randombytes_into(&mut code_bytes);
    let code = format!("{:06}", u32::from_le_bytes(code_bytes) % 1_000_000);
    let label: String = name
        .chars()
        .filter(|ch| !ch.is_control())
        .take(64)
        .collect();
    let browser = TrustedBrowser {
        id,
        name: if label.trim().is_empty() {
            "Browser".into()
        } else {
            label
        },
        address,
        grant: grant.clone(),
    };
    let (send, reply) = oneshot::channel();
    state.pending.insert(
        grant.clone(),
        Request {
            browser,
            code: code.clone(),
            expires: Instant::now() + APPROVAL_TIMEOUT,
            credential_revision: revision,
            reply: send,
        },
    );
    drop(state);
    #[cfg(feature = "flutter")]
    {
        let _ = crate::flutter::push_global_event(
            crate::flutter::APP_TYPE_MAIN,
            r#"{"name":"web_approval_pending"}"#.to_owned(),
        );
    }
    Ok(Admission::Pending(PendingApproval {
        id: grant,
        code,
        reply,
    }))
}

pub(crate) fn is_trusted(browser: &TrustedBrowser) -> bool {
    is_enabled() && state().is_ok_and(|state| state.is_trusted(browser))
}

fn is_enabled() -> bool {
    Config::get_option("web-access-enabled") == "Y" && crate::lan_server::service_ready()
}

pub(crate) fn snapshot() -> serde_json::Value {
    let Ok(state) = state() else {
        return serde_json::Value::Null;
    };
    serde_json::json!({
        "pending": state.pending.iter().filter(|(_, request)| !request.reply.is_closed() && request.expires > Instant::now()).map(|(id, request)| {
            serde_json::json!({"id": id, "name": request.browser.name, "address": request.browser.address, "code": request.code})
        }).collect::<Vec<_>>(),
        "trusted": state.trusted.values().map(|browser| {
            serde_json::json!({"id": browser.id, "name": browser.name, "address": browser.address})
        }).collect::<Vec<_>>(),
    })
}

pub(crate) fn manage(action: &str, id: &str) -> ResultType<()> {
    let mut state = state()?;
    match action {
        "allow" | "deny" => {
            let request = state
                .pending
                .get(id)
                .filter(|request| !request.reply.is_closed() && request.expires > Instant::now())
                .ok_or_else(|| anyhow!("This browser request has expired"))?;
            let browser = request.browser.clone();
            if action == "allow" {
                if !is_enabled() || request.credential_revision != Config::get_credential_revision()
                {
                    bail!("Browser access or the host credentials changed");
                }
                if state.trusted.len() >= MAX_TRUSTED {
                    bail!("The browser allowlist is full");
                }
                let mut updated = state.trusted.clone();
                updated.insert(browser.id.clone(), browser.clone());
                save(&updated)?;
                state.trusted = updated;
            }
            if let Some(request) = state.pending.remove(id) {
                let _ = request.reply.send((action == "allow").then_some(browser));
            }
        }
        "revoke" => {
            let mut updated = state.trusted.clone();
            if updated.remove(id).is_some() {
                save(&updated)?;
                state.trusted = updated;
            }
        }
        _ => bail!("Unknown browser trust action"),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn proof_is_bound_to_one_key_and_one_connection() {
        hbb_common::sodiumoxide::init().unwrap();
        let (key, secret) = sign::gen_keypair();
        let (other, _) = sign::gen_keypair();
        let challenge = [1; 32];
        let proof = sign::sign(&challenge, &secret);
        assert_eq!(
            verify_browser_proof(&key.0, &proof, &challenge),
            Some(crate::lan_protocol::fingerprint(&key.0))
        );
        assert_eq!(verify_browser_proof(&key.0, &proof, &[2; 32]), None);
        assert_eq!(verify_browser_proof(&other.0, &proof, &challenge), None);
        assert_eq!(verify_browser_proof(&key.0, &proof[..63], &challenge), None);
    }

    #[test]
    fn revocation_invalidates_an_existing_session_after_reapproval() {
        let mut state = TrustState::default();
        let original = TrustedBrowser {
            id: "one_browser".into(),
            name: "Safari".into(),
            address: "192.168.1.4".into(),
            grant: "first".into(),
        };
        assert!(!state.is_trusted(&original));
        state.trusted.insert(original.id.clone(), original.clone());
        assert!(state.is_trusted(&original));
        state.trusted.remove(&original.id);
        assert!(!state.is_trusted(&original));
        let approved_again = TrustedBrowser {
            grant: "second".into(),
            ..original.clone()
        };
        state
            .trusted
            .insert(approved_again.id.clone(), approved_again.clone());
        assert!(!state.is_trusted(&original));
        assert!(state.is_trusted(&approved_again));
    }
}
