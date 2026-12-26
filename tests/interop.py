"""Run a Swift executable against a short-lived OpenSSH loopback fixture."""
import contextlib
import os
from pathlib import Path
import pwd
import shutil
import socket
import subprocess as sp
import sys
import tempfile
import time

user = pwd.getpwuid(os.getuid()).pw_name
if os.getuid() == 0:
    raise SystemExit("Use an unprivileged account")
sshd = shutil.which("sshd")
hybrid = "mlkem768x25519-sha256"
classic = "curve25519-sha256"
password = "test-only"


@contextlib.contextmanager
def server(host, exchanges):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    config = root / "sshd_config"
    config.write_text(f"""ListenAddress 127.0.0.1
Port {port}
HostKey "{root / host}"
PidFile "{root / 'pid'}"
AuthorizedKeysFile "{root / 'allowed'}"
AllowUsers {user}
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
PermitUserRC no
KexAlgorithms {exchanges}
ForceCommand read line && test "$line" = moth-input && printf 'moth-output ' && /bin/stty size
""")
    with sp.Popen([sshd, "-D", "-e", "-f", config], stderr=sp.PIPE) as daemon:
        try:
            while True:
                line = daemon.stderr.readline()
                if not line:
                    raise RuntimeError("OpenSSH fixture failed to start")
                if b"Server listening" in line:
                    break
            yield str(port)
        finally:
            daemon.terminate()
            daemon.wait(timeout=5)


def check(expected, identity, policy, pin, phrase=password):
    result = sp.run([*sys.argv[1:], port, user, root / identity, root / (pin + ".pub"),
                     str(policy), phrase], capture_output=True, text=True, timeout=30)
    actual = result.stdout.strip()
    if result.returncode or actual != expected:
        raise RuntimeError(f"{identity} policy {policy} expected {expected}, "
                           f"status {result.returncode}, result {actual[:30]}")
    print(identity, policy, actual, flush=True)


with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    for name in ["host", "user", "other", "edhost", "eduser"]:
        kind = "ed25519" if name.startswith("ed") else "mldsa44-ed25519"
        sp.run(["ssh-keygen", "-q", "-t", kind, "-f", root / name, "-C", "",
                "-N", password if name.endswith("user") else ""], check=True)
    (root / "allowed").write_bytes((root / "user.pub").read_bytes() +
                                   (root / "eduser.pub").read_bytes())
    with server("host", hybrid + "," + classic) as port:
        check("ok 1 1 1", "user", 2, "host")
        check("ok 1 1 1", "user", 0, "host")
        check("error 2", "user", 2, "host", "wrong")
        check("error 3", "eduser", 2, "host")
        check("error 4", "user", 2, "other")
        check("error 5", "other", 2, "host", "")
    with server("edhost", hybrid) as port:
        check("ok 1 0 0", "eduser", 1, "edhost")
        check("error 4", "user", 2, "edhost")
    with server("edhost", classic) as port:
        check("ok 0 0 0", "eduser", 0, "edhost")
        check("error 4", "eduser", 1, "edhost")
