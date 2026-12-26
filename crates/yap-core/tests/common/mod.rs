//! Test logic shared by the native (`cargo test`) and browser (`wasm-bindgen-test`) runners.
#![allow(dead_code)]

use opaque_ke::rand::rngs::OsRng;
use opaque_ke::{
    CredentialFinalization, CredentialRequest, Identifiers, RegistrationRequest,
    RegistrationUpload, ServerLogin, ServerLoginParameters, ServerRegistration, ServerSetup,
};
use yap_core::api::{self, method};
use yap_core::auth::{self, Error};
use yap_core::link;
use yap_core::mls::{self, Device};
use yap_core::typing;
use yap_proto::auth::{CONTEXT, YapOpaque, opaque_ke};

const SERVER_ID: &[u8] = b"yap.leafyserver.tech";

type Record = ServerRegistration<YapOpaque>;

fn register(setup: &ServerSetup<YapOpaque>, username: &[u8], password: &[u8]) -> Record {
    let (request, state) = auth::register_start(password).unwrap();
    let response = ServerRegistration::<YapOpaque>::start(
        setup,
        RegistrationRequest::deserialize(&request).unwrap(),
        username,
    )
    .unwrap()
    .message
    .serialize();
    let upload = auth::register_finish(state, password, username, SERVER_ID, &response).unwrap();
    ServerRegistration::finish(RegistrationUpload::<YapOpaque>::deserialize(&upload).unwrap())
}

/// Returns (client session key, server session key) or the client error.
fn login(
    setup: &ServerSetup<YapOpaque>,
    record: Option<Record>,
    username: &[u8],
    password: &[u8],
) -> Result<(Vec<u8>, Vec<u8>), Error> {
    let (request, state) = auth::login_start(password).unwrap();
    let params = || ServerLoginParameters {
        context: Some(CONTEXT),
        identifiers: Identifiers {
            client: Some(username),
            server: Some(SERVER_ID),
        },
    };
    let server = ServerLogin::start(
        &mut OsRng,
        setup,
        record,
        CredentialRequest::deserialize(&request).unwrap(),
        username,
        params(),
    )
    .unwrap();
    let response = server.message.serialize();
    let out = auth::login_finish(state, password, username, SERVER_ID, &response)?;
    let finished = server
        .state
        .finish(
            CredentialFinalization::deserialize(&out.finalization).unwrap(),
            params(),
        )
        .unwrap();
    Ok((out.session_key, finished.session_key.to_vec()))
}

pub fn auth_correct_password_logs_in_and_keys_match() {
    let setup = ServerSetup::<YapOpaque>::new(&mut OsRng);
    let record = register(&setup, b"alice", b"correct horse battery staple");
    let (client_key, server_key) = login(
        &setup,
        Some(record),
        b"alice",
        b"correct horse battery staple",
    )
    .unwrap();
    assert_eq!(client_key, server_key);
    assert!(!client_key.is_empty());
}

pub fn auth_wrong_password_fails_on_the_client() {
    let setup = ServerSetup::<YapOpaque>::new(&mut OsRng);
    let record = register(&setup, b"alice", b"correct horse battery staple");
    let r = login(&setup, Some(record), b"alice", b"wrong password");
    assert!(matches!(r, Err(Error::LoginFailed)));
}

pub fn auth_unknown_user_is_indistinguishable_from_wrong_password() {
    // With no record the server still answers (a fake credential response), so an attacker
    // cannot tell "no such user" from "wrong password".
    let setup = ServerSetup::<YapOpaque>::new(&mut OsRng);
    let r = login(&setup, None, b"nobody", b"whatever");
    assert!(matches!(r, Err(Error::LoginFailed)));
}

pub fn auth_record_is_bound_to_username() {
    // Replaying alice's record under another username must not log in.
    let setup = ServerSetup::<YapOpaque>::new(&mut OsRng);
    let record = register(&setup, b"alice", b"pw-pw-pw-pw-pw");
    let r = login(&setup, Some(record), b"mallory", b"pw-pw-pw-pw-pw");
    assert!(matches!(r, Err(Error::LoginFailed)));
}

const GID: &[u8] = b"conversation-1";

/// Alice creates a conversation and adds Bob; returns both devices.
fn paired() -> (Device, Device) {
    let alice = Device::new(b"alice/phone").unwrap();
    let bob = Device::new(b"bob/laptop").unwrap();
    alice.create_conversation(GID).unwrap();
    let (_commit, welcome) = alice
        .add_members(GID, &[&bob.key_package().unwrap()])
        .unwrap();
    assert_eq!(bob.join(&welcome).unwrap(), GID);
    (alice, bob)
}

pub fn mls_two_devices_chat_and_share_typing_key() {
    let (alice, bob) = paired();
    assert_eq!(alice.member_count(GID).unwrap(), 2);
    assert_eq!(bob.member_count(GID).unwrap(), 2);
    assert_eq!(alice.epoch(GID).unwrap(), bob.epoch(GID).unwrap());

    let ct = alice.encrypt(GID, b"hello bob").unwrap();
    assert_eq!(bob.decrypt(GID, &ct).unwrap().plaintext, b"hello bob");
    let ct = bob.encrypt(GID, b"hi alice").unwrap();
    assert_eq!(alice.decrypt(GID, &ct).unwrap().plaintext, b"hi alice");

    // The ciphertext must not contain the plaintext.
    let ct = alice.encrypt(GID, b"super secret text").unwrap();
    assert!(!ct.windows(5).any(|w| w == b"secret"));

    let (ka, kb) = (alice.typing_key(GID).unwrap(), bob.typing_key(GID).unwrap());
    assert_eq!(ka, kb);
    assert_ne!(ka, [0u8; 32]);
}

