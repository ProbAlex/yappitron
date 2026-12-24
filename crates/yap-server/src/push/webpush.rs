//! Web Push: RFC 8030 delivery, RFC 8291 payload encryption (`aes128gcm`), RFC 8292 VAPID.
//!
//! Built from `p256`, `hkdf`, `aes-gcm` and `sha2` only. The encryption is proven against the
//! RFC 8291 Appendix A example in the tests below.

use aes_gcm::aead::Aead;
use aes_gcm::{Aes128Gcm, KeyInit, Nonce};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use hkdf::Hkdf;
use p256::PublicKey;
use p256::SecretKey;
use p256::ecdh::diffie_hellman;
use p256::ecdsa::signature::Signer;
use p256::ecdsa::{Signature, SigningKey};
use p256::elliptic_curve::sec1::ToEncodedPoint;
use serde_json::json;
use sha2::Sha256;
use url::Url;

/// The record size written into the header. One record is enough for a notification.
pub const RECORD_SIZE: u32 = 4096;
/// Largest plaintext that still fits one record (the record keeps a padding byte and a tag).
pub const MAX_PLAINTEXT: usize = RECORD_SIZE as usize - 17;
/// VAPID tokens live for 12 hours (the limit is 24).
const VAPID_TTL_SECS: u64 = 12 * 3600;

#[derive(Debug, PartialEq, Eq)]
pub enum EncryptError {
    BadSubscriberKey,
    TooLarge,
}

/// Encrypt `plaintext` for a browser with public key `ua_public` (65-byte uncompressed point) and
/// auth secret `auth` (16 bytes). The ephemeral key and the salt are parameters so the RFC test can
/// fix them; production passes fresh random values (see `encrypt`).
pub fn encrypt_with(
    plaintext: &[u8],
    ua_public: &[u8],
    auth: &[u8],
    as_secret: &SecretKey,
    salt: &[u8; 16],
) -> Result<Vec<u8>, EncryptError> {
    if plaintext.len() > MAX_PLAINTEXT {
        return Err(EncryptError::TooLarge);
    }
    let ua_key =
        PublicKey::from_sec1_bytes(ua_public).map_err(|_| EncryptError::BadSubscriberKey)?;
    if auth.len() != 16 {
        return Err(EncryptError::BadSubscriberKey);
    }
    let as_public = as_secret.public_key().to_encoded_point(false);
    let as_public = as_public.as_bytes();

    // ecdh_secret is the x coordinate only (RFC 8291 section 3.4).
    let shared = diffie_hellman(as_secret.to_nonzero_scalar(), ua_key.as_affine());

    // IKM = HKDF(salt = auth_secret, ikm = ecdh_secret, info = "WebPush: info" || 0 || ua || as)
    let mut key_info = b"WebPush: info\0".to_vec();
    key_info.extend_from_slice(ua_public);
    key_info.extend_from_slice(as_public);
    let mut ikm = [0u8; 32];
    Hkdf::<Sha256>::new(Some(auth), shared.raw_secret_bytes())
        .expand(&key_info, &mut ikm)
        .expect("32 bytes is a valid length");

    // The content encryption key and nonce come from the salt (RFC 8188 section 2.2 and 2.3).
    let prk = Hkdf::<Sha256>::new(Some(salt), &ikm);
    let mut cek = [0u8; 16];
    prk.expand(b"Content-Encoding: aes128gcm\0", &mut cek)
        .expect("16 bytes is a valid length");
    let mut nonce = [0u8; 12];
    prk.expand(b"Content-Encoding: nonce\0", &mut nonce)
        .expect("12 bytes is a valid length");

    // One record: the plaintext, then the padding delimiter 0x02 (the last record's marker).
    let mut padded = Vec::with_capacity(plaintext.len() + 1);
    padded.extend_from_slice(plaintext);
    padded.push(0x02);
    let cipher = Aes128Gcm::new_from_slice(&cek).expect("16-byte key");
    let ciphertext = cipher
        .encrypt(Nonce::from_slice(&nonce), padded.as_slice())
        .expect("AES-GCM encryption does not fail for these lengths");

    // Header: salt (16) || record size (4, big endian) || key id length (1) || key id (the sender's
    // public key, 65 bytes).
    let mut body = Vec::with_capacity(86 + ciphertext.len());
    body.extend_from_slice(salt);
    body.extend_from_slice(&RECORD_SIZE.to_be_bytes());
    body.push(as_public.len() as u8);
    body.extend_from_slice(as_public);
    body.extend_from_slice(&ciphertext);
    Ok(body)
}

