//! Byte-oriented RPC over the core. Every platform binding (C ABI for native, wasm-bindgen for
//! the browser) is a thin wrapper around [`call`], so there is one definition of the API.
//!
//! Request:  `method(u16 LE) | argc(u32 LE) | { len(u32 LE) | bytes }*`
//! Response: `status(u8: 0 ok, 1 error) | count(u32 LE) | { len(u32 LE) | bytes }*`
//! (on error there is one item, a UTF-8 message). Integers inside arguments are little-endian.
//! Objects (devices, in-progress OPAQUE exchanges) live in the core and are named by `u32`
//! handles. See `docs/CORE_API.md` for the method table.

use std::collections::{HashMap, VecDeque};
use std::sync::{LazyLock, Mutex, MutexGuard};

use yap_proto::username;

use crate::auth::{self, LoginInProgress, RegistrationInProgress};
use crate::blob;
use crate::link;
use crate::mls::Device;
use crate::vault;

/// Method ids. Keep in sync with `docs/CORE_API.md` and the Dart client.
pub mod method {
    pub const DEVICE_NEW: u16 = 1;
    pub const DEVICE_IMPORT: u16 = 2;
    pub const DEVICE_EXPORT: u16 = 3;
    pub const DEVICE_FREE: u16 = 4;
    pub const KEY_PACKAGE: u16 = 5;
    pub const CONV_CREATE: u16 = 6;
    pub const CONV_ADD_MEMBERS: u16 = 7;
    pub const CONV_JOIN: u16 = 8;
    pub const CONV_ENCRYPT: u16 = 9;
    pub const CONV_DECRYPT: u16 = 10;
    pub const CONV_APPLY_COMMIT: u16 = 11;
    pub const CONV_EPOCH: u16 = 12;
    pub const CONV_ADD_MEMBERS_STAGED: u16 = 15;
    pub const CONV_COMMIT_CONFIRM: u16 = 16;
    pub const CONV_COMMIT_DISCARD: u16 = 17;
    pub const KEY_PACKAGE_SIGNER: u16 = 18;
    pub const CONV_REMOVE_MEMBERS_STAGED: u16 = 24;
    pub const CONV_ROSTER: u16 = 25;
    pub const CONV_IS_ACTIVE: u16 = 26;
    pub const CONV_EXPORT_SECRET: u16 = 27;
    pub const CONV_DELETE: u16 = 28;
    pub const DEVICE_SIGNER: u16 = 19;
    pub const TYPING_SEAL: u16 = 13;
    pub const TYPING_OPEN: u16 = 14;
    pub const AUTH_REGISTER_START: u16 = 20;
    pub const AUTH_REGISTER_FINISH: u16 = 21;
    pub const AUTH_LOGIN_START: u16 = 22;
    pub const AUTH_LOGIN_FINISH: u16 = 23;
    pub const USERNAME_CANONICALIZE: u16 = 30;
    pub const LINK_KEYPAIR: u16 = 42;
    pub const LINK_SEAL: u16 = 43;
    pub const LINK_OPEN: u16 = 44;
    pub const FINGERPRINT: u16 = 45;
    pub const DERIVE_KEY: u16 = 46;
    pub const VAULT_SEAL: u16 = 40;
    pub const VAULT_OPEN: u16 = 41;
    pub const BLOB_SEAL: u16 = 50;
    pub const BLOB_OPEN: u16 = 51;
    pub const KDF_SLOW: u16 = 52;
}

/// Maximum number of in-flight OPAQUE auth handles (`Obj::Register` / `Obj::Login`) kept in
/// [`REGISTRY`]. When an HTTP `/start` request fails and `*_FINISH` is never called, the oldest
/// abandoned auth handle is evicted once this cap is reached so memory stays bounded while
/// parallel auth flows still work.
const MAX_AUTH_HANDLES: usize = 16;

enum Obj {
    Device(Box<Device>),
    Register(Box<RegistrationInProgress>),
    Login(Box<LoginInProgress>),
}

impl Obj {
    fn is_auth(&self) -> bool {
        matches!(self, Obj::Register(_) | Obj::Login(_))
    }
}

struct Registry {
    next: u32,
    objects: HashMap<u32, Obj>,
    /// Insertion-ordered handles of `Obj::Register` and `Obj::Login` currently in `objects`.
    auth_handles: VecDeque<u32>,
}

impl Registry {
    fn new() -> Self {
        Self {
            next: 1,
            objects: HashMap::new(),
            auth_handles: VecDeque::new(),
        }
    }

