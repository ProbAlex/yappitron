//! MLS (RFC 9420) wrapper. A 1:1 chat is a two-member group; each device is its own member.
//!
//! A [`Device`] owns all key material and MLS state. Conversations are addressed by group id
//! and loaded from the device's storage on every call, so the whole state can be exported to
//! an encrypted blob ([`Device::export`]) and restored later ([`Device::import`]).

use openmls::prelude::tls_codec::{Deserialize as _, Serialize as _};
use openmls::prelude::*;
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::{MemoryStorage, OpenMlsRustCrypto};
use std::collections::HashMap;
use std::sync::Mutex;

/// MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519
pub const CIPHERSUITE: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;

/// Label used when deriving the live-typing key from the group's exporter secret.
pub const TYPING_KEY_LABEL: &str = "yappitron typing v1";

const BLOB_MAGIC: &[u8] = b"YAPD1";
const BLOB_AAD: &[u8] = b"yappitron-device-v1";

#[derive(Debug)]
pub enum Error {
    Mls(String),
    Codec(String),
    UnexpectedMessage(&'static str),
    NoSuchConversation,
    /// Wrong key, corrupted data, or not a device blob.
    BadBlob,
    /// This device sent the message itself. MLS cannot decrypt a sender's own ciphertext, so
    /// callers keep the plaintext when sending and skip the echo.
    OwnMessage,
    /// A live-typing frame that is malformed, from another epoch, or not signed by a member.
    Typing(&'static str),
    /// Nobody in the group matches (for example when removing an account that is already gone).
    NoSuchMember,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Error::Mls(e) => write!(f, "mls error: {e}"),
            Error::Codec(e) => write!(f, "codec error: {e}"),
            Error::UnexpectedMessage(w) => write!(f, "unexpected message: {w}"),
            Error::NoSuchConversation => write!(f, "no such conversation"),
            Error::BadBlob => write!(f, "cannot open device data (wrong key or corrupted)"),
            Error::OwnMessage => write!(f, "own message"),
            Error::Typing(w) => write!(f, "typing frame rejected: {w}"),
            Error::NoSuchMember => write!(f, "no such member"),
        }
    }
}

impl std::error::Error for Error {}

fn mls<E: std::fmt::Debug>(e: E) -> Error {
    Error::Mls(format!("{e:?}"))
}

fn codec<E: std::fmt::Debug>(e: E) -> Error {
    Error::Codec(format!("{e:?}"))
}

/// `count(u64 BE) | { key_len(u64 BE) | value_len(u64 BE) | key | value }*` over the storage map.
fn encode_storage(storage: &MemoryStorage, out: &mut Vec<u8>) -> Result<(), Error> {
    let values = storage.values.read().map_err(|_| Error::BadBlob)?;
    out.extend((values.len() as u64).to_be_bytes());
    for (k, v) in values.iter() {
        out.extend((k.len() as u64).to_be_bytes());
        out.extend((v.len() as u64).to_be_bytes());
        out.extend(k);
        out.extend(v);
    }
    Ok(())
}

fn decode_storage(mut buf: &[u8]) -> Result<HashMap<Vec<u8>, Vec<u8>>, Error> {
    fn take<'a>(buf: &mut &'a [u8], n: usize) -> Result<&'a [u8], Error> {
        if buf.len() < n {
            return Err(Error::BadBlob);
        }
        let (head, tail) = buf.split_at(n);
        *buf = tail;
        Ok(head)
    }
    fn take_u64(buf: &mut &[u8]) -> Result<usize, Error> {
        let n = u64::from_be_bytes(take(buf, 8)?.try_into().map_err(|_| Error::BadBlob)?);
        usize::try_from(n).map_err(|_| Error::BadBlob)
    }
    let count = take_u64(&mut buf)?;
    let mut map = HashMap::new();
    for _ in 0..count {
        let (k_len, v_len) = (take_u64(&mut buf)?, take_u64(&mut buf)?);
        let k = take(&mut buf, k_len)?.to_vec();
        let v = take(&mut buf, v_len)?.to_vec();
        map.insert(k, v);
    }
    Ok(map)
}

/// A decrypted application message and who sent it.
pub struct Decrypted {
    pub plaintext: Vec<u8>,
    /// The sender's MLS credential identity (`username/device-id`), authenticated by MLS.
    pub sender: Vec<u8>,
}