/// Encrypt with a fresh ephemeral key and salt.
pub fn encrypt(plaintext: &[u8], ua_public: &[u8], auth: &[u8]) -> Result<Vec<u8>, EncryptError> {
    use rand::RngCore;
    let secret = SecretKey::random(&mut rand::rngs::OsRng);
    let mut salt = [0u8; 16];
    rand::rngs::OsRng.fill_bytes(&mut salt);
    encrypt_with(plaintext, ua_public, auth, &secret, &salt)
}

/// The application server's VAPID key pair (ES256). The public half is what browsers subscribe with.
pub struct Vapid {
    key: SigningKey,
    public: Vec<u8>,
}

impl Vapid {
    /// From the 32-byte private scalar (as stored, sealed, in the database).
    pub fn from_scalar(bytes: &[u8]) -> Result<Self, &'static str> {
        let secret = SecretKey::from_slice(bytes).map_err(|_| "invalid VAPID key")?;
        Ok(Self {
            key: SigningKey::from(&secret),
            public: secret
                .public_key()
                .to_encoded_point(false)
                .as_bytes()
                .to_vec(),
        })
    }

    pub fn generate() -> Self {
        let secret = SecretKey::random(&mut rand::rngs::OsRng);
        Self::from_scalar(&secret.to_bytes()).expect("a generated key is valid")
    }

    pub fn scalar(&self) -> Vec<u8> {
        self.key.to_bytes().to_vec()
    }

    /// The public key in the form browsers and `/push/config` use: base64url, uncompressed.
    pub fn public_b64(&self) -> String {
        B64.encode(&self.public)
    }

    /// The `Authorization` header for one push to `endpoint`. `sub` is the operator's contact,
    /// `https://<domain>`. The audience is the push service's origin, as RFC 8292 requires.
    pub fn authorization(&self, endpoint: &Url, sub: &str, now_secs: u64) -> String {
        let header = B64.encode(br#"{"typ":"JWT","alg":"ES256"}"#);
        let claims = json!({
            "aud": endpoint.origin().ascii_serialization(),
            "exp": now_secs + VAPID_TTL_SECS,
            "sub": sub,
        });
        let input = format!("{header}.{}", B64.encode(claims.to_string()));
        let sig: Signature = self.key.sign(input.as_bytes());
        format!(
            "vapid t={input}.{}, k={}",
            B64.encode(sig.to_bytes()),
            self.public_b64()
        )
    }
}

/// The request never got an answer. The reqwest error is dropped on purpose: its text contains the
/// endpoint, and endpoints are never logged.
#[derive(Debug)]
pub struct Unreachable;

/// Deliver one encrypted message. Returns the push service's status.
pub async fn post(
    client: &reqwest::Client,
    endpoint: &Url,
    authorization: &str,
    body: Vec<u8>,
    ttl_secs: u32,
    urgent: bool,
    topic: &str,
) -> Result<reqwest::StatusCode, Unreachable> {
    client
        .post(endpoint.clone())
        .header("TTL", ttl_secs.to_string())
        .header("Urgency", if urgent { "high" } else { "normal" })
        .header("Topic", topic)
        .header("Content-Encoding", "aes128gcm")
        .header("Content-Type", "application/octet-stream")
        .header("Authorization", authorization)
        .body(body)
        .send()
        .await
        .map(|r| r.status())
        .map_err(|_| Unreachable)
}

#[cfg(test)]
mod tests {
    use super::*;
    use p256::ecdsa::VerifyingKey;
    use p256::ecdsa::signature::Verifier;