    fn insert(&mut self, obj: Obj) -> u32 {
        let is_auth = obj.is_auth();
        if is_auth {
            while self.auth_handles.len() >= MAX_AUTH_HANDLES {
                if let Some(oldest) = self.auth_handles.pop_front() {
                    self.objects.remove(&oldest);
                }
            }
        }
        while self.next == 0 || self.objects.contains_key(&self.next) {
            self.next = self.next.wrapping_add(1);
        }
        let id = self.next;
        self.next = self.next.wrapping_add(1);
        self.objects.insert(id, obj);
        if is_auth {
            self.auth_handles.push_back(id);
        }
        id
    }

    fn remove_auth_handle(&mut self, handle: u32) {
        if let Some(pos) = self.auth_handles.iter().position(|&id| id == handle) {
            self.auth_handles.remove(pos);
        }
    }

    fn take(&mut self, handle: u32) -> Option<Obj> {
        let removed = self.objects.remove(&handle)?;
        if removed.is_auth() {
            self.remove_auth_handle(handle);
        }
        Some(removed)
    }

    fn take_register(&mut self, handle: u32) -> Option<Box<RegistrationInProgress>> {
        if !matches!(self.objects.get(&handle), Some(Obj::Register(_))) {
            return None;
        }
        self.remove_auth_handle(handle);
        match self.objects.remove(&handle) {
            Some(Obj::Register(state)) => Some(state),
            _ => None,
        }
    }

    fn take_login(&mut self, handle: u32) -> Option<Box<LoginInProgress>> {
        if !matches!(self.objects.get(&handle), Some(Obj::Login(_))) {
            return None;
        }
        self.remove_auth_handle(handle);
        match self.objects.remove(&handle) {
            Some(Obj::Login(state)) => Some(state),
            _ => None,
        }
    }
}

static REGISTRY: LazyLock<Mutex<Registry>> = LazyLock::new(|| Mutex::new(Registry::new()));

fn lock_registry() -> MutexGuard<'static, Registry> {
    REGISTRY.lock().unwrap_or_else(|e| e.into_inner())
}

type Items = Vec<Vec<u8>>;
type Res = Result<Items, String>;

fn err<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}

struct Args<'a>(Vec<&'a [u8]>);

impl<'a> Args<'a> {
    fn parse(mut buf: &'a [u8]) -> Result<Self, String> {
        fn take<'a>(buf: &mut &'a [u8], n: usize) -> Result<&'a [u8], String> {
            if buf.len() < n {
                return Err("truncated request".into());
            }
            let (head, tail) = buf.split_at(n);
            *buf = tail;
            Ok(head)
        }
        let argc = u32::from_le_bytes(take(&mut buf, 4)?.try_into().map_err(err)?) as usize;
        let mut args = Vec::with_capacity(argc.min(buf.len() / 4).min(64));
        for _ in 0..argc {
            let len = u32::from_le_bytes(take(&mut buf, 4)?.try_into().map_err(err)?) as usize;
            args.push(take(&mut buf, len)?);
        }
        Ok(Args(args))
    }

    fn bytes(&self, i: usize) -> Result<&'a [u8], String> {
        self.0
            .get(i)
            .copied()
            .ok_or_else(|| format!("missing argument {i}"))
    }

    fn str(&self, i: usize) -> Result<&'a str, String> {
        std::str::from_utf8(self.bytes(i)?).map_err(|_| format!("argument {i} is not UTF-8"))
    }

    fn u32(&self, i: usize) -> Result<u32, String> {
        Ok(u32::from_le_bytes(
            self.bytes(i)?
                .try_into()
                .map_err(|_| format!("argument {i} is not a u32"))?,
        ))
    }

    fn u64(&self, i: usize) -> Result<u64, String> {
        Ok(u64::from_le_bytes(
            self.bytes(i)?
                .try_into()
                .map_err(|_| format!("argument {i} is not a u64"))?,
        ))
    }

    fn key32(&self, i: usize) -> Result<[u8; 32], String> {
        self.bytes(i)?
            .try_into()
            .map_err(|_| format!("argument {i} must be 32 bytes"))
    }
}

/// An error response, for bindings that must report a failure the core could not (a panic).
pub fn error_response(message: &str) -> Vec<u8> {
    encode(1, &[message.as_bytes().to_vec()])
}