/// One device (leaf) of a group.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RosterEntry {
    pub leaf: u32,
    /// MLS credential identity: `username/device-id`.
    pub identity: Vec<u8>,
    /// The device's signature public key.
    pub signature_key: Vec<u8>,
}

/// A verified live-typing frame.
#[derive(Debug, PartialEq, Eq)]
pub struct TypingFrame {
    pub seq: u64,
    pub mode: u8,
    pub text: String,
    /// Authenticated sender identity (`username/device-id`).
    pub sender: Vec<u8>,
}

/// How many past epochs keep their keys, so messages that were in flight when a device was
/// added (sent just before, delivered just after) can still be read.
const MAX_PAST_EPOCHS: usize = 5;

type TypingKeyCache = HashMap<Vec<u8>, (u64, [u8; 32])>;

/// One device's MLS identity and state.
pub struct Device {
    provider: OpenMlsRustCrypto,
    signer: SignatureKeyPair,
    credential: CredentialWithKey,
    name: Vec<u8>,
    /// Cached `(epoch, key)` live-typing exporter keys per group id.
    /// Ephemeral (not persisted in [`Device::export`]); invalidated on epoch transitions.
    typing_keys: Mutex<TypingKeyCache>,
}

fn credential_for(name: &[u8], signer: &SignatureKeyPair) -> CredentialWithKey {
    CredentialWithKey {
        credential: BasicCredential::new(name.to_vec()).into(),
        signature_key: signer.public().into(),
    }
}

impl Device {
    /// `name` identifies the device inside MLS credentials (e.g. `username/device-id`).
    pub fn new(name: &[u8]) -> Result<Self, Error> {
        let provider = OpenMlsRustCrypto::default();
        let signer = SignatureKeyPair::new(CIPHERSUITE.signature_algorithm()).map_err(mls)?;
        signer.store(provider.storage()).map_err(mls)?;
        let credential = credential_for(name, &signer);
        Ok(Self {
            provider,
            signer,
            credential,
            name: name.to_vec(),
            typing_keys: Mutex::new(HashMap::new()),
        })
    }

    pub fn name(&self) -> &[u8] {
        &self.name
    }

    // ----- persistence -----

    /// Serialize all device state and encrypt it under `key` (32 random bytes kept in the
    /// platform keystore). Call after every operation that changes state.
    pub fn export(&self, key: &[u8; 32]) -> Result<Vec<u8>, Error> {
        let mut plain = BLOB_MAGIC.to_vec();
        for part in [&self.name[..], self.signer.public()] {
            plain.extend((part.len() as u32).to_le_bytes());
            plain.extend(part);
        }
        encode_storage(self.provider.storage(), &mut plain)?;

        Ok(crate::vault::seal(key, BLOB_AAD, &plain))
    }

    /// Restore a device from [`Device::export`] output.
    pub fn import(blob: &[u8], key: &[u8; 32]) -> Result<Self, Error> {
        let plain = crate::vault::open(key, BLOB_AAD, blob).map_err(|_| Error::BadBlob)?;
        let mut rest = plain.strip_prefix(BLOB_MAGIC).ok_or(Error::BadBlob)?;

        let mut take = || -> Result<Vec<u8>, Error> {
            let (len, tail) = rest.split_first_chunk::<4>().ok_or(Error::BadBlob)?;
            let len = u32::from_le_bytes(*len) as usize;
            if tail.len() < len {
                return Err(Error::BadBlob);
            }
            let (part, tail) = tail.split_at(len);
            rest = tail;
            Ok(part.to_vec())
        };
        let name = take()?;
        let public = take()?;

        let loaded = decode_storage(rest)?;
        let provider = OpenMlsRustCrypto::default();
        *provider
            .storage()
            .values
            .write()
            .map_err(|_| Error::BadBlob)? = loaded;

        let signer = SignatureKeyPair::read(
            provider.storage(),
            &public,
            CIPHERSUITE.signature_algorithm(),
        )
        .ok_or(Error::BadBlob)?;
        let credential = credential_for(&name, &signer);
        Ok(Self {
            provider,
            signer,
            credential,
            name,
            typing_keys: Mutex::new(HashMap::new()),
        })
    }

