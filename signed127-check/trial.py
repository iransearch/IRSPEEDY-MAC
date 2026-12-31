"""Owner-only, disposable signed-core diagnostic. No production accounts."""
import ipaddress, json, os, re, select, socket, subprocess as sp, threading, time, uuid
from pathlib import Path
from contextlib import ExitStack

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
def health(listener,token,index,sockets,events,stop,nonce,lock):
    # Only the two fixed HTTPS health hosts. Separate preconnected TLS sockets
    # keep the selector's parallel probes independent. Never log any payload.
    def verify(s,addr):
        try:
            with s:
                if addr[0]!=ipv4: return
                s.settimeout(1.5)
                header=recv(s,17)
                if header!=b'\x00'+token.bytes: return
                events.add(index)
                recv(s,recv(s,1)[0])
                destination=recv(s,4)
                # Terminate an exact TEST-NET flow locally. No forwarding.
                if destination==b'\x01\xb2\x6e\x01':
                    if recv(s,4)!=socket.inet_aton('198.51.100.87'): return
                    s.sendall(b'\x00\x00')
                    if recv(s,len(nonce))!=nonce: return
                    s.sendall(nonce[::-1])
                    events.add('echo')
                    return
                if destination!=b'\x01\x01\xbb\x02': return
                name=recv(s,recv(s,1)[0])
                with lock:
                    if not sockets.get(name): return
                    target=sockets[name].pop()
                with target as upstream:
                    events.add('health-host')
                    s.sendall(b'\x00\x00')
                    until=time.monotonic()+3
                    while time.monotonic()<until and not stop.is_set():
                        ready,_,_=select.select([upstream,s],[],[],0.1)
                        for src in ready:
                            chunk=src.recv(16384)
                            if not chunk: return
                            if src is upstream: events.add('response')
                            (upstream if src is s else s).sendall(chunk)
        except (OSError, EOFError): pass
    workers=[]
    while not stop.is_set() and len(workers)<24:
        try:
            s,addr=listener.accept()
            t=threading.Thread(target=verify,args=(s,addr),daemon=True)
            workers.append(t); t.start()
        except OSError: pass
    for t in workers: t.join(.25)
def trial(mode,count):
    assert snapshots()==base
    before=devices()
    fixed={}
    for name in (b'www.gstatic.com',b'cp.cloudflare.com')*(count+1):
        try:
            upstream=socket.socket()
            upstream.settimeout(2)
            upstream.connect((name.decode(),443))
            fixed.setdefault(name,[]).append(upstream)
        except OSError:
            upstream.close()
    assert fixed
    tokens=[uuid.uuid4() for _ in range(count)]
    with ExitStack() as stack:
        # Distinct credentials and listening ports, restricted to this machine.
        listeners=[]
        links=[]
        for token in tokens:
            listener=stack.enter_context(socket.socket())
            listener.settimeout(.2)
            listener.bind((ipv4,0)); listener.listen(3)
            listeners.append(listener)
            port=listener.getsockname()[1]
            links.append(f"vless://{token}@{ipv4}:{port}?security=none&type=tcp&encryption=none")
        body=json.dumps(dict(links=links,policy=dict(apps=[],direct=[],vpn=[],shield=[],smart=False,gaming=False)))
        events=set()
        nonce=os.urandom(32)
        stop=threading.Event()
        lock=threading.Lock()
        threads=[threading.Thread(target=health,args=(listener,tokens[k],k,fixed,events,stop,nonce,lock),daemon=True)
                 for k,listener in enumerate(listeners)]
        for th in threads: th.start()
        p=sp.Popen(['/usr/bin/sudo','-n','/usr/bin/env','-i','PATH=/usr/bin:/bin:/usr/sbin:/sbin','HOME=/var/empty','IRSPEEDY_PROBE=hosted-intel',str(driver),mode],
                   cwd='/',stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.DEVNULL,text=True)
        full=False; tunnel=False; echoed=False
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
                if full and not echoed and 'response' in events:
                    try:
                        with socket.create_connection(('198.51.100.87',45678),timeout=.65) as tx:
                            tx.sendall(nonce)
                            echoed=recv(tx,len(nonce))==nonce[::-1]
                    except (OSError, EOFError): pass
                time.sleep(.025)
            p.wait(timeout=3)
            result=p.stdout.read().strip()
        finally:
            stop.set()
            for th in threads: th.join(2)
            for group in fixed.values():
                for s in group: s.close()
        if not re.fullmatch(r'ready_ms=[0-9]+ retained=\w+ stats=\w+ payload=\w+ stopped=\w+ cleaned=\w+|failure=[a-zA-Z]+|driver precondition failed',result):
            result='no driver status'
        members=sum(i in events for i in range(count))
        print(f'{mode}: {result} utun={tunnel} dual_routes={full} peer_auth={members}/{count} tls_target={"health-host" in events} response={"response" in events} echo={echoed}',flush=True)
        for _ in range(60):
            if snapshots()==base and not devices()-before: break
            time.sleep(.1)
        else: raise SystemExit('network restoration not confirmed')
        print('Baseline routes, tunnel interfaces and system proxy restored',flush=True)
        return (p.returncode==0 and full and members==count and echoed and 'echo' in events and
                'response' in events and 'health-host' in events and result.startswith('ready_ms=') and 'false' not in result)
checks=[trial('single' if n==1 else 'pool',n) for n in (1,2)]
if not all(checks): raise SystemExit('service regression did not pass')
print('Single and Pool VPN service tests passed')
