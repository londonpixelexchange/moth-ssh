"""Simulator transport checks with temporary keys and loopback-only servers."""
from pathlib import Path
import threading
import select
import contextlib, os, pwd, shutil, socket, subprocess as sp, sys, tempfile, time, shlex
if os.getuid()==0: raise SystemExit("Use an unprivileged account")
device,probe,etdir=sys.argv[1:4]
user=pwd.getpwuid(os.getuid()).pw_name
def listen():
    sock=socket.socket()
    sock.bind(("127.0.0.1",0))
    sock.listen()
    sock.settimeout(15)
    return sock

def run(mode):
    with contextlib.ExitStack() as stack:
        root=Path(stack.enter_context(tempfile.TemporaryDirectory()))
        short=Path(stack.enter_context(tempfile.TemporaryDirectory(dir="/tmp")))
        sock=stack.enter_context(listen())
        port=str(sock.getsockname()[1])
        def spawn(args,**kwargs):
            p=sp.Popen(args,cwd=root,**kwargs)
            def stop():
                if p.poll() is None:p.terminate()
                try:p.wait(timeout=4)
                except sp.TimeoutExpired:p.kill();p.wait()
            stack.callback(stop)
            return p
        for kind in ("host","user"):
            sp.run(["ssh-keygen","-q","-t","ed25519","-N","","-C","","-f",root/kind],check=True)
        pin=sp.check_output(["ssh-keygen","-lf",root/"host.pub"],text=True).split()[1]
        env=dict(os.environ,SIMCTL_CHILD_MODE=mode)
        shell=root/"fixture"
        shell.write_text('#!/bin/bash\nprintf "ready\\r\\n"\nread -t 20 line && test "$line" = route-input && printf "route-output\\r\\n"\nsleep 1\n')
        shell.chmod(0o700)
        if mode=="Eternal Terminal":
            with listen() as spare:etport=str(spare.getsockname()[1])
            relay=stack.enter_context(listen())
            env["SIMCTL_CHILD_ETPORT"]=str(relay.getsockname()[1])
            # Interrupt the first stream after a completed command. Its result
            # must arrive over ET recovery without a second SSH bootstrap.
            shell.write_text(shell.read_text().replace('printf "route-output',f'touch {root}/executed && sleep 2 && printf "route-output'))
            fifo=short/"fifo"
            server=spawn([etdir+"/etserver","--port",etport,"--bindip","127.0.0.1","--serverfifo",str(fifo),"--logdir",str(root)],env=dict(os.environ,HOME=str(root)))
            for _ in range(80):
                if fifo.exists() or server.poll()!=None: break
                time.sleep(.05)
            command=f"env HOME={root} SHELL={shell} {shlex.quote(etdir)}/etterminal --serverfifo={fifo} --logdir={root}"
        elif mode=="Mosh":
            def udp():
                udp_socket=stack.enter_context(socket.socket(socket.AF_INET,socket.SOCK_DGRAM))
                udp_socket.bind(("127.0.0.1",0))
                return udp_socket
            relay=udp()
            upstream=udp()
            spare=udp()
            remote=spare.getsockname()
            spare.close()
            # Route the disposable server through a local network change.
            command=(f"env HOME={root} LANG=en_US.UTF-8 MOSH_SERVER_NETWORK_TMOUT=20 "
                     f"{shutil.which('mosh-server')} new -i 127.0.0.1 -p {remote[1]} -c 256 -- {shell} "
                     f"| /usr/bin/sed 's/MOSH CONNECT {remote[1]} /MOSH CONNECT {relay.getsockname()[1]} /'")
        elif mode=="SSH":
            command=f"env HOME={root} {shutil.which('tmux')} -S {short}/mux -f /dev/null new-session -A -s moth {shell}"
        else:command=""
        config=root/"config"
        config.write_text(f"""HostKey {root}/host
AuthorizedKeysFile {root}/user.pub
AllowUsers {user}
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
PermitUserRC no
ForceCommand cd {root} && exec {command}
""")
        client=spawn(["xcrun","simctl","spawn",device,probe,user,port,pin,root/"user"],env=env,stdout=sp.PIPE,text=True)
        conn=stack.enter_context(sock.accept()[0])
        sock.close()
        if mode=="Telnet":
            conn.settimeout(5)
            for data in [b'\xff',b'\xfd\x1f\xff\xfd\x18',b'\xff\xfa\x18\x01\xff\xf0\xff\xfb\x01']:
                conn.sendall(data)
            received=b''
            while b"route-input\r\n" not in received or b"xterm-256color" not in received:
                data=conn.recv(4096)
                if not data:raise RuntimeError("Telnet ended")
                received+=data
            assert b"\xff\xfa\x1f\x00P\x00\x18\xff\xf0" in received
            conn.sendall(b"route-output")
        else:
            spawn([shutil.which("sshd"),"-i","-e","-f",config],stdin=conn,stdout=conn,stderr=sp.DEVNULL)
            conn.close()
        if mode=="Mosh":
            # Once the server's first frame reaches the client, drop traffic
            # for two seconds and resume from a different UDP source port.
            deadline=time.monotonic()+17
            offline_until=0
            client_address=None
            rotated=False
            while time.monotonic()<deadline and client.poll() is None:
                readable,_,_=select.select([relay,upstream],[],[],.1)
                for source in readable:
                    packet,address=source.recvfrom(65535)
                    if time.monotonic()<offline_until:continue
                    if source is relay:
                        client_address=address
                        if offline_until and not rotated:
                            previous=upstream
                            upstream=udp()
                            assert previous.getsockname()!=upstream.getsockname()
                            rotated=True
                        upstream.sendto(packet,remote)
                    elif source is upstream and address==remote and client_address:
                        relay.sendto(packet,client_address)
                        if not offline_until:offline_until=time.monotonic()+2
            assert rotated
        if mode=="Eternal Terminal":
            def pipe(a,b):
                try:
                    while data:=a.recv(65536):b.sendall(data)
                except OSError:pass
                try:b.shutdown(socket.SHUT_WR)
                except OSError:pass
            def connect():
                left=stack.enter_context(relay.accept()[0])
                right=stack.enter_context(socket.create_connection(("127.0.0.1",int(etport))))
                for args in [(left,right),(right,left)]:
                    threading.Thread(target=pipe,args=args,daemon=True).start()
                return left,right
            first=connect()
            for _ in range(100):
                if (root/"executed").exists():break
                time.sleep(.05)
            assert (root/"executed").exists()
            for s in first:s.shutdown(socket.SHUT_RDWR)
            connect()
        result=client.communicate(timeout=25)[0].strip()
        print(mode,result,flush=True)
        if result!="0 shell":raise RuntimeError(mode+" failed")
        if mode!="Telnet":time.sleep(1.5)

for mode in sys.argv[4:] or ["Telnet","SSH","Mosh","Eternal Terminal"]:run(mode)