    /// This device's MLS signature public key (its stable identity inside groups).
    pub fn signer_public(&self) -> Vec<u8> {
        self.signer.public().to_vec()
    }

    // ----- key packages -----

    /// A serialized key package for others to add this device to a group.
    pub fn key_package(&self) -> Result<Vec<u8>, Error> {
        let bundle = KeyPackage::builder()
            .build(
                CIPHERSUITE,
                &self.provider,
                &self.signer,
                self.credential.clone(),
            )
            .map_err(mls)?;
        bundle.key_package().tls_serialize_detached().map_err(codec)
    }

    // ----- conversations -----

    fn group(&self, group_id: &[u8]) -> Result<MlsGroup, Error> {
        MlsGroup::load(self.provider.storage(), &GroupId::from_slice(group_id))
            .map_err(mls)?
            .ok_or(Error::NoSuchConversation)
    }

    /// Start a new conversation containing only this device, with a caller-chosen group id
    /// (the server's conversation id, so everyone agrees on it).
    pub fn create_conversation(&self, group_id: &[u8]) -> Result<(), Error> {
        let config = MlsGroupCreateConfig::builder()
            .ciphersuite(CIPHERSUITE)
            .use_ratchet_tree_extension(true)
            .max_past_epochs(MAX_PAST_EPOCHS)
            .build();
        MlsGroup::new_with_group_id(
            &self.provider,
            &self.signer,
            &config,
            GroupId::from_slice(group_id),
            self.credential.clone(),
        )
        .map_err(mls)?;
        self.invalidate_typing_key(group_id);
        Ok(())
    }

    /// Join a conversation from a serialized Welcome (the ratchet tree is inside it).
    /// Returns the group id.
    pub fn join(&self, welcome: &[u8]) -> Result<Vec<u8>, Error> {
        let msg = MlsMessageIn::tls_deserialize_exact(welcome).map_err(codec)?;
        let MlsMessageBodyIn::Welcome(welcome) = msg.extract() else {
            return Err(Error::UnexpectedMessage("expected a Welcome"));
        };
        let config = MlsGroupJoinConfig::builder()
            .use_ratchet_tree_extension(true)
            .max_past_epochs(MAX_PAST_EPOCHS)
            .build();
        let group = StagedWelcome::new_from_welcome(&self.provider, &config, welcome, None)
            .map_err(mls)?
            .into_group(&self.provider)
            .map_err(mls)?;
        let group_id = group.group_id().as_slice().to_vec();
        self.invalidate_typing_key(&group_id);
        Ok(group_id)
    }

    /// Add one or more devices in a single commit and apply it locally right away. Use
    /// [`Device::add_members_staged`] when the commit might be rejected by the server.
    pub fn add_members(
        &self,
        group_id: &[u8],
        key_packages: &[&[u8]],
    ) -> Result<(Vec<u8>, Vec<u8>), Error> {
        let out = self.add_members_staged(group_id, key_packages)?;
        self.confirm_pending(group_id)?;
        Ok(out)
    }

    /// Build a commit adding devices WITHOUT applying it: the group stays on its current epoch
    /// with the commit pending. Post `(commit, welcome)` to the server, then call
    /// [`Device::confirm_pending`] if it was accepted or [`Device::discard_pending`] if not
    /// (for example because another member's commit landed first).
    pub fn add_members_staged(
        &self,
        group_id: &[u8],
        key_packages: &[&[u8]],
    ) -> Result<(Vec<u8>, Vec<u8>), Error> {
        let mut group = self.group(group_id)?;
        let kps = key_packages
            .iter()
            .map(|kp| {
                KeyPackageIn::tls_deserialize_exact(kp)
                    .map_err(codec)?
                    .validate(self.provider.crypto(), ProtocolVersion::Mls10)
                    .map_err(mls)
            })
            .collect::<Result<Vec<_>, _>>()?;
        let (commit, welcome, _info) = group
            .add_members(&self.provider, &self.signer, &kps)
            .map_err(mls)?;
        Ok((
            commit.tls_serialize_detached().map_err(codec)?,
            welcome.tls_serialize_detached().map_err(codec)?,
        ))
    }

    /// Apply the commit staged by [`Device::add_members_staged`].
    pub fn confirm_pending(&self, group_id: &[u8]) -> Result<(), Error> {
        self.group(group_id)?
            .merge_pending_commit(&self.provider)
            .map_err(mls)?;
        self.invalidate_typing_key(group_id);
        Ok(())
    }