fn encode(status: u8, items: &[Vec<u8>]) -> Vec<u8> {
    let total = 1 + 4 + items.iter().map(|item| 4 + item.len()).sum::<usize>();
    let mut out = Vec::with_capacity(total);
    out.push(status);
    out.extend((items.len() as u32).to_le_bytes());
    for item in items {
        out.extend((item.len() as u32).to_le_bytes());
        out.extend(item);
    }
    out
}

fn insert(obj: Obj) -> u32 {
    lock_registry().insert(obj)
}

fn with_device<T>(handle: u32, f: impl FnOnce(&Device) -> Result<T, String>) -> Result<T, String> {
    let reg = lock_registry();
    match reg.objects.get(&handle) {
        Some(Obj::Device(d)) => f(d),
        _ => Err("no such device".into()),
    }
}

fn take(handle: u32) -> Option<Obj> {
    lock_registry().take(handle)
}

fn take_register(handle: u32) -> Option<Box<RegistrationInProgress>> {
    lock_registry().take_register(handle)
}

fn take_login(handle: u32) -> Option<Box<LoginInProgress>> {
    lock_registry().take_login(handle)
}

/// Run one request. Never panics on malformed input; errors come back in the response.
pub fn call(request: &[u8]) -> Vec<u8> {
    let result = (|| -> Res {
        let (m, rest) = request
            .split_first_chunk::<2>()
            .ok_or("truncated request")?;
        dispatch(u16::from_le_bytes(*m), &Args::parse(rest)?)
    })();
    match result {
        Ok(items) => encode(0, &items),
        Err(e) => encode(1, &[e.into_bytes()]),
    }
}