pub fn mls_outsider_cannot_decrypt() {
    let alice = Device::new(b"alice/phone").unwrap();
    let bob = Device::new(b"bob/laptop").unwrap();
    let eve = Device::new(b"eve/laptop").unwrap();
    alice.create_conversation(GID).unwrap();
    let (_c, welcome) = alice
        .add_members(GID, &[&bob.key_package().unwrap()])
        .unwrap();
    bob.join(&welcome).unwrap();
    // Eve never got a Welcome for her own key package, so Bob's cannot be used by her.
    assert!(eve.join(&welcome).is_err());
    assert!(
        eve.encrypt(GID, b"hi").is_err(),
        "Eve is not in the conversation"
    );
}

pub fn mls_state_survives_export_import() {
    let (alice, bob) = paired();
    let ct = alice.encrypt(GID, b"before restart").unwrap();
    assert_eq!(bob.decrypt(GID, &ct).unwrap().plaintext, b"before restart");

    let (key_a, key_b) = ([1u8; 32], [2u8; 32]);
    let (blob_a, blob_b) = (alice.export(&key_a).unwrap(), bob.export(&key_b).unwrap());
    drop((alice, bob));

    let alice = Device::import(&blob_a, &key_a).unwrap();
    let bob = Device::import(&blob_b, &key_b).unwrap();
    assert_eq!(alice.name(), b"alice/phone");
    let ct = alice.encrypt(GID, b"after restart").unwrap();
    assert_eq!(bob.decrypt(GID, &ct).unwrap().plaintext, b"after restart");
    let ct = bob.encrypt(GID, b"and back").unwrap();
    assert_eq!(alice.decrypt(GID, &ct).unwrap().plaintext, b"and back");
}

pub fn mls_own_message_is_reported_not_decrypted() {
    let (alice, bob) = paired();
    let ct = alice.encrypt(GID, b"mine").unwrap();
    assert!(matches!(
        alice.decrypt(GID, &ct),
        Err(yap_core::mls::Error::OwnMessage)
    ));
    // The recipient is unaffected by Alice having seen her own echo.
    assert_eq!(bob.decrypt(GID, &ct).unwrap().plaintext, b"mine");
}

pub fn mls_one_commit_adds_several_devices_and_old_members_follow() {
    let alice = Device::new(b"alice/phone").unwrap();
    let alice2 = Device::new(b"alice/laptop").unwrap();
    let bob = Device::new(b"bob/phone").unwrap();
    alice.create_conversation(GID).unwrap();
    let (_c, welcome) = alice
        .add_members(
            GID,
            &[&alice2.key_package().unwrap(), &bob.key_package().unwrap()],
        )
        .unwrap();
    alice2.join(&welcome).unwrap();
    bob.join(&welcome).unwrap();
    assert_eq!(bob.member_count(GID).unwrap(), 3);

    let ct = alice.encrypt(GID, b"to everyone").unwrap();
    assert_eq!(alice2.decrypt(GID, &ct).unwrap().plaintext, b"to everyone");
    assert_eq!(bob.decrypt(GID, &ct).unwrap().plaintext, b"to everyone");

    // A later commit (adding a fourth device) must be applied by existing members.
    let carol = Device::new(b"carol/phone").unwrap();
    let (commit, welcome) = bob
        .add_members(GID, &[&carol.key_package().unwrap()])
        .unwrap();
    alice.apply_commit(GID, &commit).unwrap();
    alice2.apply_commit(GID, &commit).unwrap();
    carol.join(&welcome).unwrap();
    let epoch = alice.epoch(GID).unwrap();
    assert_eq!(carol.epoch(GID).unwrap(), epoch);
    assert_eq!(
        alice.typing_key(GID).unwrap(),
        carol.typing_key(GID).unwrap()
    );
}

pub fn mls_decrypt_reports_the_authenticated_sender() {
    let (alice, bob) = paired();
    let ct = alice.encrypt(GID, b"who am i").unwrap();
    let got = bob.decrypt(GID, &ct).unwrap();
    assert_eq!(got.plaintext, b"who am i");
    assert_eq!(got.sender, b"alice/phone");
}

pub fn mls_staged_commit_can_be_confirmed_or_discarded() {
    let (alice, bob) = paired();
    let carol = Device::new(b"carol/phone").unwrap();
    let before = alice.epoch(GID).unwrap();

    // Staged: nothing changes until confirmed, and a discarded commit leaves no trace.
    let _ = alice
        .add_members_staged(GID, &[&carol.key_package().unwrap()])
        .unwrap();
    assert_eq!(alice.epoch(GID).unwrap(), before);
    alice.discard_pending(GID).unwrap();
    assert_eq!(alice.epoch(GID).unwrap(), before);
    let ct = alice.encrypt(GID, b"still fine after a discard").unwrap();
    assert_eq!(
        bob.decrypt(GID, &ct).unwrap().plaintext,
        b"still fine after a discard"
    );

    // Stage again, confirm, and everyone converges on the new epoch.
    let (commit, welcome) = alice
        .add_members_staged(GID, &[&carol.key_package().unwrap()])
        .unwrap();
    alice.confirm_pending(GID).unwrap();
    bob.apply_commit(GID, &commit).unwrap();
    carol.join(&welcome).unwrap();
    assert_eq!(alice.epoch(GID).unwrap(), before + 1);
    assert_eq!(bob.epoch(GID).unwrap(), before + 1);
    assert_eq!(carol.epoch(GID).unwrap(), before + 1);
    assert_eq!(
        alice.typing_key(GID).unwrap(),
        carol.typing_key(GID).unwrap()
    );
}