    // RFC 8291 Appendix A, the inputs and the final body, with the base64url line breaks removed.
    const PLAINTEXT: &str = "When I grow up, I want to be a watermelon";
    const AS_PRIVATE: &str = "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw";
    const UA_PUBLIC: &str = concat!(
        "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcx",
        "aOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
    );
    const AS_PUBLIC: &str = concat!(
        "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIg",
        "Dll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"
    );
    const SALT: &str = "DGv6ra1nlYgDCS1FRnbzlw";
    const AUTH: &str = "BTBZMqHH6r4Tts7J_aSIgg";
    // Section 5 / Appendix A: the header (86 octets, salt || rs || idlen || as_public) and the
    // ciphertext (58 octets). Each is base64url on its own, so each is decoded on its own.
    const HEADER: &str = concat!(
        "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27ml",
        "mlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"
    );
    const CIPHERTEXT: &str = concat!(
        "8pfeW0KbunFT06SuDKoJH9Ql87S1QUrdirN6GcG7sFz1y1sqLgVi1VhjVkHsUoEs",
        "bI_0LpXMuGvnzQ"
    );

    fn b64(s: &str) -> Vec<u8> {
        B64.decode(s).expect("valid base64url")
    }

    #[test]
    fn matches_rfc_8291_appendix_a() {
        let as_secret = SecretKey::from_slice(&b64(AS_PRIVATE)).unwrap();
        // The fixed ephemeral key really is the one the RFC publishes.
        assert_eq!(
            as_secret.public_key().to_encoded_point(false).as_bytes(),
            &b64(AS_PUBLIC)[..]
        );
        let salt: [u8; 16] = b64(SALT).try_into().unwrap();
        let body = encrypt_with(
            PLAINTEXT.as_bytes(),
            &b64(UA_PUBLIC),
            &b64(AUTH),
            &as_secret,
            &salt,
        )
        .unwrap();
        let expected: Vec<u8> = [b64(HEADER), b64(CIPHERTEXT)].concat();
        assert_eq!(expected.len(), 86 + 58);
        assert_eq!(body, expected);
    }

    #[test]
    fn rejects_oversized_and_bad_keys() {
        let ua = b64(UA_PUBLIC);
        assert_eq!(
            encrypt(&vec![0u8; MAX_PLAINTEXT + 1], &ua, &b64(AUTH)),
            Err(EncryptError::TooLarge)
        );
        assert_eq!(
            encrypt(b"x", &[4u8; 65], &b64(AUTH)),
            Err(EncryptError::BadSubscriberKey)
        );
        assert_eq!(
            encrypt(b"x", &ua, &[0u8; 8]),
            Err(EncryptError::BadSubscriberKey)
        );
    }

    #[test]
    fn vapid_authorization_verifies_and_has_the_right_claims() {
        let vapid = Vapid::generate();
        let endpoint = Url::parse("https://push.example.test/send/abc?x=1").unwrap();
        let header = vapid.authorization(&endpoint, "https://yap.example.test", 1_000_000);
        let rest = header.strip_prefix("vapid t=").expect("vapid scheme");
        let (jwt, k) = rest.split_once(", k=").expect("k parameter");
        assert_eq!(k, vapid.public_b64());
        let parts: Vec<&str> = jwt.split('.').collect();
        assert_eq!(parts.len(), 3);
        let claims: serde_json::Value =
            serde_json::from_slice(&b64(parts[1])).expect("claims are JSON");
        // The audience is the origin only: no path, no query.
        assert_eq!(claims["aud"], "https://push.example.test");
        assert_eq!(claims["sub"], "https://yap.example.test");
        assert_eq!(claims["exp"], 1_000_000 + VAPID_TTL_SECS);
        // ES256 signature: raw r || s, 64 bytes, over "header.claims".
        let verifying = VerifyingKey::from_sec1_bytes(&b64(k)).unwrap();
        let sig = Signature::from_slice(&b64(parts[2])).unwrap();
        verifying
            .verify(format!("{}.{}", parts[0], parts[1]).as_bytes(), &sig)
            .expect("signature verifies");
    }

    #[test]
    fn vapid_key_round_trips_through_storage_form() {
        let vapid = Vapid::generate();
        let again = Vapid::from_scalar(&vapid.scalar()).unwrap();
        assert_eq!(vapid.public_b64(), again.public_b64());
        assert_eq!(vapid.public_b64().len(), 87, "65 bytes, unpadded base64url");
    }
}
