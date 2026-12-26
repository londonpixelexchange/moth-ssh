"""Run one interactive shell over a single loopback SSH connection."""
import os
from pathlib import Path
import pwd
import shutil
import socket
import subprocess as sp
import sys
import tempfile
import time
import uuid

if os.getuid() == 0:
    raise SystemExit("Run as an ordinary user")
user = pwd.getpwuid(os.getuid()).pw_name
device = sys.argv[1]
algorithm = sys.argv[2] if len(sys.argv) > 2 else None
if algorithm and algorithm not in ("ed25519", "ecdsa", "rsa", "mldsa44-ed25519"):
    raise SystemExit("Unsupported fixture type")
bundle = "dev.getmoth.ssh.localdemo"
def sim(*args, **kwargs):
    return sp.check_output(["xcrun", "simctl", *args], text=True, **kwargs).strip()

with tempfile.TemporaryDirectory() as folder, socket.socket() as listener:
    root = Path(folder)
    for key in ("host", "user"):
        sp.run(["ssh-keygen", "-q", "-t", algorithm if key == "user" and algorithm else "mldsa44-ed25519", "-N", "",
                "-C", "", "-f", root / key], check=True)
    pin = sp.check_output(["ssh-keygen", "-lf", root / "host.pub"], text=True).split()[1]
    listener.bind(("127.0.0.1", 0))
    listener.listen(1)
    listener.settimeout(30)
    config = root / "sshd_config"
    config.write_text(f"""HostKey "{root / 'host'}"
AuthorizedKeysFile "{root / 'user.pub'}"
AllowUsers {user}
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
PermitUserRC no
KexAlgorithms mlkem768x25519-sha256
ForceCommand cd '{root}' && exec /usr/bin/env -i HOME='{root}' TERM=xterm-256color BASH_SILENCE_DEPRECATION_WARNING=1 HISTFILE=/dev/null PATH=/usr/bin:/bin:/usr/sbin:/sbin PS1='\\u@\\h \\$ ' TMOUT=900 /bin/bash --noprofile --norc -i
""")
    token = str(uuid.uuid4())
    temp = Path(sim("get_app_container", device, bundle, "data")) / "tmp" / token
    try:
        shutil.copyfile(root / "user", temp)
        temp.chmod(0o600)
        env = dict(os.environ, SIMCTL_CHILD_MOTH_LOCAL_PIN=pin,
                   SIMCTL_CHILD_MOTH_TEST_ID=token,
                   SIMCTL_CHILD_MOTH_LOCAL_USER=user,
                   SIMCTL_CHILD_MOTH_LOCAL_NAME=socket.gethostname().split(".")[0],
                   SIMCTL_CHILD_MOTH_LOCAL_PORT=str(listener.getsockname()[1]))
        if algorithm:
            env["SIMCTL_CHILD_MOTH_TEST_VAULT"] = ("biometric" if "--biometric" in sys.argv else
                "keychain" if "--keychain" in sys.argv else "passphrase")
            env["SIMCTL_CHILD_MOTH_TEST_CLASSIC"] = "0" if algorithm == "mldsa44-ed25519" else "1"
        public = Path("/etc/ssh/ssh_host_ed25519_key.pub")
        if public.exists():
            env["SIMCTL_CHILD_MOTH_NORMAL_PIN"] = sp.check_output(
                ["ssh-keygen", "-lf", public], text=True).split()[1]
        sim("launch", "--terminate-running-process", device, bundle, env=env)
        conn, _ = listener.accept()
        listener.close()
        with conn:
            print("Loopback connection accepted. Listener closed.", flush=True)
            with sp.Popen([shutil.which("sshd"), "-i", "-e", "-f", config],
                   stdin=conn, stdout=conn, stderr=sp.DEVNULL) as server:
                if algorithm:
                    marker = root / ".moth-initial-test"
                    try:
                        for _ in range(120):
                            if marker.exists() or server.poll() is not None:
                                break
                            time.sleep(0.1)
                        time.sleep(0.5)
                        if not marker.exists() or marker.read_bytes() != b"x":
                            raise RuntimeError("Initial command did not run exactly once")
                        print(algorithm, "Keychain login and initial command OK", flush=True)
                    finally:
                        sp.run(["xcrun","simctl","terminate",device,bundle],check=False)
                try:
                    server.wait(timeout=10 if algorithm else 1800)
                except sp.TimeoutExpired:
                    server.kill()
                    raise
    finally:
        temp.unlink(missing_ok=True)
