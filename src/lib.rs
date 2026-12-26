//! Bounded, loopback-only interoperability probe.
use russh::{ChannelMsg, Names, client, kex, keys::*};
use std::{
    ffi::{CStr, c_char},
    sync::{Arc, Mutex},
    time::Duration,
};

#[derive(Clone, Copy, PartialEq)]
enum Policy {
    Automatic,
    Hybrid,
    Composite,
}

impl Policy {
    fn config(self) -> client::Config {
        let mut config = client::Config::default();
        let mut exchanges = vec![kex::MLKEM768X25519_SHA256];
        if self == Self::Automatic {
            exchanges.push(kex::CURVE25519);
        }
        exchanges.extend([
            kex::EXTENSION_SUPPORT_AS_CLIENT,
            kex::EXTENSION_OPENSSH_STRICT_KEX_AS_CLIENT,
        ]);
        config.preferred.kex = exchanges.into();
        let mut hosts = vec![Algorithm::MlDsa44Ed25519];
        if self != Self::Composite {
            hosts.push(Algorithm::Ed25519);
        }
        config.preferred.key = hosts.into();
        config
    }

    fn permits(self, key: Algorithm) -> bool {
        key == Algorithm::MlDsa44Ed25519 || (self != Self::Composite && key == Algorithm::Ed25519)
    }
}

#[derive(Default, Copy, Clone)]
#[repr(C)]
pub struct Report {
    hybrid: u8,
    composite_host: u8,
    composite_user: u8,
    exchanges: u32,
}

struct Verifier {
    pin: PublicKey,
    policy: Policy,
    report: Arc<Mutex<Report>>,
}

impl client::Handler for Verifier {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        presented: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        Ok(
            matches!(presented, PublicKeyOrCertificate::PublicKey { key, .. }
            if key.key_data() == self.pin.key_data()),
        )
    }

    // Russh's default rekey verifier requires the originally accepted key.
    async fn kex_done(
        &mut self,
        _: Option<&[u8]>,
        names: &Names,
        _: &mut client::Session,
    ) -> Result<(), Self::Error> {
        let hybrid = names.kex == kex::MLKEM768X25519_SHA256;
        if (!hybrid && (self.policy != Policy::Automatic || names.kex != kex::CURVE25519))
            || names.key != self.pin.algorithm()
            || !self.policy.permits(names.key.clone())
        {
            return Err(russh::Error::UnknownKey);
        }
        let mut report = self.report.lock().unwrap();
        report.hybrid = hybrid as u8;
        report.composite_host = (names.key == Algorithm::MlDsa44Ed25519) as u8;
        report.exchanges = report.exchanges.saturating_add(1);
        Ok(())
    }
}

