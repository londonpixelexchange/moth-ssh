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
tools = algorithm == "--session-tools"
stacked = algorithm == "--stacked"
panes = stacked or algorithm == "--panes"
if tools or panes:
    algorithm = None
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
    if tools:
        target = socket.socket()
        target.bind(("127.0.0.1", 0))
        target.listen(1)
        target.settimeout(8)
        port = target.getsockname()[1]
        (root / "files").mkdir()
        base = config.read_text().split("ForceCommand", 1)[0].replace(
            "DisableForwarding yes", f"AllowTcpForwarding local\nAllowStreamLocalForwarding no\nAllowAgentForwarding no\nPermitOpen 127.0.0.1:{port}")
        config.write_text(base + f"""Subsystem sftp /usr/libexec/sftp-server
ForceCommand if [ "$SSH_ORIGINAL_COMMAND" = "/usr/libexec/sftp-server" ]; then cd "{root}/files" && exec /usr/libexec/sftp-server; elif [ "$SSH_ORIGINAL_COMMAND" = "fixture" ]; then printf out; printf warn >&2; exit 17; else exec /bin/cat; fi
""")
    if panes:
        # The two shells only record fixture input and the real PTY geometry.
        base = config.read_text().split("ForceCommand", 1)[0]
        config.write_text(base + f"""ForceCommand cd '{root}' && stty -echo && while IFS= read -r line; do printf '%s ' "$line" >>"$$.log"; stty size >>"$$.log"; done
""")
    temp = Path(sim("get_app_container", device, bundle, "data")) / "tmp" / token
    try:
        shutil.copyfile(root / "user", temp)
        temp.chmod(0o600)
        env = dict(os.environ, SIMCTL_CHILD_MOTH_LOCAL_PIN=pin,
                   SIMCTL_CHILD_MOTH_TEST_ID=token,
                   SIMCTL_CHILD_MOTH_LOCAL_USER=user,
                   SIMCTL_CHILD_MOTH_LOCAL_NAME=socket.gethostname().split(".")[0],
                   SIMCTL_CHILD_MOTH_LOCAL_PORT=str(listener.getsockname()[1]))
        if tools:
            env["SIMCTL_CHILD_MOTH_TEST_FORWARD"] = str(port)
        if algorithm:
            env["SIMCTL_CHILD_MOTH_TEST_VAULT"] = ("biometric" if "--biometric" in sys.argv else
                "keychain" if "--keychain" in sys.argv else "passphrase")
            env["SIMCTL_CHILD_MOTH_TEST_CLASSIC"] = "0" if algorithm == "mldsa44-ed25519" else "1"
        public = Path("/etc/ssh/ssh_host_ed25519_key.pub")
        if public.exists():
            env["SIMCTL_CHILD_MOTH_NORMAL_PIN"] = sp.check_output(
                ["ssh-keygen", "-lf", public], text=True).split()[1]
        if panes:
            import contextlib
            second = temp.with_name(str(uuid.uuid4()))
            with contextlib.ExitStack() as stack:
                stack.callback(second.unlink, missing_ok=True)
                shutil.copyfile(temp, second)
                second.chmod(0o600)
                if stacked:
                    env["SIMCTL_CHILD_MOTH_TEST_STACKED"] = "1"
                env["SIMCTL_CHILD_MOTH_TEST_PANES"] = second.name
                sim("launch", "--terminate-running-process", device, bundle, env=env)
                for _ in range(2):
                    peer = stack.enter_context(listener.accept()[0])
                    server = stack.enter_context(sp.Popen([shutil.which("sshd"), "-i", "-e", "-f", config],
                                                          stdin=peer, stdout=peer, stderr=sp.DEVNULL))
                    stack.callback(server.terminate)
                listener.close()
                stack.callback(sim, "terminate", device, bundle)
                for _ in range(250):
                    rows = [log.read_text().splitlines() for log in root.glob("*.log")]
                    if len(rows)==2 and all(len(lines)>=4 and len(lines[-1].split())==3 for lines in rows):
                        break
                    time.sleep(.1)
                else:
                    raise RuntimeError(f"Incomplete two-pane output {rows}")
                rows.sort(key=lambda lines: lines[-1])
                for lines,final in zip(rows, ["second","solo"]):
                    assert [line.split()[0] for line in lines] == ["both","resized","swapped",final], rows
                spans = [[int(line.split()[1 if stacked else 2]) for line in lines] for lines in rows]
                second_tab, first_tab = spans
                assert first_tab[1] > first_tab[0] > first_tab[2], spans
                assert second_tab[1] < second_tab[0] < second_tab[2], spans
                assert first_tab[3] > first_tab[1], spans
                print("Two SSH shells preserved through resize, swap, reorder, broadcast and detach", spans)
            sys.exit()
        sim("launch", "--terminate-running-process", device, bundle, env=env)
        conn, _ = listener.accept()
        listener.close()
        with conn:
            print("Loopback connection accepted. Listener closed.", flush=True)
            with sp.Popen([shutil.which("sshd"), "-i", "-e", "-f", config],
                   stdin=conn, stdout=conn, stderr=sp.DEVNULL) as server:
                if tools:
                    marker = temp.with_suffix(".port")
                    try:
                        for _ in range(300):
                            if marker.exists() or server.poll() is not None:
                                break
                            time.sleep(0.1)
                        local = int(marker.read_text())
                        if (root / "files/sample.bin").read_bytes() != bytes(range(256)) * 512:
                            raise RuntimeError("Unexpected SFTP contents")
                        with socket.create_connection(("127.0.0.1", local), timeout=8) as client:
                            client.sendall(b"client")
                            peer, _ = target.accept()
                            with peer:
                                peer.settimeout(8)
                                if peer.recv(6, socket.MSG_WAITALL) != b"client":
                                    raise RuntimeError("Forwarded data missing")
                                peer.sendall(b"reply")
                                if client.recv(5, socket.MSG_WAITALL) != b"reply":
                                    raise RuntimeError("Forwarding reply missing")
                                marker.unlink()
                                if client.recv(1) != b"":
                                    raise RuntimeError("Active stream not closed")
                        print("SSH exec, SFTP, forwarding and cancellation passed", flush=True)
                    finally:
                        target.close()
                        marker.unlink(missing_ok=True)
                        sp.run(["xcrun","simctl","terminate",device,bundle],check=False)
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
                    server.wait(timeout=10 if algorithm or tools else 1800)
                except sp.TimeoutExpired:
                    server.kill()
                    raise
    finally:
        temp.unlink(missing_ok=True)