pub fn mls_messages_in_flight_across_a_membership_change_still_decrypt() {
    let (alice, bob) = paired();
    // Bob writes while still on the old epoch; Alice's commit (adding Carol) lands first.
    let in_flight = bob
        .encrypt(GID, b"sent just before the new device joined")
        .unwrap();
    let carol = Device::new(b"carol/phone").unwrap();
    let (commit, _welcome) = alice
        .add_members(GID, &[&carol.key_package().unwrap()])
        .unwrap();
    // Alice is already on the new epoch, yet can read Bob's message from the previous one.
    assert_eq!(
        alice.decrypt(GID, &in_flight).unwrap().plaintext,
        b"sent just before the new device joined"
    );
    // Bob catches up and the conversation carries on.
    bob.apply_commit(GID, &commit).unwrap();
    let ct = alice.encrypt(GID, b"welcome carol").unwrap();
    assert_eq!(bob.decrypt(GID, &ct).unwrap().plaintext, b"welcome carol");
}

pub fn link_seal_roundtrip_and_rejects_tampering() {
    let (secret, public) = link::keypair();
    let sealed = link::seal(&public, b"the history key").unwrap();
    assert!(!sealed.windows(7).any(|w| w == b"history"));
    assert_eq!(link::open(&secret, &sealed).unwrap(), b"the history key");
    // Fresh randomness each time.
    assert_ne!(sealed, link::seal(&public, b"the history key").unwrap());

    let (other_secret, _) = link::keypair();
    assert!(
        link::open(&other_secret, &sealed).is_err(),
        "wrong recipient"
    );
    let mut bad = sealed.clone();
    *bad.last_mut().unwrap() ^= 1;
    assert!(link::open(&secret, &bad).is_err(), "tampered");
    let mut bad = sealed.clone();
    bad[0] ^= 1; // the ephemeral key is bound into the key and the associated data
    assert!(link::open(&secret, &bad).is_err(), "tampered ephemeral key");
    assert!(link::open(&secret, &sealed[..40]).is_err(), "truncated");
    assert!(
        link::seal(&[0u8; 32], b"x").is_err(),
        "an all-zero public key must be refused"
    );
}

pub fn fingerprint_binds_both_keys_and_is_stable() {
    let d = Device::new(b"alice/new").unwrap();
    let (_, link_pub) = link::keypair();
    let sig = d.signer_public();
    let fp = link::fingerprint(&sig, &link_pub);
    assert_eq!(fp, link::fingerprint(&sig, &link_pub), "stable");
    assert_eq!(fp.len(), 24);
    assert_eq!(fp.matches('-').count(), 4);
    assert!(fp.chars().all(|c| c == '-' || c.is_ascii_hexdigit()));
    let other = Device::new(b"mallory/x").unwrap();
    assert_ne!(
        fp,
        link::fingerprint(&other.signer_public(), &link_pub),
        "different signature key"
    );
    assert_ne!(
        fp,
        link::fingerprint(&sig, &link::keypair().1),
        "different link key"
    );

    // The approving device reads the signer out of the key package the server hands it.
    assert_eq!(
        mls::key_package_signer(&d.key_package().unwrap()).unwrap(),
        sig
    );
    assert!(mls::key_package_signer(b"garbage").is_err());
}

