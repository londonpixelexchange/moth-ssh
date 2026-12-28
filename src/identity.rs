use super::*;
use zeroize::Zeroizing;

impl Policy {
    pub(super) fn permits_identity(self, a: Algorithm) -> bool {
        self.permits(a.clone())
            || a == Algorithm::MlDsa87P384
            || (self != Self::Composite
                && matches!(a, Algorithm::Ecdsa { .. } | Algorithm::Rsa { .. }))
    }
}

fn prepare(
    kind: u8,
    input: &[u8],
    password: &[u8],
    protection: &[u8],
) -> Option<(Zeroizing<String>, String, String)> {
    if input.len() >= SECRET_SIZE {
        return None;
    }
    let mut rng = key::safe_rng();
    let mut private = match kind {
        0 => {
            let p = PrivateKey::from_openssh(input).ok()?;
            if p.is_encrypted() {
                p.decrypt(password).ok()?
            } else {
                p
            }
        }
        5 | 6 => PrivateKey::from(
            ssh_key::private::RsaKeypair::random(&mut rng, if kind == 5 { 3072 } else { 4096 })
                .ok()?,
        ),
        _ => PrivateKey::random(
            &mut rng,
            match kind {
                1 => Algorithm::Ed25519,
                2 => Algorithm::Ecdsa {
                    curve: EcdsaCurve::NistP256,
                },
                3 => Algorithm::Ecdsa {
                    curve: EcdsaCurve::NistP384,
                },
                4 => Algorithm::Ecdsa {
                    curve: EcdsaCurve::NistP521,
                },
                7 => Algorithm::MlDsa44Ed25519,
                8 => Algorithm::MlDsa87P384,
                _ => return None,
            },
        )
        .ok()?,
    };
    if !Policy::Automatic.permits_identity(private.algorithm()) {
        return None;
    }
    private.set_comment("");
    let public = private.public_key().to_openssh().ok()?;
    let fingerprint = private
        .public_key()
        .fingerprint(HashAlg::Sha256)
        .to_string();
    let stored = if protection.is_empty() {
        private
    } else {
        private.encrypt(&mut rng, protection).ok()?
    };
    let encoded = stored.to_openssh(ssh_key::LineEnding::LF).ok()?;
    Some((encoded, public, fingerprint))
}

const SECRET_SIZE: usize = 65536;
const PUBLIC_SIZE: usize = 16384;
const FINGERPRINT_SIZE: usize = 128;

// The caller may reuse its output buffers for successive imports. Clear the
// entire previous result, including bytes beyond the next C string terminator.
unsafe fn clear_outputs(secret: *mut u8, public: *mut u8, fp: *mut u8) {
    unsafe {
        secret.write_bytes(0, SECRET_SIZE);
        public.write_bytes(0, PUBLIC_SIZE);
        fp.write_bytes(0, FINGERPRINT_SIZE);
    }
}

/// # Safety
/// Two borrowed C strings and three disjoint writable buffers as specified in MothSSH.h.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_identity(
    kind: u8,
    input: *const c_char,
    password: *const c_char,
    secret: *mut u8,
    public: *mut u8,
    fp: *mut u8,
) -> i32 {
    if unsafe { CStr::from_ptr(password) }.to_bytes().is_empty() {
        unsafe { clear_outputs(secret, public, fp) };
        return -1;
    }
    unsafe { moth_prepare_identity(kind, input, password, password, secret, public, fp) }
}

/// # Safety
/// Three borrowed C strings and three disjoint output buffers as in MothSSH.h.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_prepare_identity(
    kind: u8,
    input: *const c_char,
    password: *const c_char,
    protection: *const c_char,
    secret: *mut u8,
    public: *mut u8,
    fp: *mut u8,
) -> i32 {
    unsafe { clear_outputs(secret, public, fp) };
    std::panic::catch_unwind(|| unsafe {
        let output_pass = CStr::from_ptr(protection).to_bytes();
        let bytes = CStr::from_ptr(input).to_bytes();
        let pass = CStr::from_ptr(password).to_bytes();
        let (s, p, f) = std::thread::scope(|scope| {
            std::thread::Builder::new()
                .stack_size(8 * 1024 * 1024)
                .spawn_scoped(scope, || prepare(kind, bytes, pass, output_pass))
                .ok()?
                .join()
                .ok()?
        })?;
        if s.len() >= SECRET_SIZE || p.len() >= PUBLIC_SIZE || f.len() >= FINGERPRINT_SIZE {
            return None;
        }
        for (value, dst) in [
            (s.as_bytes(), secret),
            (p.as_bytes(), public),
            (f.as_bytes(), fp),
        ] {
            std::ptr::copy_nonoverlapping(value.as_ptr(), dst, value.len());
        }
        Some(0)
    })
    .ok()
    .flatten()
    .unwrap_or(-1)
}
