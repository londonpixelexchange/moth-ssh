"""Reconnect across an interrupted SSH stream and check restoration on a disposable simulator."""
from pathlib import Path
import contextlib,shlex,json,re,select,os,pwd,shutil,socket,subprocess as sp,sys,tempfile,time,uuid
from threading import Event, Thread
if os.getuid()==0: raise SystemExit("Use an unprivileged account")
device=sys.argv[1]
plain="--plain" in sys.argv
vault=os.environ.get("MOTH_RECOVERY_VAULT","")
if vault and (not plain or vault not in ("keychain","passphrase")):
    raise SystemExit("Use keychain or passphrase with --plain")
# Optional repeated foreground transitions on the same disposable plain SSH shell.
cycles=int(os.environ.get("MOTH_RECOVERY_CYCLES","1"))
background=int(os.environ.get("MOTH_BACKGROUND_SECONDS","3"))
if not (1 <= cycles <= 500 and 1 <= background <= 1800) or (cycles != 1 and not plain):
    raise SystemExit("Use 1–500 cycles with --plain and 1–1800 seconds in the background")
positions=[f"{3+i%5};{7+i%11}" for i in range(cycles+1)]
bundle="dev.getmoth.ssh.localdemo"
def sim(*args,**options):
    return sp.check_output(["xcrun","simctl",*args],text=True,**options).strip()
replies=Event()
replies.set()
def forward(a,b,downstream):
    try:
        while data:=a.recv(65536):
            if downstream:replies.wait()
            b.sendall(data)
    except OSError: pass
    try:b.shutdown(socket.SHUT_WR)
    except OSError:pass