    /// Drop the commit staged by [`Device::add_members_staged`]; the group is unchanged.
    pub fn discard_pending(&self, group_id: &[u8]) -> Result<(), Error> {
        self.group(group_id)?
            .clear_pending_commit(self.provider.storage())
            .map_err(mls)
    }

    /// Encrypt an application message (a chat message).
    pub fn encrypt(&self, group_id: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, Error> {
        let mut group = self.group(group_id)?;
        let out = group
            .create_message(&self.provider, &self.signer, plaintext)
            .map_err(mls)?;
        out.tls_serialize_detached().map_err(codec)
    }

    /// Decrypt an application message from another member (or another device of the same
    /// account). A device's own ciphertext cannot be decrypted: that is [`Error::OwnMessage`].
    pub fn decrypt(&self, group_id: &[u8], ciphertext: &[u8]) -> Result<Decrypted, Error> {
        let mut group = self.group(group_id)?;
        let msg = MlsMessageIn::tls_deserialize_exact(ciphertext).map_err(codec)?;
        let protocol: ProtocolMessage = msg
            .try_into_protocol_message()
            .map_err(|_| Error::UnexpectedMessage("not a protocol message"))?;
        let processed = group
            .process_message(&self.provider, protocol)
            .map_err(mls)?;
        let sender = BasicCredential::try_from(processed.credential().clone())
            .map_err(mls)?
            .identity()
            .to_vec();
        match processed.into_content() {
            ProcessedMessageContent::ApplicationMessage(app) => Ok(Decrypted {
                plaintext: app.into_bytes(),
                sender,
            }),
            ProcessedMessageContent::OwnPrivateMessage => Err(Error::OwnMessage),
            _ => Err(Error::UnexpectedMessage("expected an application message")),
        }
    }

    /// Apply a commit from another member (membership/epoch changes).
    pub fn apply_commit(&self, group_id: &[u8], commit: &[u8]) -> Result<(), Error> {
        let mut group = self.group(group_id)?;
        let msg = MlsMessageIn::tls_deserialize_exact(commit).map_err(codec)?;
        let protocol: ProtocolMessage = msg
            .try_into_protocol_message()
            .map_err(|_| Error::UnexpectedMessage("not a protocol message"))?;
        let processed = group
            .process_message(&self.provider, protocol)
            .map_err(mls)?;
        match processed.into_content() {
            ProcessedMessageContent::StagedCommitMessage(staged) => {
                group
                    .merge_staged_commit(&self.provider, *staged)
                    .map_err(mls)?;
                self.invalidate_typing_key(group_id);
                Ok(())
            }
            _ => Err(Error::UnexpectedMessage("expected a commit")),
        }
    }

    pub fn epoch(&self, group_id: &[u8]) -> Result<u64, Error> {
        Ok(self.group(group_id)?.epoch().as_u64())
    }

    pub fn member_count(&self, group_id: &[u8]) -> Result<usize, Error> {
        Ok(self.group(group_id)?.members().count())
    }

    /// Every device currently in the group, with the key it signs with.
    pub fn roster(&self, group_id: &[u8]) -> Result<Vec<RosterEntry>, Error> {
        let group = self.group(group_id)?;
        group
            .members()
            .map(|m| {
                let identity = BasicCredential::try_from(m.credential.clone())
                    .map_err(mls)?
                    .identity()
                    .to_vec();
                Ok(RosterEntry {
                    leaf: m.index.u32(),
                    identity,
                    signature_key: m.signature_key,
                })
            })
            .collect()
    }

    /// False once this device was removed from the group (or never joined it fully).
    pub fn is_active(&self, group_id: &[u8]) -> Result<bool, Error> {
        Ok(self.group(group_id)?.is_active())
    }

    /// Build a commit that removes every device whose identity starts with one of `prefixes`
    /// (`b"bob/"` removes all of bob's devices, `b"bob/<device-id>"` one device), WITHOUT
    /// applying it. Post the commit, then [`Device::confirm_pending`] on success or
    /// [`Device::discard_pending`] if the server refused it. This device is never removed.
    /// Removed devices lose the keys for every later epoch.
    pub fn remove_members_staged(
        &self,
        group_id: &[u8],
        prefixes: &[&[u8]],
    ) -> Result<Vec<u8>, Error> {
        let mut group = self.group(group_id)?;
        let own = group.own_leaf_index();
        let leaves: Vec<LeafNodeIndex> = group
            .members()
            .filter(|m| m.index != own)
            .filter_map(|m| {
                let id = BasicCredential::try_from(m.credential.clone()).ok()?;
                prefixes
                    .iter()
                    .any(|p| id.identity().starts_with(p))
                    .then_some(m.index)
            })
            .collect();
        if leaves.is_empty() {
            return Err(Error::NoSuchMember);
        }
        let (commit, _welcome, _info) = group
            .remove_members(&self.provider, &self.signer, &leaves)
            .map_err(mls)?;
        commit.tls_serialize_detached().map_err(codec)
    }

    /// Secret bytes from the current epoch's MLS exporter (RFC 9420 section 8.5). Everyone in
    /// the epoch derives the same bytes for the same label and context, and removed members
    /// cannot derive them for later epochs. Used for call media keys.
    pub fn export_secret(
        &self,
        group_id: &[u8],
        label: &str,
        context: &[u8],
        len: usize,
    ) -> Result<Vec<u8>, Error> {
        self.group(group_id)?
            .export_secret(self.provider.crypto(), label, context, len)
            .map_err(mls)
    }

    /// Seal a live-typing frame (signed by this device). `mode` is [`crate::typing::MODE_PREVIEW`]
    /// or [`crate::typing::MODE_INDICATOR`] (text is dropped).
    pub fn typing_seal(
        &self,
        group_id: &[u8],
        seq: u64,
        mode: u8,
        text: &str,
    ) -> Result<Vec<u8>, Error> {
        use openmls_traits::signatures::Signer as _;
        let group = self.group(group_id)?;
        let key = self.typing_key_for(&group)?;
        let mut frame = crate::typing::seal(
            &key,
            group.epoch().as_u64(),
            group_id,
            seq,
            mode,
            group.own_leaf_index().u32(),
            text,
        );
        let sig = self
            .signer
            .sign(&crate::typing::signed_part(group_id, &frame))
            .map_err(mls)?;
        frame.extend(sig);
        Ok(frame)
    }

    /// Verify and open a live-typing frame from the current epoch. Frames from another epoch,
    /// frames not signed by the leaf they claim, and frames from non-members are rejected.
    pub fn typing_open(&self, group_id: &[u8], frame: &[u8]) -> Result<TypingFrame, Error> {
        use openmls_traits::crypto::OpenMlsCrypto as _;
        let group = self.group(group_id)?;
        let body_len = frame
            .len()
            .checked_sub(crate::typing::SIG_LEN)
            .ok_or(Error::Typing("truncated"))?;
        let (body, sig) = frame.split_at(body_len);
        let epoch = crate::typing::epoch_of(body).map_err(|_| Error::Typing("malformed"))?;
        if epoch != group.epoch().as_u64() {
            return Err(Error::Typing("different epoch"));
        }
        let key = self.typing_key_for(&group)?;
        let opened = crate::typing::open(&key, group_id, body)
            .map_err(|_| Error::Typing("cannot be opened"))?;
        let member = group
            .member_at(LeafNodeIndex::new(opened.leaf))
            .ok_or(Error::Typing("unknown sender"))?;
        self.provider
            .crypto()
            .verify_signature(
                CIPHERSUITE.signature_algorithm(),
                &crate::typing::signed_part(group_id, body),
                &member.signature_key,
                sig,
            )
            .map_err(|_| Error::Typing("bad signature"))?;
        let sender = BasicCredential::try_from(member.credential)
            .map_err(mls)?
            .identity()
            .to_vec();
        Ok(TypingFrame {
            seq: opened.seq,
            mode: opened.mode,
            text: opened.text,
            sender,
        })
    }

    fn invalidate_typing_key(&self, group_id: &[u8]) {
        self.typing_keys
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(group_id);
    }

    fn typing_key_for(&self, group: &MlsGroup) -> Result<[u8; 32], Error> {
        let group_id = group.group_id().as_slice();
        if !group.is_active() {
            self.invalidate_typing_key(group_id);
            return group
                .export_secret(self.provider.crypto(), TYPING_KEY_LABEL, &[], 32)
                .map_err(mls)?
                .try_into()
                .map_err(|_| Error::UnexpectedMessage("exporter returned wrong length"));
        }

        let epoch = group.epoch().as_u64();
        {
            let cache = self.typing_keys.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(&(cached_epoch, key)) = cache.get(group_id)
                && cached_epoch == epoch
            {
                return Ok(key);
            }
        }

        let secret = group
            .export_secret(self.provider.crypto(), TYPING_KEY_LABEL, &[], 32)
            .map_err(mls)?;
        let key: [u8; 32] = secret
            .try_into()
            .map_err(|_| Error::UnexpectedMessage("exporter returned wrong length"))?;
        self.typing_keys
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(group_id.to_vec(), (epoch, key));
        Ok(key)
    }

    /// 32-byte key for live-typing frames, derived from the current epoch's exporter secret.
    /// Both members derive the same key; it changes every epoch.
    pub fn typing_key(&self, group_id: &[u8]) -> Result<[u8; 32], Error> {
        let group = self.group(group_id)?;
        self.typing_key_for(&group)
    }
}

/// The signature public key inside a serialized key package (the device identity it claims).
pub fn key_package_signer(key_package: &[u8]) -> Result<Vec<u8>, Error> {
    let kp = KeyPackageIn::tls_deserialize_exact(key_package).map_err(codec)?;
    // Structural parse only: the server cannot be trusted to hand out valid packages, and
    // `add_members` validates the full package (signature, lifetime, ciphersuite) before use.
    let provider = OpenMlsRustCrypto::default();
    let kp = kp
        .validate(provider.crypto(), ProtocolVersion::Mls10)
        .map_err(mls)?;
    Ok(kp.leaf_node().signature_key().as_slice().to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::typing;

    #[test]
    fn typing_key_cache_reuses_within_epoch_and_rotates_on_commit() {
        let gid = b"typing-cache-conv";
        let alice = Device::new(b"alice/phone").unwrap();
        let bob = Device::new(b"bob/laptop").unwrap();
        alice.create_conversation(gid).unwrap();
        let (_commit, welcome) = alice
            .add_members(gid, &[&bob.key_package().unwrap()])
            .unwrap();
        bob.join(&welcome).unwrap();

        let epoch1 = alice.epoch(gid).unwrap();
        assert_eq!(bob.epoch(gid).unwrap(), epoch1);

        // Cache starts empty until first typing operation.
        assert!(alice.typing_keys.lock().unwrap().is_empty());

        // Key is derived once, cached for epoch 1, and remains identical across calls.
        let k1_a = alice.typing_key(gid).unwrap();
        let k1_a_again = alice.typing_key(gid).unwrap();
        assert_eq!(k1_a, k1_a_again);
        assert_eq!(
            alice.typing_keys.lock().unwrap().get(gid.as_slice()),
            Some(&(epoch1, k1_a))
        );

        let frame_e1_a = alice
            .typing_seal(gid, 1, typing::MODE_PREVIEW, "epoch 1 draft")
            .unwrap();
        let opened = bob.typing_open(gid, &frame_e1_a).unwrap();
        assert_eq!(opened.text, "epoch 1 draft");
        assert_eq!(opened.sender, b"alice/phone");
        assert_eq!(
            bob.typing_keys.lock().unwrap().get(gid.as_slice()),
            Some(&(epoch1, k1_a))
        );

        // Multiple frames in the same epoch reuse the cached key cleanly.
        let frame_e1_b = bob
            .typing_seal(gid, 2, typing::MODE_PREVIEW, "still epoch 1")
            .unwrap();
        assert_eq!(
            alice.typing_open(gid, &frame_e1_b).unwrap().text,
            "still epoch 1"
        );
        assert_eq!(alice.typing_key(gid).unwrap(), k1_a);
        assert_eq!(bob.typing_key(gid).unwrap(), k1_a);

        // Advance the epoch by adding Carol: Alice's commit immediately invalidates her cache.
        let carol = Device::new(b"carol/phone").unwrap();
        let (commit, welcome) = alice
            .add_members(gid, &[&carol.key_package().unwrap()])
            .unwrap();
        assert!(
            !alice
                .typing_keys
                .lock()
                .unwrap()
                .contains_key(gid.as_slice()),
            "commit must invalidate cached key immediately"
        );

        let epoch2 = alice.epoch(gid).unwrap();
        assert_eq!(epoch2, epoch1 + 1);
        let k2_a = alice.typing_key(gid).unwrap();
        assert_ne!(k2_a, k1_a, "typing key must rotate on epoch advance");
        assert_eq!(
            alice.typing_keys.lock().unwrap().get(gid.as_slice()),
            Some(&(epoch2, k2_a))
        );

        // Cross-epoch frames must fail before Bob catches up.
        let frame_e2_a = alice
            .typing_seal(gid, 3, typing::MODE_PREVIEW, "epoch 2 draft")
            .unwrap();
        assert!(
            matches!(
                bob.typing_open(gid, &frame_e2_a),
                Err(Error::Typing("different epoch"))
            ),
            "Bob (on epoch 1) must reject epoch 2 frame"
        );
        assert!(
            matches!(
                alice.typing_open(gid, &frame_e1_b),
                Err(Error::Typing("different epoch"))
            ),
            "Alice (on epoch 2) must reject epoch 1 frame"
        );
        // Even raw AEAD decryption with the mismatched epoch key fails.
        let unsigned_e1 = &frame_e1_a[..frame_e1_a.len() - typing::SIG_LEN];
        let unsigned_e2 = &frame_e2_a[..frame_e2_a.len() - typing::SIG_LEN];
        assert!(typing::open(&k2_a, gid, unsigned_e1).is_err());
        assert!(typing::open(&k1_a, gid, unsigned_e2).is_err());

        // Bob applies the commit and Carol joins: Bob's cache invalidates immediately and
        // everyone derives the identical new epoch-2 key.
        bob.apply_commit(gid, &commit).unwrap();
        assert!(
            !bob.typing_keys.lock().unwrap().contains_key(gid.as_slice()),
            "apply_commit must invalidate cached key immediately"
        );
        carol.join(&welcome).unwrap();

        assert_eq!(bob.typing_key(gid).unwrap(), k2_a);
        assert_eq!(carol.typing_key(gid).unwrap(), k2_a);
        assert_eq!(
            bob.typing_open(gid, &frame_e2_a).unwrap().text,
            "epoch 2 draft"
        );
        assert_eq!(
            carol.typing_open(gid, &frame_e2_a).unwrap().text,
            "epoch 2 draft"
        );
        // Epoch-1 frames remain rejected on epoch 2.
        assert!(matches!(
            bob.typing_open(gid, &frame_e1_a),
            Err(Error::Typing("different epoch"))
        ));

        // Removing Carol invalidates her cached epoch-2 key and cuts off typing access.
        let remove_commit = alice.remove_members_staged(gid, &[b"carol/"]).unwrap();
        alice.confirm_pending(gid).unwrap();
        assert!(
            !alice
                .typing_keys
                .lock()
                .unwrap()
                .contains_key(gid.as_slice()),
            "confirm_pending must invalidate cached key"
        );
        bob.apply_commit(gid, &remove_commit).unwrap();
        carol.apply_commit(gid, &remove_commit).unwrap();
        assert!(
            !carol
                .typing_keys
                .lock()
                .unwrap()
                .contains_key(gid.as_slice()),
            "removed device's cached key must be cleared"
        );
        assert!(carol.typing_key(gid).is_err());
        assert!(
            carol
                .typing_seal(gid, 4, typing::MODE_PREVIEW, "evicted")
                .is_err()
        );

        let k3_a = alice.typing_key(gid).unwrap();
        assert_eq!(k3_a, bob.typing_key(gid).unwrap());
        assert_ne!(k3_a, k2_a);
        let frame_e3 = alice
            .typing_seal(gid, 5, typing::MODE_PREVIEW, "after removal")
            .unwrap();
        assert!(carol.typing_open(gid, &frame_e3).is_err());
        assert_eq!(
            bob.typing_open(gid, &frame_e3).unwrap().text,
            "after removal"
        );

        // Export + import starts with a fresh empty cache and derives the same epoch key.
        let export_key = [7u8; 32];
        let blob = alice.export(&export_key).unwrap();
        let restored = Device::import(&blob, &export_key).unwrap();
        assert!(restored.typing_keys.lock().unwrap().is_empty());
        assert_eq!(restored.typing_key(gid).unwrap(), k3_a);
    }
}