pub fn api_multi_device_methods() {
    let new = |name: &[u8]| rpc(method::DEVICE_NEW, &[name]).unwrap().remove(0);
    let (alice, bob, alice2) = (new(b"alice/phone"), new(b"bob/web"), new(b"alice/laptop"));
    rpc(method::CONV_CREATE, &[&alice, GID]).unwrap();
    let kp_bob = rpc(method::KEY_PACKAGE, &[&bob]).unwrap().remove(0);
    let welcome = rpc(method::CONV_ADD_MEMBERS, &[&alice, GID, &kp_bob])
        .unwrap()
        .remove(1);
    rpc(method::CONV_JOIN, &[&bob, &welcome]).unwrap();

    // The new device publishes a link key; the approver computes the same fingerprint from
    // what the server shows it.
    let mut pair = rpc(method::LINK_KEYPAIR, &[]).unwrap();
    let (link_pub, link_secret) = (pair.remove(1), pair.remove(0));
    let kp2 = rpc(method::KEY_PACKAGE, &[&alice2]).unwrap().remove(0);
    let signer = rpc(method::KEY_PACKAGE_SIGNER, &[&kp2]).unwrap().remove(0);
    assert_eq!(signer, rpc(method::DEVICE_SIGNER, &[&alice2]).unwrap()[0]);
    let fp_new_device = rpc(
        method::FINGERPRINT,
        &[
            &rpc(method::DEVICE_SIGNER, &[&alice2]).unwrap()[0],
            &link_pub,
        ],
    )
    .unwrap()
    .remove(0);
    let fp_approver = rpc(method::FINGERPRINT, &[&signer, &link_pub])
        .unwrap()
        .remove(0);
    assert_eq!(fp_new_device, fp_approver);

    // Staged add, then confirm; then the secret travels sealed to the new device.
    let mut staged = rpc(method::CONV_ADD_MEMBERS_STAGED, &[&alice, GID, &kp2]).unwrap();
    let (commit, welcome2) = (staged.remove(0), staged.remove(0));
    rpc(method::CONV_COMMIT_CONFIRM, &[&alice, GID]).unwrap();
    rpc(method::CONV_APPLY_COMMIT, &[&bob, GID, &commit]).unwrap();
    rpc(method::CONV_JOIN, &[&alice2, &welcome2]).unwrap();
    let sealed = rpc(method::LINK_SEAL, &[&link_pub, b"history key bytes"])
        .unwrap()
        .remove(0);
    assert_eq!(
        rpc(method::LINK_OPEN, &[&link_secret, &sealed]).unwrap()[0],
        b"history key bytes"
    );

    // The new device reads a message from Bob and sees who sent it.
    let ct = rpc(method::CONV_ENCRYPT, &[&bob, GID, b"hi alice laptop"])
        .unwrap()
        .remove(0);
    let out = rpc(method::CONV_DECRYPT, &[&alice2, GID, &ct]).unwrap();
    assert_eq!(
        (out[0].as_slice(), out[1].as_slice()),
        (&b"hi alice laptop"[..], &b"bob/web"[..])
    );
    // A staged commit can also be discarded through the API.
    let carol = rpc(method::KEY_PACKAGE, &[&new(b"carol/x")])
        .unwrap()
        .remove(0);
    rpc(method::CONV_ADD_MEMBERS_STAGED, &[&alice, GID, &carol]).unwrap();
    rpc(method::CONV_COMMIT_DISCARD, &[&alice, GID]).unwrap();
}

pub fn mls_blob_rejects_wrong_key_and_tampering() {
    let alice = Device::new(b"alice/phone").unwrap();
    let blob = alice.export(&[1u8; 32]).unwrap();
    assert!(Device::import(&blob, &[2u8; 32]).is_err(), "wrong key");
    let mut bad = blob.clone();
    bad[20] ^= 1;
    assert!(Device::import(&bad, &[1u8; 32]).is_err(), "tampered");
    assert!(
        Device::import(&blob[..10], &[1u8; 32]).is_err(),
        "truncated"
    );
    assert!(Device::import(&blob, &[1u8; 32]).is_ok());
}

pub fn typing_frames_roundtrip_between_members() {
    let (alice, bob) = paired();
    let key = alice.typing_key(GID).unwrap();
    let epoch = alice.epoch(GID).unwrap();

    let frame = typing::seal(&key, epoch, GID, 7, typing::MODE_PREVIEW, 3, "hello wor");
    let opened = typing::open(&bob.typing_key(GID).unwrap(), GID, &frame).unwrap();
    assert_eq!(
        (opened.seq, opened.epoch, opened.text.as_str(), opened.leaf),
        (7, epoch, "hello wor", 3)
    );

    // Not the plaintext, and a fresh nonce makes identical drafts encrypt differently.
    assert!(!frame.windows(5).any(|w| w == b"hello"));
    assert_ne!(
        frame,
        typing::seal(&key, epoch, GID, 7, typing::MODE_PREVIEW, 3, "hello wor")
    );
}

pub fn typing_frames_are_padded_to_buckets() {
    let key = [5u8; 32];
    let sizes: Vec<usize> = ["", "a", "hello world", &"x".repeat(200)]
        .iter()
        .map(|t| typing::seal(&key, 1, GID, 0, typing::MODE_PREVIEW, 0, t).len())
        .collect();
    assert!(
        sizes.iter().all(|s| *s == sizes[0]),
        "same bucket => same length: {sizes:?}"
    );
    let bigger = typing::seal(&key, 1, GID, 0, typing::MODE_PREVIEW, 0, &"x".repeat(300)).len();
    assert!(bigger > sizes[0]);
    assert_eq!(
        bigger,
        typing::seal(&key, 1, GID, 0, typing::MODE_PREVIEW, 0, &"y".repeat(400)).len()
    );
}

pub fn typing_frames_reject_tampering_wrong_key_and_wrong_conversation() {
    let key = [5u8; 32];
    let frame = typing::seal(&key, 3, GID, 1, typing::MODE_PREVIEW, 0, "secret draft");
    assert!(typing::open(&key, GID, &frame).is_ok());
    assert!(typing::open(&[6u8; 32], GID, &frame).is_err(), "wrong key");
    assert!(
        typing::open(&key, b"other-conversation", &frame).is_err(),
        "wrong conversation"
    );
    let mut bad = frame.clone();
    *bad.last_mut().unwrap() ^= 1;
    assert!(
        typing::open(&key, GID, &bad).is_err(),
        "tampered ciphertext"
    );
    let mut bad = frame.clone();
    bad[1] ^= 1; // the epoch is authenticated
    assert!(typing::open(&key, GID, &bad).is_err(), "tampered epoch");
    assert!(typing::open(&key, GID, &frame[..10]).is_err(), "truncated");
    assert!(typing::open(&key, GID, &[]).is_err(), "empty");
}