async fn probe(
    port: u16,
    user: &str,
    key: PrivateKey,
    pin: PublicKey,
    policy: Policy,
) -> Result<Report, i32> {
    if !policy.permits(key.algorithm()) {
        return Err(3);
    }
    let report = Arc::new(Mutex::new(Report::default()));
    let handler = Verifier {
        pin,
        policy,
        report: report.clone(),
    };
    let mut session = client::connect(
        Arc::new(policy.config()),
        (std::net::Ipv4Addr::LOCALHOST, port),
        handler,
    )
    .await
    .map_err(|_| 4)?;
    let composite = key.algorithm() == Algorithm::MlDsa44Ed25519;
    let identity = PrivateKeyWithHashAlg::new(Arc::new(key), None);
    if !session
        .authenticate_publickey_direct(user, identity)
        .await
        .map_err(|_| 5)?
        .success()
    {
        return Err(5);
    }
    report.lock().unwrap().composite_user = composite as u8;

    let mut channel = session.channel_open_session().await.map_err(|_| 6)?;
    channel
        .request_pty(true, "vt100", 80, 24, 0, 0, &[])
        .await
        .map_err(|_| 6)?;
    loop {
        match channel.wait().await {
            Some(ChannelMsg::WindowAdjusted { .. }) => continue,
            Some(ChannelMsg::Success) => break,
            _ => return Err(6),
        }
    }
    channel.request_shell(true).await.map_err(|_| 7)?;
    loop {
        match channel.wait().await {
            Some(ChannelMsg::WindowAdjusted { .. }) => continue,
            Some(ChannelMsg::Success) => break,
            _ => return Err(7),
        }
    }

    let before = report.lock().unwrap().exchanges;
    session.rekey_soon().await.map_err(|_| 8)?;
    while report.lock().unwrap().exchanges == before {
        if session.is_closed() {
            return Err(8);
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    channel.window_change(101, 37, 0, 0).await.map_err(|_| 9)?;
    channel.data(&b"moth-input\n"[..]).await.map_err(|_| 9)?;
    let mut received = Vec::new();
    let mut success = false;
    while let Some(message) = channel.wait().await {
        match message {
            ChannelMsg::Data { data } => {
                if received.len() + data.len() > 8192 {
                    return Err(10);
                }
                received.extend_from_slice(&data);
            }
            ChannelMsg::ExitStatus { exit_status } => success = exit_status == 0,
            ChannelMsg::Close => break,
            _ => {}
        }
    }
    let marker = b"moth-output 37 101";
    if !success || !received.windows(marker.len()).any(|w| w == marker) {
        return Err(10);
    }
    let result = *report.lock().unwrap();
    Ok(result)
}

/// Runs synchronously on a caller-owned worker thread.
///
/// # Safety
/// Input pointers must reference live NUL-terminated strings for this call.
/// The report must be writable, aligned and disjoint from all inputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_probe(
    port: u16,
    user: *const c_char,
    secret: *const c_char,
    passphrase: *const c_char,
    pin: *const c_char,
    policy: u8,
    out: *mut Report,
) -> i32 {
    if out.is_null() {
        return 1;
    }
    unsafe { out.write(Report::default()) };
    let run = || -> Result<(), i32> {
        let string = |ptr: *const c_char| {
            if ptr.is_null() {
                return Err(1);
            }
            unsafe { CStr::from_ptr(ptr) }.to_str().map_err(|_| 1)
        };
        let user = string(user)?;
        let policy = match policy {
            0 => Policy::Automatic,
            1 => Policy::Hybrid,
            2 => Policy::Composite,
            _ => return Err(1),
        };
        let pin = PublicKey::from_openssh(string(pin)?.trim()).map_err(|_| 1)?;
        let password = string(passphrase)?;
        let key = decode_secret_key(string(secret)?, (!password.is_empty()).then_some(password))
            .map_err(|_| 2)?;
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|_| 11)?;
        let result = runtime
            .block_on(async {
                tokio::time::timeout(Duration::from_secs(15), probe(port, user, key, pin, policy))
                    .await
            })
            .map_err(|_| 12)??;
        unsafe { out.write(result) };
        Ok(())
    };
    match std::panic::catch_unwind(run) {
        Ok(Ok(())) => 0,
        Ok(Err(code)) => code,
        Err(_) => 13,
    }
}
mod demo;
mod identity;
mod live;

#[cfg(test)]
mod encryption_policy_tests {
    use super::*;

    #[test]
    fn session_ciphers_match_the_encryption_inventory() {
        for policy in [Policy::Automatic, Policy::Hybrid, Policy::Composite] {
            let config = policy.config();
            let names: Vec<&str> = config.preferred.cipher.iter().map(|c| c.as_ref()).collect();
            assert_eq!(
                names,
                ["chacha20-poly1305@openssh.com", "aes256-gcm@openssh.com"]
            );
        }
    }

    #[test]
    fn only_automatic_offers_classical_key_exchange() {
        for policy in [Policy::Automatic, Policy::Hybrid, Policy::Composite] {
            let config = policy.config();
            let mut expected = vec![kex::MLKEM768X25519_SHA256];
            if policy == Policy::Automatic {
                expected.push(kex::CURVE25519);
            }
            expected.extend([
                kex::EXTENSION_SUPPORT_AS_CLIENT,
                kex::EXTENSION_OPENSSH_STRICT_KEX_AS_CLIENT,
            ]);
            assert_eq!(config.preferred.kex.as_ref(), expected.as_slice());
        }
    }

    #[test]
    fn composite_host_policy_matches_the_verifier() {
        for policy in [Policy::Automatic, Policy::Hybrid, Policy::Composite] {
            let config = policy.config();
            let mut expected = vec![Algorithm::MlDsa44Ed25519];
            if policy != Policy::Composite {
                expected.push(Algorithm::Ed25519);
            }
            assert_eq!(config.preferred.key.as_ref(), expected.as_slice());
            assert!(expected.into_iter().all(|key| policy.permits(key)));
            assert_eq!(
                policy.permits(Algorithm::Ed25519),
                policy != Policy::Composite
            );
        }
    }
}