fn dispatch(m: u16, a: &Args<'_>) -> Res {
    use method::*;
    match m {
        DEVICE_NEW => Ok(vec![
            insert(Obj::Device(Box::new(
                Device::new(a.bytes(0)?).map_err(err)?,
            )))
            .to_le_bytes()
            .to_vec(),
        ]),
        DEVICE_IMPORT => {
            let device = Device::import(a.bytes(0)?, &a.key32(1)?).map_err(err)?;
            Ok(vec![
                insert(Obj::Device(Box::new(device))).to_le_bytes().to_vec(),
            ])
        }
        DEVICE_EXPORT => {
            let key = a.key32(1)?;
            with_device(a.u32(0)?, |d| Ok(vec![d.export(&key).map_err(err)?]))
        }
        DEVICE_FREE => {
            take(a.u32(0)?);
            Ok(vec![])
        }
        KEY_PACKAGE => with_device(a.u32(0)?, |d| Ok(vec![d.key_package().map_err(err)?])),
        CONV_CREATE => with_device(a.u32(0)?, |d| {
            d.create_conversation(a.bytes(1)?).map_err(err)?;
            Ok(vec![])
        }),
        // args: handle, group id, then one or more key packages
        CONV_ADD_MEMBERS => with_device(a.u32(0)?, |d| {
            let kps = (2..a.0.len())
                .map(|i| a.bytes(i))
                .collect::<Result<Vec<_>, _>>()?;
            let (commit, welcome) = d.add_members(a.bytes(1)?, &kps).map_err(err)?;
            Ok(vec![commit, welcome])
        }),
        // args: handle, welcome [, expected_group_id]
        CONV_JOIN => with_device(a.u32(0)?, |d| {
            let welcome = a.bytes(1)?;
            let expected = match a.0.len() {
                2 => None,
                3 => Some(a.bytes(2)?),
                _ => return Err("CONV_JOIN expects 2 or 3 arguments".into()),
            };
            Ok(vec![d.join_expected(welcome, expected).map_err(err)?])
        }),
        CONV_ENCRYPT => with_device(a.u32(0)?, |d| {
            Ok(vec![d.encrypt(a.bytes(1)?, a.bytes(2)?).map_err(err)?])
        }),
        // result: plaintext, sender identity (`username/device-id`)
        CONV_DECRYPT => with_device(a.u32(0)?, |d| {
            let out = d.decrypt(a.bytes(1)?, a.bytes(2)?).map_err(err)?;
            Ok(vec![out.plaintext, out.sender])
        }),
        CONV_APPLY_COMMIT => with_device(a.u32(0)?, |d| {
            d.apply_commit(a.bytes(1)?, a.bytes(2)?).map_err(err)?;
            Ok(vec![])
        }),
        CONV_EPOCH => with_device(a.u32(0)?, |d| {
            Ok(vec![
                d.epoch(a.bytes(1)?).map_err(err)?.to_le_bytes().to_vec(),
            ])
        }),
        // args: handle, group id, key package... ; builds a commit WITHOUT applying it
        CONV_ADD_MEMBERS_STAGED => with_device(a.u32(0)?, |d| {
            let kps = (2..a.0.len())
                .map(|i| a.bytes(i))
                .collect::<Result<Vec<_>, _>>()?;
            let (commit, welcome) = d.add_members_staged(a.bytes(1)?, &kps).map_err(err)?;
            Ok(vec![commit, welcome])
        }),
        CONV_COMMIT_CONFIRM => with_device(a.u32(0)?, |d| {
            d.confirm_pending(a.bytes(1)?).map_err(err)?;
            Ok(vec![])
        }),
        CONV_COMMIT_DISCARD => with_device(a.u32(0)?, |d| {
            d.discard_pending(a.bytes(1)?).map_err(err)?;
            Ok(vec![])
        }),
        KEY_PACKAGE_SIGNER => Ok(vec![
            crate::mls::key_package_signer(a.bytes(0)?).map_err(err)?,
        ]),
        DEVICE_SIGNER => with_device(a.u32(0)?, |d| Ok(vec![d.signer_public()])),
        LINK_KEYPAIR => {
            let (secret, public) = link::keypair();
            Ok(vec![secret.to_vec(), public.to_vec()])
        }
        LINK_SEAL => {
            let public: [u8; 32] = a
                .bytes(0)?
                .try_into()
                .map_err(|_| "public key must be 32 bytes".to_string())?;
            Ok(vec![link::seal(&public, a.bytes(1)?).map_err(err)?])
        }
        LINK_OPEN => Ok(vec![link::open(&a.key32(0)?, a.bytes(1)?).map_err(err)?]),
        FINGERPRINT => Ok(vec![
            link::fingerprint(a.bytes(0)?, a.bytes(1)?).into_bytes(),
        ]),
        // args: handle, group id, seq (u64), mode (1 byte), text
        TYPING_SEAL => with_device(a.u32(0)?, |d| {
            let mode = *a.bytes(3)?.first().ok_or("missing typing mode")?;
            Ok(vec![
                d.typing_seal(a.bytes(1)?, a.u64(2)?, mode, a.str(4)?)
                    .map_err(err)?,
            ])
        }),
        // result: seq (u64 LE), mode (1 byte), text, sender identity (`username/device-id`)
        TYPING_OPEN => with_device(a.u32(0)?, |d| {
            let f = d.typing_open(a.bytes(1)?, a.bytes(2)?).map_err(err)?;
            Ok(vec![
                f.seq.to_le_bytes().to_vec(),
                vec![f.mode],
                f.text.into_bytes(),
                f.sender,
            ])
        }),
        // args: handle, group id, identity prefix... ; builds a Remove commit WITHOUT applying it
        CONV_REMOVE_MEMBERS_STAGED => with_device(a.u32(0)?, |d| {
            let prefixes = (2..a.0.len())
                .map(|i| a.bytes(i))
                .collect::<Result<Vec<_>, _>>()?;
            Ok(vec![
                d.remove_members_staged(a.bytes(1)?, &prefixes)
                    .map_err(err)?,
            ])
        }),
        // result per device: leaf (u32 LE), identity, signature key (three items each)
        CONV_ROSTER => with_device(a.u32(0)?, |d| {
            let mut out = vec![];
            for e in d.roster(a.bytes(1)?).map_err(err)? {
                out.push(e.leaf.to_le_bytes().to_vec());
                out.push(e.identity);
                out.push(e.signature_key);
            }
            Ok(out)
        }),
        CONV_IS_ACTIVE => with_device(a.u32(0)?, |d| {
            Ok(vec![vec![d.is_active(a.bytes(1)?).map_err(err)? as u8]])
        }),
        // args: handle, group id, label, context, length (u32)
        CONV_EXPORT_SECRET => with_device(a.u32(0)?, |d| {
            Ok(vec![
                d.export_secret(a.bytes(1)?, a.str(2)?, a.bytes(3)?, a.u32(4)? as usize)
                    .map_err(err)?,
            ])
        }),
        CONV_DELETE => with_device(a.u32(0)?, |d| {
            d.delete_conversation(a.bytes(1)?).map_err(err)?;
            Ok(vec![])
        }),
        AUTH_REGISTER_START => {
            let (request, state) = auth::register_start(a.bytes(0)?).map_err(err)?;
            Ok(vec![
                insert(Obj::Register(Box::new(state)))
                    .to_le_bytes()
                    .to_vec(),
                request,
            ])
        }
        AUTH_REGISTER_FINISH => match take_register(a.u32(0)?) {
            Some(state) => {
                let upload = auth::register_finish(
                    *state,
                    a.bytes(1)?,
                    a.bytes(2)?,
                    a.bytes(3)?,
                    a.bytes(4)?,
                )
                .map_err(err)?;
                Ok(vec![upload])
            }
            None => Err("no such registration".into()),
        },
        AUTH_LOGIN_START => {
            let (request, state) = auth::login_start(a.bytes(0)?).map_err(err)?;
            Ok(vec![
                insert(Obj::Login(Box::new(state))).to_le_bytes().to_vec(),
                request,
            ])
        }
        AUTH_LOGIN_FINISH => match take_login(a.u32(0)?) {
            Some(state) => {
                let out =
                    auth::login_finish(*state, a.bytes(1)?, a.bytes(2)?, a.bytes(3)?, a.bytes(4)?)
                        .map_err(err)?;
                Ok(vec![out.finalization, out.session_key])
            }
            None => Err("no such login".into()),
        },
        USERNAME_CANONICALIZE => username::canonicalize(a.str(0)?)
            .map(|n| vec![n.into_bytes()])
            .map_err(|e| e.message().to_string()),
        // args: secret, label
        DERIVE_KEY => Ok(vec![vault::derive_key(a.bytes(0)?, a.bytes(1)?).to_vec()]),
        // args: secret, salt (at least 8 bytes): Argon2id, 32 bytes (see vault::kdf_slow)
        KDF_SLOW => Ok(vec![vault::kdf_slow(a.bytes(0)?, a.bytes(1)?)?.to_vec()]),
        // args: key32, context, plaintext / sealed
        VAULT_SEAL => Ok(vec![vault::seal(&a.key32(0)?, a.bytes(1)?, a.bytes(2)?)]),
        VAULT_OPEN => Ok(vec![
            vault::open(&a.key32(0)?, a.bytes(1)?, a.bytes(2)?).map_err(err)?,
        ]),
        // args: key32, plaintext file / sealed file
        BLOB_SEAL => Ok(vec![blob::seal(&a.key32(0)?, a.bytes(1)?)]),
        BLOB_OPEN => Ok(vec![blob::open(&a.key32(0)?, a.bytes(1)?).map_err(err)?]),
        other => Err(format!("unknown method {other}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn encode_request(m: u16, args: &[&[u8]]) -> Vec<u8> {
        let mut req = m.to_le_bytes().to_vec();
        req.extend((args.len() as u32).to_le_bytes());
        for a in args {
            req.extend((a.len() as u32).to_le_bytes());
            req.extend(*a);
        }
        req
    }

    fn decode_response(resp: &[u8]) -> Result<Vec<Vec<u8>>, String> {
        let count = u32::from_le_bytes(resp[1..5].try_into().unwrap()) as usize;
        let mut items = Vec::with_capacity(count);
        let mut at = 5;
        for _ in 0..count {
            let len = u32::from_le_bytes(resp[at..at + 4].try_into().unwrap()) as usize;
            items.push(resp[at + 4..at + 4 + len].to_vec());
            at += 4 + len;
        }
        if resp[0] == 0 {
            Ok(items)
        } else {
            Err(String::from_utf8(items.remove(0)).unwrap())
        }
    }

    #[test]
    fn garbage_requests_return_errors_not_panics() {
        for req in [
            &[][..],
            &[1],
            &[1, 0, 255, 255, 255, 255],
            &[99, 0, 0, 0, 0, 0],
            &[5, 0, 1, 0, 0, 0, 200, 0, 0, 0],
        ] {
            let resp = call(req);
            assert_eq!(resp[0], 1, "request {req:?} should be an error");
        }
    }

    #[test]
    fn args_parse_borrows_input_slices_without_copying() {
        let key = [42u8; 32];
        let payload = vec![7u8; 4096];
        let req = encode_request(method::BLOB_SEAL, &[&key, &payload]);
        let body = &req[2..];
        let parsed = Args::parse(body).unwrap();
        let arg0 = parsed.bytes(0).unwrap();
        let arg1 = parsed.bytes(1).unwrap();
        assert_eq!(arg0, &key);
        assert_eq!(arg1, payload.as_slice());
        // Zero-copy check: both borrowed slices point directly inside `body`.
        assert!(body.as_ptr_range().contains(&arg0.as_ptr()));
        assert!(body.as_ptr_range().contains(&arg1.as_ptr()));
    }

    #[test]
    fn registry_caps_leaked_auth_handles_without_evicting_devices() {
        let mut reg = Registry::new();
        let dev_id = reg.insert(Obj::Device(Box::new(Device::new(b"alice/phone").unwrap())));

        // Fill up to the cap with a mix of Register and Login handles: all remain live.
        let mut ids = Vec::new();
        for i in 0..MAX_AUTH_HANDLES {
            let obj = if i % 2 == 0 {
                Obj::Register(Box::new(auth::register_start(b"pw").unwrap().1))
            } else {
                Obj::Login(Box::new(auth::login_start(b"pw").unwrap().1))
            };
            ids.push(reg.insert(obj));
        }
        assert_eq!(reg.auth_handles.len(), MAX_AUTH_HANDLES);
        assert!(reg.objects.contains_key(&dev_id));
        for &id in &ids {
            assert!(reg.objects.contains_key(&id));
        }

        // Inserting more abandoned auth handles evicts the oldest auth handles FIFO,
        // keeping the total bounded at MAX_AUTH_HANDLES while never evicting devices.
        let overflow = 5;
        let mut extra = Vec::new();
        for _ in 0..overflow {
            let obj = Obj::Login(Box::new(auth::login_start(b"pw").unwrap().1));
            extra.push(reg.insert(obj));
        }
        assert_eq!(reg.auth_handles.len(), MAX_AUTH_HANDLES);
        assert!(matches!(reg.objects.get(&dev_id), Some(Obj::Device(_))));
        for &evicted in &ids[..overflow] {
            assert!(!reg.objects.contains_key(&evicted));
        }
        for &kept in ids[overflow..].iter().chain(&extra) {
            assert!(reg.objects.contains_key(&kept));
        }

        // Passing a device handle to take_register / take_login fails without removing it.
        assert!(reg.take_register(dev_id).is_none());
        assert!(reg.take_login(dev_id).is_none());
        assert!(matches!(reg.objects.get(&dev_id), Some(Obj::Device(_))));

        // Taking an auth handle frees a slot from both `objects` and `auth_handles`.
        let popped = extra.pop().unwrap();
        assert!(reg.take_login(popped).is_some());
        assert_eq!(reg.auth_handles.len(), MAX_AUTH_HANDLES - 1);
        assert!(reg.take_login(popped).is_none());
    }

    #[test]
    fn api_evicts_abandoned_auth_handles_and_preserves_devices() {
        let dev_resp = decode_response(&call(&encode_request(
            method::DEVICE_NEW,
            &[b"alice/evict-test"],
        )))
        .unwrap();
        let dev_handle = &dev_resp[0];

        let mut abandoned = Vec::new();
        for _ in 0..MAX_AUTH_HANDLES + 3 {
            let r = decode_response(&call(&encode_request(method::AUTH_LOGIN_START, &[b"pw"])))
                .unwrap();
            abandoned.push(r[0].clone());
        }

        // The oldest 3 handles were evicted; trying to finish them fails cleanly.
        for old in &abandoned[..3] {
            let err = decode_response(&call(&encode_request(
                method::AUTH_LOGIN_FINISH,
                &[old, b"pw", b"alice", b"srv", b"bad"],
            )))
            .unwrap_err();
            assert_eq!(err, "no such login");
        }

        // The device handle is untouched and still usable.
        let signer =
            decode_response(&call(&encode_request(method::DEVICE_SIGNER, &[dev_handle]))).unwrap();
        assert!(!signer[0].is_empty());
        decode_response(&call(&encode_request(method::DEVICE_FREE, &[dev_handle]))).unwrap();
    }

    #[cfg(panic = "unwind")]
    #[test]
    fn api_recovers_after_registry_mutex_is_poisoned() {
        let poisoned = std::panic::catch_unwind(|| {
            let _guard = REGISTRY.lock().unwrap_or_else(|e| e.into_inner());
            panic!("simulated panic while holding REGISTRY lock");
        });
        assert!(poisoned.is_err());
        assert!(REGISTRY.is_poisoned());

        // Subsequent API calls must recover cleanly instead of bricking the registry.
        let dev_resp = decode_response(&call(&encode_request(
            method::DEVICE_NEW,
            &[b"alice/recovered"],
        )))
        .unwrap();
        let handle = &dev_resp[0];
        let signer =
            decode_response(&call(&encode_request(method::DEVICE_SIGNER, &[handle]))).unwrap();
        assert!(!signer[0].is_empty());
        decode_response(&call(&encode_request(method::DEVICE_FREE, &[handle]))).unwrap();
    }
}