pub fn typing_long_drafts_keep_the_tail_on_a_char_boundary() {
    let key = [5u8; 32];
    let long = format!("{}{}", "é".repeat(2000), "THE END");
    let opened = typing::open(
        &key,
        GID,
        &typing::seal(&key, 1, GID, 0, typing::MODE_PREVIEW, 0, &long),
    )
    .unwrap();
    assert!(opened.text.ends_with("THE END"));
    assert!(opened.text.len() <= typing::MAX_TEXT_BYTES);
    assert!(
        opened
            .text
            .chars()
            .all(|c| c == 'é' || "THE END".contains(c))
    );
}

// ----- the byte-RPC layer the platform bindings use -----

fn arg(a: &[u8]) -> Vec<u8> {
    let mut v = (a.len() as u32).to_le_bytes().to_vec();
    v.extend(a);
    v
}

/// Call the core the way a binding does and return the result items.
fn rpc(m: u16, args: &[&[u8]]) -> Result<Vec<Vec<u8>>, String> {
    let mut req = m.to_le_bytes().to_vec();
    req.extend((args.len() as u32).to_le_bytes());
    for a in args {
        req.extend(arg(a));
    }
    let resp = api::call(&req);
    let count = u32::from_le_bytes(resp[1..5].try_into().unwrap()) as usize;
    let mut items = vec![];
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

pub fn api_end_to_end_chat_and_typing() {
    let new = |name: &[u8]| rpc(method::DEVICE_NEW, &[name]).unwrap().remove(0);
    let (alice, bob) = (new(b"alice/web"), new(b"bob/linux"));

    let kp = rpc(method::KEY_PACKAGE, &[&bob]).unwrap().remove(0);
    rpc(method::CONV_CREATE, &[&alice, GID]).unwrap();
    let mut added = rpc(method::CONV_ADD_MEMBERS, &[&alice, GID, &kp]).unwrap();
    let welcome = added.remove(1);
    assert_eq!(rpc(method::CONV_JOIN, &[&bob, &welcome]).unwrap()[0], GID);

    let ct = rpc(method::CONV_ENCRYPT, &[&alice, GID, b"over the wire"])
        .unwrap()
        .remove(0);
    assert_eq!(
        rpc(method::CONV_DECRYPT, &[&bob, GID, &ct]).unwrap()[0],
        b"over the wire"
    );

    let frame = rpc(
        method::TYPING_SEAL,
        &[&alice, GID, &9u64.to_le_bytes(), &[0], "typing…".as_bytes()],
    )
    .unwrap()
    .remove(0);
    let opened = rpc(method::TYPING_OPEN, &[&bob, GID, &frame]).unwrap();
    assert_eq!(opened[0], 9u64.to_le_bytes());
    assert_eq!(opened[1], [0]);
    assert_eq!(opened[2], "typing…".as_bytes());
    assert_eq!(
        opened[3], b"alice/web",
        "the sender is authenticated by its signature"
    );

    // Persist and restore through the API.
    let key = [3u8; 32];
    let blob = rpc(method::DEVICE_EXPORT, &[&alice, &key])
        .unwrap()
        .remove(0);
    rpc(method::DEVICE_FREE, &[&alice]).unwrap();
    assert!(rpc(method::KEY_PACKAGE, &[&alice]).is_err(), "freed handle");
    let restored = rpc(method::DEVICE_IMPORT, &[&blob, &key])
        .unwrap()
        .remove(0);
    let ct = rpc(method::CONV_ENCRYPT, &[&restored, GID, b"still works"])
        .unwrap()
        .remove(0);
    assert_eq!(
        rpc(method::CONV_DECRYPT, &[&bob, GID, &ct]).unwrap()[0],
        b"still works"
    );
}

/// Attachments through the byte API (the same entry point the app and the browser use).
pub fn blob_seals_files_through_the_byte_api() {
    let key = [5u8; 32];
    // More than one 64 KiB chunk, so chunking is exercised on every platform.
    let file: Vec<u8> = (0..150_000u32).map(|i| (i % 253) as u8).collect();
    let sealed = rpc(method::BLOB_SEAL, &[&key, &file]).unwrap().remove(0);
    assert_eq!(sealed.len(), yap_core::blob::sealed_len(file.len()));
    assert!(!sealed.windows(32).any(|w| w == &file[1000..1032]));
    assert_eq!(rpc(method::BLOB_OPEN, &[&key, &sealed]).unwrap()[0], file);
    // Wrong key, a flipped byte, and a dropped tail are all refused with an error, not a panic.
    assert!(rpc(method::BLOB_OPEN, &[&[6u8; 32], &sealed]).is_err());
    let mut flipped = sealed.clone();
    flipped[70_000] ^= 1;
    assert!(rpc(method::BLOB_OPEN, &[&key, &flipped]).is_err());
    assert!(rpc(method::BLOB_OPEN, &[&key, &sealed[..sealed.len() - 70_000]]).is_err());
    // An empty file is valid.
    let empty = rpc(method::BLOB_SEAL, &[&key, b""]).unwrap().remove(0);
    assert_eq!(rpc(method::BLOB_OPEN, &[&key, &empty]).unwrap()[0], b"");
}

pub fn vault_seals_and_binds_to_key_and_context() {
    let key = [9u8; 32];
    let sealed = rpc(method::VAULT_SEAL, &[&key, b"history:conv-1", b"hello"])
        .unwrap()
        .remove(0);
    assert!(!sealed.windows(5).any(|w| w == b"hello"));
    assert_eq!(
        rpc(method::VAULT_OPEN, &[&key, b"history:conv-1", &sealed]).unwrap()[0],
        b"hello"
    );
    assert!(
        rpc(
            method::VAULT_OPEN,
            &[&[8u8; 32], b"history:conv-1", &sealed]
        )
        .is_err(),
        "wrong key"
    );
    assert!(
        rpc(method::VAULT_OPEN, &[&key, b"history:conv-2", &sealed]).is_err(),
        "wrong context"
    );
    let mut bad = sealed.clone();
    *bad.last_mut().unwrap() ^= 1;
    assert!(
        rpc(method::VAULT_OPEN, &[&key, b"history:conv-1", &bad]).is_err(),
        "tampered"
    );
    assert!(
        rpc(method::VAULT_OPEN, &[&key, b"x", &sealed[..10]]).is_err(),
        "truncated"
    );
}

pub fn derive_key_separates_purposes() {
    let secret = [5u8; 32];
    let a = rpc(method::DERIVE_KEY, &[&secret, b"purpose a"])
        .unwrap()
        .remove(0);
    let b = rpc(method::DERIVE_KEY, &[&secret, b"purpose b"])
        .unwrap()
        .remove(0);
    assert_eq!(a.len(), 32);
    assert_ne!(a, b, "different labels give unrelated keys");
    assert_eq!(
        a,
        rpc(method::DERIVE_KEY, &[&secret, b"purpose a"]).unwrap()[0],
        "deterministic"
    );
    assert_ne!(
        a,
        rpc(method::DERIVE_KEY, &[&[6u8; 32], b"purpose a"]).unwrap()[0],
        "depends on the secret"
    );
}

pub fn api_errors_are_returned_not_panicked() {
    assert!(rpc(method::KEY_PACKAGE, &[&1234u32.to_le_bytes()]).is_err());
    assert!(rpc(method::KEY_PACKAGE, &[]).is_err(), "missing argument");
    assert!(rpc(9999, &[]).is_err(), "unknown method");
    assert_eq!(
        rpc(method::USERNAME_CANONICALIZE, &[b"Alice_1"]).unwrap()[0],
        b"alice_1"
    );
    assert!(rpc(method::USERNAME_CANONICALIZE, &[b"no spaces"]).is_err());
}

pub fn api_password_login_through_the_byte_api() {
    let setup = ServerSetup::<YapOpaque>::new(&mut OsRng);
    let (user, pw): (&[u8], &[u8]) = (b"alice", b"correct horse battery staple");

    // Registration, with the server half done directly.
    let mut start = rpc(method::AUTH_REGISTER_START, &[pw]).unwrap();
    let request = start.remove(1);
    let response = ServerRegistration::<YapOpaque>::start(
        &setup,
        RegistrationRequest::deserialize(&request).unwrap(),
        user,
    )
    .unwrap()
    .message
    .serialize();
    let upload = rpc(
        method::AUTH_REGISTER_FINISH,
        &[&start[0], pw, user, SERVER_ID, &response],
    )
    .unwrap()
    .remove(0);
    let record =
        ServerRegistration::finish(RegistrationUpload::<YapOpaque>::deserialize(&upload).unwrap());

    // Login.
    let mut start = rpc(method::AUTH_LOGIN_START, &[pw]).unwrap();
    let request = start.remove(1);
    let server = ServerLogin::start(
        &mut OsRng,
        &setup,
        Some(record),
        CredentialRequest::deserialize(&request).unwrap(),
        user,
        ServerLoginParameters {
            context: Some(CONTEXT),
            identifiers: Identifiers {
                client: Some(user),
                server: Some(SERVER_ID),
            },
        },
    )
    .unwrap();
    let out = rpc(
        method::AUTH_LOGIN_FINISH,
        &[&start[0], pw, user, SERVER_ID, &server.message.serialize()],
    )
    .unwrap();
    assert!(!out[1].is_empty(), "session key");
}

// ----- groups -----

/// Alice creates a group of three: alice/phone, bob/laptop, carol/phone, all on one epoch.
fn trio() -> (Device, Device, Device) {
    let (alice, bob) = paired();
    let carol = Device::new(b"carol/phone").unwrap();
    let (commit, welcome) = alice
        .add_members(GID, &[&carol.key_package().unwrap()])
        .unwrap();
    bob.apply_commit(GID, &commit).unwrap();
    carol.join(&welcome).unwrap();
    (alice, bob, carol)
}

pub fn group_roster_lists_every_device_with_its_leaf() {
    let (alice, bob, carol) = trio();
    for d in [&alice, &bob, &carol] {
        let roster = d.roster(GID).unwrap();
        assert_eq!(roster.len(), 3);
        let ids: Vec<&[u8]> = roster.iter().map(|r| r.identity.as_slice()).collect();
        assert!(ids.contains(&&b"alice/phone"[..]));
        assert!(ids.contains(&&b"bob/laptop"[..]));
        assert!(ids.contains(&&b"carol/phone"[..]));
    }
    assert_eq!(
        alice.roster(GID).unwrap(),
        bob.roster(GID).unwrap(),
        "everyone sees the same roster"
    );
}

pub fn group_typing_frames_carry_a_verified_sender() {
    let (alice, bob, carol) = trio();
    let frame = bob
        .typing_seal(GID, 4, typing::MODE_PREVIEW, "hi all")
        .unwrap();
    for d in [&alice, &carol] {
        let f = d.typing_open(GID, &frame).unwrap();
        assert_eq!((f.seq, f.mode, f.text.as_str()), (4, 0, "hi all"));
        assert_eq!(f.sender, b"bob/laptop");
    }

    // Indicator mode carries no text at all.
    let frame = carol
        .typing_seal(GID, 1, typing::MODE_INDICATOR, "secret")
        .unwrap();
    let f = alice.typing_open(GID, &frame).unwrap();
    assert_eq!(
        (f.mode, f.text.as_str(), f.sender.as_slice()),
        (1, "", &b"carol/phone"[..])
    );

    // Every member holds the shared key, but only the real sender can sign: Carol cannot pass
    // a frame off as Bob's by editing the leaf inside it, and a flipped bit anywhere fails.
    let mut bad = bob.typing_seal(GID, 5, typing::MODE_PREVIEW, "x").unwrap();
    *bad.last_mut().unwrap() ^= 1;
    assert!(alice.typing_open(GID, &bad).is_err(), "bad signature");
    let key = carol.typing_key(GID).unwrap();
    let bob_leaf = alice
        .roster(GID)
        .unwrap()
        .into_iter()
        .find(|r| r.identity == b"bob/laptop")
        .unwrap()
        .leaf;
    let mut forged = typing::seal(
        &key,
        carol.epoch(GID).unwrap(),
        GID,
        9,
        typing::MODE_PREVIEW,
        bob_leaf,
        "I am bob",
    );
    forged.extend([0u8; typing::SIG_LEN]);
    assert!(alice.typing_open(GID, &forged).is_err(), "forged sender");
}

pub fn group_remove_member_cuts_them_off_from_later_epochs() {
    let (alice, bob, carol) = trio();
    let before = alice.epoch(GID).unwrap();

    // Removing nobody in particular fails; removing yourself is not possible either.
    assert!(alice.remove_members_staged(GID, &[b"nobody/"]).is_err());
    assert!(alice.remove_members_staged(GID, &[b"alice/"]).is_err());

    // Staged: nothing changes until confirmed.
    let commit = alice.remove_members_staged(GID, &[b"carol/"]).unwrap();
    assert_eq!(alice.epoch(GID).unwrap(), before);
    alice.confirm_pending(GID).unwrap();
    bob.apply_commit(GID, &commit).unwrap();
    carol.apply_commit(GID, &commit).unwrap();

    assert_eq!(alice.epoch(GID).unwrap(), before + 1);
    assert_eq!(alice.roster(GID).unwrap().len(), 2);
    assert!(!carol.is_active(GID).unwrap(), "carol is out");
    assert!(
        carol.typing_key(GID).is_err(),
        "carol cannot derive the new typing key"
    );
    let secret = |d: &Device| d.export_secret(GID, "call", b"", 32);
    assert_eq!(secret(&alice).unwrap(), secret(&bob).unwrap());
    assert!(secret(&carol).is_err(), "nor the new call key");

    let ct = alice.encrypt(GID, b"carol must not read this").unwrap();
    assert_eq!(
        bob.decrypt(GID, &ct).unwrap().plaintext,
        b"carol must not read this"
    );
    assert!(carol.decrypt(GID, &ct).is_err());
}

pub fn group_remove_all_devices_of_one_account_in_one_commit() {
    let (alice, bob) = paired();
    let bob_tablet = Device::new(b"bob/tablet").unwrap();
    let (commit, welcome) = alice
        .add_members(GID, &[&bob_tablet.key_package().unwrap()])
        .unwrap();
    bob.apply_commit(GID, &commit).unwrap();
    bob_tablet.join(&welcome).unwrap();
    assert_eq!(alice.roster(GID).unwrap().len(), 3);

    let commit = alice.remove_members_staged(GID, &[b"bob/"]).unwrap();
    alice.confirm_pending(GID).unwrap();
    assert_eq!(
        alice.roster(GID).unwrap().len(),
        1,
        "both of bob's devices are gone"
    );
    bob.apply_commit(GID, &commit).unwrap();
    bob_tablet.apply_commit(GID, &commit).unwrap();
    assert!(!bob.is_active(GID).unwrap() && !bob_tablet.is_active(GID).unwrap());
}

pub fn group_exporter_secrets_match_per_label_and_epoch() {
    let (alice, bob, carol) = trio();
    let s = |d: &Device, label: &str| d.export_secret(GID, label, b"ctx", 32).unwrap();
    assert_eq!(
        s(&alice, "yappitron call v1"),
        s(&carol, "yappitron call v1")
    );
    assert_ne!(s(&alice, "yappitron call v1"), s(&alice, "other label"));
    assert_ne!(
        alice.export_secret(GID, "x", b"a", 32).unwrap(),
        alice.export_secret(GID, "x", b"b", 32).unwrap()
    );
    let dave = Device::new(b"dave/phone").unwrap();
    let old = s(&bob, "yappitron call v1");
    let (commit, _w) = alice
        .add_members(GID, &[&dave.key_package().unwrap()])
        .unwrap();
    bob.apply_commit(GID, &commit).unwrap();
    assert_ne!(old, s(&bob, "yappitron call v1"), "rotates with membership");
}

pub fn kdf_slow_is_deterministic_salted_and_strict() {
    let pin = b"1234";
    let salt = b"0123456789abcdef";
    let a = rpc(method::KDF_SLOW, &[pin, salt]).unwrap().remove(0);
    assert_eq!(a.len(), 32);
    assert_eq!(
        a,
        rpc(method::KDF_SLOW, &[pin, salt]).unwrap()[0],
        "same PIN and salt, same key"
    );
    assert_ne!(
        a,
        rpc(method::KDF_SLOW, &[pin, b"fedcba9876543210"]).unwrap()[0],
        "a different salt gives a different key"
    );
    assert_ne!(
        a,
        rpc(method::KDF_SLOW, &[b"4321", salt]).unwrap()[0],
        "a wrong PIN gives another key"
    );
    assert!(
        rpc(method::KDF_SLOW, &[pin, b"short"]).is_err(),
        "salts shorter than 8 bytes are refused"
    );
}

pub fn typing_keys_stay_identical_within_epoch_and_rotate_on_commit() {
    let (alice, bob) = paired();
    let k1 = alice.typing_key(GID).unwrap();
    assert_eq!(alice.typing_key(GID).unwrap(), k1);
    assert_eq!(bob.typing_key(GID).unwrap(), k1);

    let frame_e1 = alice
        .typing_seal(GID, 1, typing::MODE_PREVIEW, "epoch one")
        .unwrap();
    assert_eq!(bob.typing_open(GID, &frame_e1).unwrap().text, "epoch one");

    // Advance epoch by adding Carol.
    let carol = Device::new(b"carol/phone").unwrap();
    let (commit, welcome) = alice
        .add_members(GID, &[&carol.key_package().unwrap()])
        .unwrap();
    let k2 = alice.typing_key(GID).unwrap();
    assert_ne!(k2, k1, "typing key must rotate immediately after commit");
    assert_eq!(alice.typing_key(GID).unwrap(), k2);

    // Cross-epoch frames must fail in both directions.
    let frame_e2 = alice
        .typing_seal(GID, 2, typing::MODE_PREVIEW, "epoch two")
        .unwrap();
    assert!(
        bob.typing_open(GID, &frame_e2).is_err(),
        "old epoch rejects new epoch frame"
    );
    assert!(
        alice.typing_open(GID, &frame_e1).is_err(),
        "new epoch rejects old epoch frame"
    );

    // After applying the commit, Bob and Carol converge on k2 and can open epoch-2 frames,
    // while epoch-1 frames remain rejected.
    bob.apply_commit(GID, &commit).unwrap();
    carol.join(&welcome).unwrap();
    assert_eq!(bob.typing_key(GID).unwrap(), k2);
    assert_eq!(carol.typing_key(GID).unwrap(), k2);
    assert_eq!(bob.typing_open(GID, &frame_e2).unwrap().text, "epoch two");
    assert_eq!(carol.typing_open(GID, &frame_e2).unwrap().text, "epoch two");
    assert!(bob.typing_open(GID, &frame_e1).is_err());
}

pub fn api_parallel_registrations_and_logins_succeed() {
    let setup = ServerSetup::<YapOpaque>::new(&mut OsRng);
    let users: [(&[u8], &[u8]); 4] = [
        (b"alice_p", b"password-one-111"),
        (b"bob_p", b"password-two-222"),
        (b"carol_p", b"password-three-333"),
        (b"dave_p", b"password-four-444"),
    ];

    // Start all 4 registrations before finishing any of them.
    let started_regs: Vec<(Vec<u8>, Vec<u8>)> = users
        .iter()
        .map(|&(_u, pw)| {
            let mut s = rpc(method::AUTH_REGISTER_START, &[pw]).unwrap();
            let req = s.remove(1);
            let handle = s.remove(0);
            (handle, req)
        })
        .collect();

    // Finish in reverse order.
    let mut records: Vec<Option<Record>> = vec![None, None, None, None];
    for (idx, ((user, pw), (handle, req))) in users.iter().zip(started_regs).enumerate().rev() {
        let response = ServerRegistration::<YapOpaque>::start(
            &setup,
            RegistrationRequest::deserialize(&req).unwrap(),
            user,
        )
        .unwrap()
        .message
        .serialize();
        let upload = rpc(
            method::AUTH_REGISTER_FINISH,
            &[&handle, pw, user, SERVER_ID, &response],
        )
        .unwrap()
        .remove(0);
        records[idx] = Some(ServerRegistration::finish(
            RegistrationUpload::<YapOpaque>::deserialize(&upload).unwrap(),
        ));
    }

    // Start all 4 logins in parallel before finishing any of them.
    let started_logins: Vec<(Vec<u8>, Vec<u8>)> = users
        .iter()
        .map(|&(_u, pw)| {
            let mut s = rpc(method::AUTH_LOGIN_START, &[pw]).unwrap();
            let req = s.remove(1);
            let handle = s.remove(0);
            (handle, req)
        })
        .collect();

    for ((user, pw), (record, (handle, req))) in users
        .iter()
        .zip(records.into_iter().zip(started_logins))
        .rev()
    {
        let params = || ServerLoginParameters {
            context: Some(CONTEXT),
            identifiers: Identifiers {
                client: Some(user),
                server: Some(SERVER_ID),
            },
        };
        let server = ServerLogin::start(
            &mut OsRng,
            &setup,
            record,
            CredentialRequest::deserialize(&req).unwrap(),
            user,
            params(),
        )
        .unwrap();
        let out = rpc(
            method::AUTH_LOGIN_FINISH,
            &[&handle, pw, user, SERVER_ID, &server.message.serialize()],
        )
        .unwrap();
        let finished = server
            .state
            .finish(
                CredentialFinalization::deserialize(&out[0]).unwrap(),
                params(),
            )
            .unwrap();
        assert_eq!(out[1], finished.session_key.to_vec());
    }
}