with contextlib.ExitStack() as stack:
    root=Path(stack.enter_context(tempfile.TemporaryDirectory()))
    short=Path(stack.enter_context(tempfile.TemporaryDirectory(dir="/tmp")))
    sock=stack.enter_context(socket.socket())
    sock.bind(("127.0.0.1",0));sock.listen();sock.settimeout(30)
    port=str(sock.getsockname()[1])
    for kind in ("host","user"):
        sp.run(["ssh-keygen","-q","-t","ed25519","-N","","-C","","-f",root/kind],check=True)
    user=pwd.getpwuid(os.getuid()).pw_name
    pin=sp.check_output(["ssh-keygen","-lf",root/"host.pub"],text=True).split()[1]
    token=str(uuid.uuid4())
    data=Path(sim("get_app_container",device,bundle,"data"))
    temp=data/"tmp"/token
    stack.callback(temp.unlink,missing_ok=True)
    shutil.copyfile(root/"user",temp);temp.chmod(0o600)
    archive=data/"Library/Application Support/tabs-v1.json"
    tmux=[shutil.which("tmux"),"-S",str(short/"tmux"),"-f","/dev/null"]
    if not plain:stack.callback(sp.run,tmux+["kill-server"],stderr=sp.DEVNULL)
    wrapper=root/"dispatch"
    wrapper.write_text(f"""#!/bin/bash
case "$SSH_ORIGINAL_COMMAND" in
    *"command -v tmux"*) exit 0 ;;
    *"exec tmux -u new-session -s moth-"*) action=new ;;
    *"exec tmux -u attach-session -t =moth-"*) action=attach ;;
    *) echo unexpected >> {root}/attach; exit 1 ;;
esac
name=$(printf '%s' "$SSH_ORIGINAL_COMMAND" | /usr/bin/grep -Eo 'moth-[a-f0-9-]{{36}}')
test -n "$name" || exit 1
echo "$action $name" >> {root}/attach
export HOME={root} HISTFILE=/dev/null TERM=xterm-256color SHELL=/bin/bash
if [ "$action" = new ]; then
    exec {' '.join(tmux) if not plain else ''} new-session -s "$name" 'exec /bin/sleep 180'
fi
exec {' '.join(tmux) if not plain else ''} attach-session -t "=$name"
""")
    if plain:
        wrapper.write_text(f"""#!/bin/bash
test -z "$SSH_ORIGINAL_COMMAND" || {{ echo unexpected >> {root}/attach; exit 1; }}
stty size > "{root}/startup-grid" || exit 1
stty raw -echo icrnl || exit 1
if [ -n "{vault}" ]; then
    # Compare the received line as data. Never run client-supplied text.
    IFS= read -r -t 15 initial || exit 5
    [[ "$initial" == 'printf x >> .moth-initial-test' ]] || exit 6
fi
echo $$ >> {root}/attach
printf '\\033[35m\\033[45;30m demo \\033[0;35m\\033[0m $ '
# Ask for a different cursor position after each foreground transition.
# A live PID or buffered output alone cannot prove that input still works.
iteration=0
for position in {shlex.join(positions)}; do
    until [ -f "{root}/request-$iteration" ]; do
        [ -d "{root}" ] || exit 1
        sleep {1 if background >= 60 else 0.1}
    done
    printf '\\033[%sH\\033[6n' "$position"
    IFS= read -r -d R -t 10 answer || exit 2
    [[ "$answer" == $'\\033['"$position" ]] || exit 3
    if [ "$iteration" = 0 ]; then
        # Moving beyond both margins clamps to the visible bottom-right cell.
        printf '\\033[9999;9999H\\033[6n'
        IFS= read -r -d R -t 10 corner || exit 4
        printf '%s' "$corner" > "{root}/corner"
    fi
    touch "{root}/reply-$iteration"
    iteration=$((iteration+1))
done
exec /bin/sleep 150
""")
    wrapper.chmod(0o700)
    config=root/"config"
    config.write_text(f"""HostKey {root}/host
AuthorizedKeysFile {root}/user.pub
AllowUsers {user}
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
PermitUserRC no
ForceCommand cd {root} && exec {wrapper}
""")
    def accept():
        conn=stack.enter_context(sock.accept()[0])
        a,b=socket.socketpair()
        stack.enter_context(a)
        with b:
            server=sp.Popen([shutil.which("sshd"),"-i","-e","-f",config],stdin=b,stdout=b,stderr=sp.DEVNULL)
        def stop():
            if server.poll() is None:server.terminate()
            server.wait(timeout=6)
        stack.callback(stop)
        for pair in [(conn,a),(a,conn)]:
            t=Thread(target=forward,args=(*pair,pair[1] is conn),daemon=True);t.start()
        return conn
    def pane(n):
        for _ in range(100):
            if (root/"attach").exists() and len((root/"attach").read_text().splitlines())==n:
                time.sleep(.5)
                if plain:
                    pid=int((root/"attach").read_text().strip())
                    os.kill(pid,0)
                    return pid
                name=(root/"attach").read_text().splitlines()[0].split()[1]
                return sp.check_output(tmux+["display-message","-p","-t",name,"#{pane_pid}"]).strip()
            time.sleep(.1)
        raise RuntimeError("No plain SSH shell" if plain else "No tmux attach")
    env=dict(os.environ,SIMCTL_CHILD_MOTH_LOCAL_PIN=pin,SIMCTL_CHILD_MOTH_LOCAL_USER=user,
             SIMCTL_CHILD_MOTH_LOCAL_PORT=port,SIMCTL_CHILD_MOTH_TEST_ID=token,
             SIMCTL_CHILD_MOTH_TEST_CLASSIC="1",SIMCTL_CHILD_MOTH_TEST_TMUX="auto")
    env.pop("SIMCTL_CHILD_MOTH_TEST_VAULT",None)
    if vault:env["SIMCTL_CHILD_MOTH_TEST_VAULT"]=vault
    if plain:env.pop("SIMCTL_CHILD_MOTH_TEST_TMUX")
    sim("launch","--terminate-running-process",device,bundle,*sys.argv[sys.argv.index("--args")+1:] if "--args" in sys.argv else [],env=env)
    conn=accept()
    original=pane(1)
    def round_trip(iteration):
        position=positions[iteration]
        (root / ("request-" + str(iteration))).touch()
        for _ in range(120):
            if (root / ("reply-" + str(iteration))).exists():
                return
            time.sleep(.1)
        raise RuntimeError(f"Terminal did not report cursor position {position}")
    if plain:
        round_trip(0)
        if vault:
            assert not temp.exists(), "Fixture input file was retained"
            print(f"{vault} login and initial command verified",flush=True)
        rows,columns=map(int,(root/"startup-grid").read_text().split())
        corner=(root/"corner").read_text()
        assert corner==f"\033[{rows};{columns}", f"PTY started at {columns}×{rows}, visible corner {corner!r}"
        print(f"Initial PTY matches visible grid {columns}×{rows}",flush=True)
    print("Plain SSH ready" if plain else "First tmux connection ready",flush=True)
    for cycle in range(1,cycles+1):
        sim("launch",device,"com.apple.Preferences")
        time.sleep(background)
        replies.clear()
        sim("launch",device,bundle)
        time.sleep(11)
        replies.set()
        time.sleep(2)
        assert not select.select([sock],[],[],1)[0], "Unexpected second login"
        assert pane(1)==original
        if plain:
            round_trip(cycle)
            assert pane(1)==original
        print(f"Cycle {cycle}/{cycles}: same connection after {background}s background and delayed replies",flush=True)
    sim("launch",device,"com.apple.Preferences")
    time.sleep(2)
    conn.shutdown(socket.SHUT_RDWR)
    time.sleep(3)
    sim("launch",device,bundle)
    if plain:
        assert not select.select([sock],[],[],4)[0], "Unexpected replacement SSH connection"
        assert (root/"attach").read_text().strip()==str(original)
        print("Plain SSH did not relaunch the shell on transport loss",flush=True)
        sys.exit()
    reconnected=accept()
    assert pane(2)==original
    print("Automatic reconnect resumed same tmux pane",flush=True)
    saved=json.loads(archive.read_bytes())["records"][0]
    record=saved["destination"]
    name=saved["remoteSession"]
    assert re.fullmatch("moth-[a-f0-9-]{36}",name)
    assert (root/"attach").read_text().splitlines()==["new "+name,"attach "+name]
    assert record["port"]==port
    assert not ({"password","key","initialCommand","passphrase"} & set(record))
    if "--flapping" in sys.argv:
        # A short-lived successful attachment must not reset the retry count.
        for count in (3,4):
            reconnected.shutdown(socket.SHUT_RDWR)
            reconnected=accept()
            assert pane(count)==original
        reconnected.shutdown(socket.SHUT_RDWR)
        assert not select.select([sock],[],[],6)[0], "Automatic retry budget exceeded"
        assert (root/"attach").read_text().splitlines()==["new "+name]+["attach "+name]*3
        print("Repeated interruptions stopped after three automatic attachments",flush=True)
    elif "--missing" in sys.argv:
        sim("launch",device,"com.apple.Preferences")
        time.sleep(2)
        reconnected.shutdown(socket.SHUT_RDWR)
        sp.run(tmux+["kill-session","-t","="+name],check=True)
        time.sleep(2)
        sim("launch",device,bundle)
        accept()
        for _ in range(100):
            if len((root/"attach").read_text().splitlines())>=3:break
            time.sleep(.1)
        time.sleep(2)
        assert (root/"attach").read_text().splitlines()==["new "+name,"attach "+name,"attach "+name]
        assert not archive.exists()
        assert not select.select([sock],[],[],2)[0]
        print("Missing session did not create a replacement",flush=True)
    else:
        sim("terminate",device,bundle)
        sim("launch",device,bundle)
        print("Relaunched with protected connection metadata",flush=True)
