use hbb_common::{
    anyhow::{anyhow, bail, Context},
    config::Config,
    log,
    sodiumoxide::crypto::sign,
    tokio::sync::oneshot,
    ResultType,
};
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use std::{
    collections::{BTreeMap, VecDeque},
    fs::{self, OpenOptions},
    io::{self, Write},
    sync::{Mutex, MutexGuard},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

pub(crate) const APPROVAL_TIMEOUT: Duration = Duration::from_secs(90);
const RESUME_WINDOW: Duration = Duration::from_secs(45);
const MAX_PENDING: usize = 6;
const MAX_TRUSTED: usize = 64;
const MAX_SESSIONS: usize = 64;
const MAX_HISTORY: usize = 30;
const TRUST_FILE: &str = "web-trusted-browsers.json";
const HISTORY_FILE: &str = "web-access-history.json";
pub(crate) const RESUME_REJECTED: &str = "Browser session can no longer be resumed";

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
    reply: oneshot::Sender<Option<BrowserApproval>>,
}

pub(crate) struct BrowserApproval {
    browser: TrustedBrowser,
    once: bool,
    from_allowlist: bool,
}

pub(crate) struct BrowserSession {
    pub token: String,
    key: String,
    owner: i32,
}

struct Session {
    approval: BrowserApproval,
    revision: u64,
    owner: i32,
    expires: Instant,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum AccessResult {
    Connected,
    ApprovedOnce,
    ApprovedTrusted,
    Declined,
    Revoked,
}

#[derive(Serialize, Deserialize)]
struct AccessEvent {
    name: String,
    address: String,
    time: u64,
    result: AccessResult,
}

#[derive(Default)]
struct TrustState {
    trusted: BTreeMap<String, TrustedBrowser>,
    pending: BTreeMap<String, Request>,
    sessions: BTreeMap<String, Session>,
    history: VecDeque<AccessEvent>,
}

impl TrustState {
    fn is_trusted(&self, browser: &TrustedBrowser) -> bool {
        self.trusted
            .get(&browser.id)
            .is_some_and(|stored| stored.grant == browser.grant)
    }

    fn grant_valid(&self, approval: &BrowserApproval) -> bool {
        approval.once || self.is_trusted(&approval.browser)
    }

    fn session_for_owner(&self, lease: &BrowserSession, revision: u64) -> Option<&Session> {
        self.sessions.get(&lease.key).filter(|session| {
            session.owner == lease.owner
                && session.revision == revision
                && self.grant_valid(&session.approval)
        })
    }

    fn resume(
        &mut self,
        id: &str,
        token: &str,
        owner: i32,
        revision: u64,
        now: Instant,
    ) -> Option<BrowserSession> {
        let key = crate::lan_protocol::fingerprint(token.as_bytes());
        let session = self.sessions.get(&key)?;
        if session.approval.browser.id != id
            || session.revision != revision
            || session.expires <= now
            || !self.grant_valid(&session.approval)
        {
            return None;
        }
        if let Some(session) = self.sessions.get_mut(&key) {
            session.owner = owner;
            session.expires = now + RESUME_WINDOW;
        }
        Some(BrowserSession {
            token: token.to_owned(),
            key,
            owner,
        })
    }

    fn record(&mut self, browser: &TrustedBrowser, result: AccessResult) {
        let time = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        self.history.push_front(AccessEvent {
            name: browser.name.clone(),
            address: browser.address.clone(),
            time,
            result,
        });
        self.history.truncate(MAX_HISTORY);
        if let Err(err) = save(HISTORY_FILE, &self.history) {
            log::warn!("Could not save browser access history: {err}");
        }
    }
}

lazy_static::lazy_static! {
static ref STATE: Mutex<TrustState> = Mutex::new(TrustState {
    trusted: load(TRUST_FILE),
    history: load(HISTORY_FILE),
    ..Default::default()
});
}

fn load<T: DeserializeOwned + Default>(file: &str) -> T {
    let loaded: ResultType<T> = (|| Ok(serde_json::from_slice(&fs::read(Config::path(file))?)?))();
    loaded.unwrap_or_else(|err| {
        if !err
            .downcast_ref::<io::Error>()
            .is_some_and(|err| err.kind() == io::ErrorKind::NotFound)
        {
            log::warn!("Could not load {file}: {err}");
        }
        T::default()
    })
}

fn state() -> ResultType<MutexGuard<'static, TrustState>> {
    STATE
        .lock()
        .map_err(|_| anyhow!("Web browser trust state is unavailable"))
}

fn random_id() -> String {
    crate::lan_protocol::fingerprint(&hbb_common::sodiumoxide::randombytes::randombytes(32))
}

fn save(filename: &str, value: &impl Serialize) -> ResultType<()> {
    let path = Config::path(filename);
    let temp_path = path.with_extension(format!("{}.tmp", random_id()));
    let bytes = serde_json::to_vec(value)?;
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
        return Err(err).with_context(|| format!("Could not save {filename}"));
    }
    Ok(())
}

pub(crate) struct PendingApproval {
    id: String,
    pub code: String,
    pub reply: oneshot::Receiver<Option<BrowserApproval>>,
}

impl Drop for PendingApproval {
    fn drop(&mut self) {
        if let Ok(mut state) = state() {
            state.pending.remove(&self.id);
        }
    }
}

