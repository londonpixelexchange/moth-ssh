"""Run the simulator route probe against isolated loopback OpenSSH servers."""
import contextlib
import os
from pathlib import Path
import pwd
import shutil
import shlex
import socket
import subprocess as sp
import sys
import tempfile

if os.getuid() == 0:
    raise SystemExit("Run as an ordinary user")
device, probe = sys.argv[1:]
user = pwd.getpwuid(os.getuid()).pw_name

@contextlib.contextmanager
def server(root, i, next_port, deny, install=False, server_rekey=False):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    forwarding = "DisableForwarding yes"
    if next_port and not deny:
        forwarding = f"AllowTcpForwarding local\nPermitOpen 127.0.0.1:{next_port}"
    command = 'read line && test "$line" = route-input && printf route-output'
    if server_rekey:
        # Cross the destination's RekeyLimit before reading any client input.
        # Keep the PTY from echoing the reply into the middle of the payload.
        command = "stty -echo; printf '%98304s' '' | tr ' ' R; " + command
    if install:
        script = (Path(__file__).resolve().parents[1]/"src/live/install.sh").read_text()
        expected = "sh -c '" + script.replace("'", "'\\''") + "'"
        wrapper = root / "dispatch"
        wrapper.write_text("#!/bin/sh\nset -eu\n"
                           'if [ -z "${SSH_ORIGINAL_COMMAND:-}" ]; then '+command+'; exit; fi\n'
                           'test "$SSH_ORIGINAL_COMMAND" = '+shlex.quote(expected)+'\n'
                           'export HOME='+shlex.quote(str(root))+'\n'
                           'exec /bin/sh -c "$SSH_ORIGINAL_COMMAND"\n')
        wrapper.chmod(0o700)
        command = str(wrapper)
    config = root / f"config{i}"
    config.write_text(f"""ListenAddress 127.0.0.1
Port {port}
HostKey "{root}/host{i}"
PidFile "{root}/pid{i}"
AuthorizedKeysFile "{root}/user{i}.pub" "{root}/.ssh/authorized_keys"
AllowUsers {user}
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitUserRC no
AllowAgentForwarding no
{"RekeyLimit 32K" if server_rekey else ""}
MaxSessions {0 if next_port else (3 if install else 1)}
{forwarding}
ForceCommand {command}
""")
    with sp.Popen([shutil.which("sshd"), "-D", "-e", "-f", config], stderr=sp.PIPE) as daemon:
        try:
            for line in daemon.stderr:
                if b"Server listening" in line:
                    break
            else:
                raise RuntimeError("OpenSSH fixture failed to start")
            yield str(port)
        finally:
            daemon.terminate()
            daemon.wait(timeout=5)

with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    pins = []
    for i in range(3):
        for kind in ("host", "user"):
            sp.run(["ssh-keygen","-q","-t","ed25519","-N","","-C","","-f",root/f"{kind}{i}"],check=True)
        pins.append(sp.check_output(["ssh-keygen","-lf",root/f"host{i}.pub"],text=True).split()[1])
    # A bound, non-listening socket can silently drop SYNs on Darwin.
    with socket.socket() as local:
        local.bind(("127.0.0.1", 0))
        args = ["xcrun","simctl","spawn",device,probe,user,str(local.getsockname()[1]),"",root/"user0"]
    for invalid, expected in [("0","0 -17"), ("1","0 -16")]:
        result = sp.check_output(args, env=dict(os.environ,SIMCTL_CHILD_TEST_INVALID_NAME=invalid),
                                 text=True,timeout=20).strip()
        if result != expected:
            raise RuntimeError(f"Expected {expected}, got {result}")
    with socket.socket() as local:
        local.bind(("127.0.0.1", 0))
        args[6] = str(local.getsockname()[1])
        local.listen()
        local.settimeout(10)
        with sp.Popen(args,stdout=sp.PIPE,text=True) as client:
            try:
                with local.accept()[0] as peer:
                    peer.sendall(b"SSH-1.5-unsupported\r\n")
                result = client.communicate(timeout=10)[0].strip()
                if result != "0 -2":
                    raise RuntimeError(f"Expected SSH setup failure, got {result}")
            finally:
                if client.poll() is None:
                    client.kill()
        print("Name lookup, refusal and SSH setup distinguished",flush=True)
    for count, change, expected in [
        (1,"server rekey","0 shell"), (3,"server rekey","2 shell"),
        (1,"rekey","0 shell"), (3,"rekey","2 shell"), (2,"normal","1 shell"), (3,"normal","2 shell"),
        (3,"discover","1 2 " + pins[1]), (3,"jump mismatch","0 3 " + pins[0]),
        (3,"target mismatch","2 3 " + pins[2]), (3,"denied","1 -9"),
        (3,"wrong identity","1 -5")
    ]:
        with contextlib.ExitStack() as stack:
            entries = []
            port = None
            for i in reversed(range(count)):
                port = stack.enter_context(server(root,i,port,change == "denied" and i == 0,
                                                  server_rekey=change == "server rekey" and i == count-1))
                pin = pins[i]
                if change == "discover" and i == 1:
                    pin = ""
                if (change == "jump mismatch" and i == 0) or (change == "target mismatch" and i == 2):
                    pin = pins[1]
                key = 0 if change == "wrong identity" and i == 1 else i
                entries = [port,pin,root/f"user{key}"] + entries
            result = sp.check_output(["xcrun","simctl","spawn",device,probe,user,*entries],timeout=20,text=True,
                                     env=dict(os.environ,SIMCTL_CHILD_TEST_REKEY={"rekey":"1", "server rekey":"server"}.get(change,"0")))
            if result.strip() != expected:
                raise RuntimeError(f"{change} expected {expected}, got {result}")
            print(count-1, "jumps", change, "passed",flush=True)

    # A second channel on the same authenticated transport, with HOME confined
    # to this temporary fixture. Confirm the new key works on a fresh connection.
    with server(root,0,None,False,install=True) as port:
        public = (root/"user1.pub").read_text().strip()
        fp = sp.check_output(["ssh-keygen","-lf",root/"user1.pub"],text=True).split()[1]
        path = root/".ssh/authorized_keys"
        def check(expected):
            env=dict(os.environ,SIMCTL_CHILD_INSTALL_KEY=public,SIMCTL_CHILD_INSTALL_FP=fp,
                     SIMCTL_CHILD_EXPECT_INSTALL=str(expected))
            result=sp.check_output(["xcrun","simctl","spawn",device,probe,user,port,pins[0],root/"user0"],
                                   timeout=24,text=True,env=env)
            assert result.strip()==f"install {expected}\n0 shell",result
        check(10)
        assert path.read_text()==public+"\n"
        assert path.stat().st_mode & 0o777 == 0o600
        assert path.parent.stat().st_mode & 0o777 == 0o700
        result=sp.check_output(["xcrun","simctl","spawn",device,probe,user,port,pins[0],root/"user1"],
                               timeout=20,text=True)
        assert result.strip()=="0 shell",result
        restricted='restrict,command="echo test" '+public+" existing"
        path.write_text(restricted)
        check(11)
        assert path.read_text()==restricted
        path.write_text("# "+public)
        check(10)
        assert path.read_text()=="# "+public+"\n"+public+"\n"
        path.unlink()
        path.symlink_to(root/"user2.pub")
        original=path.read_bytes()
        check(12)
        assert path.read_bytes()==original
        print("Public key installation, login, duplicate, restricted entry and symlink checks passed")
