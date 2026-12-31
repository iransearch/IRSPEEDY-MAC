"""Owner-only, disposable signed-core diagnostic. No production accounts."""
import ipaddress, json, os, re, select, socket, subprocess as sp, threading, time, uuid
from pathlib import Path

assert os.uname().sysname=='Darwin' and os.uname().machine=='x86_64'
assert os.geteuid()!=0 and os.environ['RUNNER_ENVIRONMENT']=='github-hosted'
driver=Path(os.environ['RUNNER_TEMP'],'signed-127','check').resolve(strict=True)
def route(*target):
    reply=sp.run(['/sbin/route','-n','get',*target],timeout=2,capture_output=True,text=True)
    if reply.returncode!=0: return ('','')
    parts=dict(line.strip().split(': ',1) for line in reply.stdout.splitlines() if ': ' in line)
    return parts.get('interface',''),parts.get('gateway','')
def snapshots():
    return (route('default'),route('198.51.100.87'),route('-inet6','2001:db8::87'),
            sp.check_output(['/usr/sbin/scutil','--proxy'],timeout=3))
base=snapshots()
nic=base[0][0]
assert re.fullmatch('en[0-9]+',nic) and base[1]==base[0] and not base[2][0].startswith('utun')
ipv4=sp.check_output(['/usr/sbin/ipconfig','getifaddr',nic],text=True).strip()
assert ipaddress.ip_address(ipv4).is_private
def devices():
    return {i[1] for i in socket.if_nameindex() if i[1].startswith('utun')}
def recv(s,n):
    b=b''
    while len(b)<n:
        read=s.recv(n-len(b))
        if not read: raise EOFError
        b+=read
    return b
def health(listener,token,sockets,events,stop):
    # Only the two fixed HTTPS health hosts. No DNS, arbitrary destinations,
    # incoming remote clients, content logging or credentials are allowed.
    while not stop.is_set():
        try:
            s,addr=listener.accept()
            with s:
                if addr[0]!=ipv4: continue
                s.settimeout(1.5)
                if recv(s,17)!=b'\x00'+token.bytes: continue
                events.add('authenticated')
                recv(s,recv(s,1)[0])
                if recv(s,4)!=b'\x01\x01\xbb\x02': continue
                name=recv(s,recv(s,1)[0])
                if name not in sockets: continue
                with sockets.pop(name) as upstream:
                    events.add('health-host')
                    s.sendall(b'\x00\x00')
                    until=time.monotonic()+3
                    while time.monotonic()<until and not stop.is_set():
                        ready,_,_=select.select([upstream,s],[],[],0.1)
                        for src in ready:
                            chunk=src.recv(16384)
                            if not chunk: raise EOFError
                            (upstream if src is s else s).sendall(chunk)
        except (OSError, EOFError): pass
def trial(mode):
    # Connect these fixed TLS destinations before the routing experiment.
    assert snapshots()==base
    before=devices()
    fixed={}
    for name in (b'www.gstatic.com',b'cp.cloudflare.com'):
        try:
            upstream=socket.socket()
            upstream.settimeout(2)
            upstream.connect((name.decode(),443))
            fixed[name]=upstream
        except OSError:
            upstream.close()
    assert fixed
    token=uuid.uuid4()
    with socket.socket() as listener:
        listener.settimeout(.2)
        listener.bind((ipv4,0)); listener.listen(3)
        port=listener.getsockname()[1]
        link=f"vless://{token}@{ipv4}:{port}?security=none&type=tcp&encryption=none"
        body=json.dumps(dict(links=[link],policy=dict(apps=[],direct=[],vpn=[],shield=[],smart=False,gaming=False)))
        events=set()
        stop=threading.Event()
        th=threading.Thread(target=health,args=(listener,token,fixed,events,stop),daemon=True)
        th.start()
        p=sp.Popen(['/usr/bin/sudo','-n','/usr/bin/env','-i','PATH=/usr/bin:/bin:/usr/sbin:/sbin','HOME=/var/empty','IRSPEEDY_PROBE=hosted-intel',str(driver),mode],
                   cwd='/',stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.DEVNULL,text=True)
        full=False; tunnel=False
        try:
            p.stdin.write(body+'\n'); p.stdin.close()
            until=time.monotonic()+14
            while p.poll() is None and time.monotonic()<until:
                new=devices()-before
                if new:
                    tunnel=True
                    if not full:
                        v4=route('198.51.100.87')[0]
                        v6=route('-inet6','2001:db8::87')[0]
                        full=v4 in new and v4==v6
                time.sleep(.025)
            p.wait(timeout=3)
            result=p.stdout.read().strip()
        finally:
            stop.set()
            th.join(2)
            for s in fixed.values(): s.close()
        if not re.fullmatch(r'signed child write=(?:true|false) ready=(?:true|false) unexpected=(?:true|false) (?:exit|signal)=[0-9]+ ms=[0-9]+|staging=[a-zA-Z]+|trial failed during file or process operation',result):
            result='no driver status'
        print(f'{mode}: {result} utun={tunnel} dual_routes={full} peer_auth={"authenticated" in events} tls_target={"health-host" in events}',flush=True)
        for _ in range(60):
            if snapshots()==base and not devices()-before: break
            time.sleep(.1)
        else: raise SystemExit('network restoration not confirmed')
        print('Baseline routes, tunnel interfaces and system proxy restored',flush=True)
        assert p.returncode==0
        return full and 'ready=true' in result and 'exit=0' in result and 'health-host' in events
first=trial('unlink')
second=trial('keep')
if not first or not second: raise SystemExit('signed production startup did not pass both lifetime variants')