pub(crate) enum Admission {
    Trusted(BrowserApproval),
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
    if let Some(mut browser) = state.trusted.get(&id).cloned() {
        browser.address = address;
        return Ok(Admission::Trusted(BrowserApproval {
            browser,
            once: false,
            from_allowlist: true,
        }));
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

pub(crate) fn begin_session(
    approval: BrowserApproval,
    owner: i32,
    revision: u64,
) -> ResultType<BrowserSession> {
    let mut state = state()?;
    if !is_enabled()
        || revision != Config::get_credential_revision()
        || !state.grant_valid(&approval)
    {
        bail!("Browser approval is no longer valid");
    }
    let now = Instant::now();
    state
        .sessions
        .retain(|_, session| session.revision == revision && session.expires > now);
    if state.sessions.len() >= MAX_SESSIONS {
        bail!("Browser access is busy. Try again shortly.");
    }
    let token = random_id();
    let key = crate::lan_protocol::fingerprint(token.as_bytes());
    if approval.from_allowlist {
        state.record(&approval.browser, AccessResult::Connected);
    }
    state.sessions.insert(
        key.clone(),
        Session {
            approval,
            revision,
            owner,
            expires: now + RESUME_WINDOW,
        },
    );
    Ok(BrowserSession { token, key, owner })
}

pub(crate) fn resume_session(
    id: &str,
    token: &str,
    owner: i32,
    revision: u64,
) -> Option<BrowserSession> {
    if token.len() != 64 || !is_enabled() || revision != Config::get_credential_revision() {
        return None;
    }
    state()
        .ok()?
        .resume(id, token, owner, revision, Instant::now())
}

impl BrowserSession {
    pub(crate) fn logical_id(&self) -> &str {
        &self.key
    }

    pub(crate) fn is_current(&self, received: bool) -> bool {
        let Ok(mut state) = state() else {
            return false;
        };
        if !is_enabled()
            || state
                .session_for_owner(self, Config::get_credential_revision())
                .is_none()
        {
            return false;
        }
        if received {
            if let Some(session) = state.sessions.get_mut(&self.key) {
                session.expires = Instant::now() + RESUME_WINDOW;
            }
        }
        true
    }

    pub(crate) fn end(&self) {
        if let Ok(mut state) = state() {
            if state
                .sessions
                .get(&self.key)
                .is_some_and(|session| session.owner == self.owner)
            {
                state.sessions.remove(&self.key);
            }
        }
    }
}

pub(crate) fn reset_sessions() {
    if let Ok(mut state) = state() {
        state.sessions.clear();
        state.pending.clear();
    }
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
        "history": state.history.iter().take(MAX_HISTORY).collect::<Vec<_>>(),
    })
}

pub(crate) fn manage(action: &str, id: &str) -> ResultType<()> {
    let mut state = state()?;
    match action {
        "allow" | "allow-once" | "deny" => {
            let request = state
                .pending
                .get(id)
                .filter(|request| !request.reply.is_closed() && request.expires > Instant::now())
                .ok_or_else(|| anyhow!("This browser request has expired"))?;
            let browser = request.browser.clone();
            if action != "deny" {
                if !is_enabled() || request.credential_revision != Config::get_credential_revision()
                {
                    bail!("Browser access or the host credentials changed");
                }
            }
            if action == "allow" {
                if state.trusted.len() >= MAX_TRUSTED {
                    bail!("The browser allowlist is full");
                }
                let mut updated = state.trusted.clone();
                updated.insert(browser.id.clone(), browser.clone());
                save(TRUST_FILE, &updated)?;
                state.trusted = updated;
            }
            if let Some(request) = state.pending.remove(id) {
                let result = match action {
                    "allow" => AccessResult::ApprovedTrusted,
                    "allow-once" => AccessResult::ApprovedOnce,
                    _ => AccessResult::Declined,
                };
                state.record(&browser, result);
                let approval = (action != "deny").then_some(BrowserApproval {
                    browser,
                    once: action == "allow-once",
                    from_allowlist: false,
                });
                let _ = request.reply.send(approval);
            }
        }
        "revoke" => {
            let mut updated = state.trusted.clone();
            if let Some(browser) = updated.remove(id) {
                save(TRUST_FILE, &updated)?;
                state.trusted = updated;
                state
                    .sessions
                    .retain(|_, session| session.approval.browser.id != id);
                state.record(&browser, AccessResult::Revoked);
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

    #[test]
    fn single_session_resume_checks_identity_revision_expiry_and_owner() {
        let mut state = TrustState::default();
        let token = "one_page";
        let key = crate::lan_protocol::fingerprint(token.as_bytes());
        let now = Instant::now();
        state.sessions.insert(
            key.clone(),
            Session {
                approval: BrowserApproval {
                    browser: TrustedBrowser {
                        id: "safari".into(),
                        name: "Safari".into(),
                        address: "192.168.1.4".into(),
                        grant: "local".into(),
                    },
                    once: true,
                    from_allowlist: false,
                },
                revision: 3,
                owner: 100,
                expires: now + RESUME_WINDOW,
            },
        );
        assert!(state.resume("other", token, 101, 3, now).is_none());
        assert!(state.resume("safari", "other_page", 101, 3, now).is_none());
        assert!(state.resume("safari", token, 101, 2, now).is_none());
        assert!(state
            .resume("safari", token, 101, 3, now + RESUME_WINDOW)
            .is_none());
        let old = BrowserSession {
            token: token.into(),
            key,
            owner: 100,
        };
        let resumed = state.resume("safari", token, 101, 3, now).unwrap();
        assert!(state.session_for_owner(&old, 3).is_none());
        assert!(state.session_for_owner(&resumed, 3).is_some());
        assert!(state.trusted.is_empty());
    }
}
