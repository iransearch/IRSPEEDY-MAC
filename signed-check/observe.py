"""Report only state changes, never addresses, command lines or customer data."""
import os, re, time, subprocess, plistlib
from pathlib import Path
import socket
from concurrent.futures import ThreadPoolExecutor
root = Path(os.environ["CHECK_ROOT"])
journal = Path.home()/"Library/Application Support/IRSPEEDY/proxy-lease.plist"
def run(*args, deadline=3):
    try:
        proc = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              text=True, timeout=deadline, check=False)
        return proc.stdout.strip() if proc.returncode == 0 else ''
    except Exception:
        return ''
def active():
    try:
        return (root/'mode').read_text().strip()
    except OSError:
        return ''
def interfaces():
    return {nm for _,nm in socket.if_nameindex() if nm.startswith('utun')}
def proxies():
    data = run('/usr/sbin/scutil','--proxy')
    return dict(re.findall(r'^\s*([A-Za-z0-9]+) : (\S+)\s*$',data,re.M))
def effective():
    try:
        port = plistlib.loads(journal.read_bytes())['port']
        p=proxies()
        if 1024 <= port <= 65535 and all(p.get(k+'Enable')=='1' and p.get(k+'Proxy')=='127.0.0.1' and p.get(k+'Port')==str(port) for k in ('HTTP','HTTPS','SOCKS')):
            return port
    except Exception: pass
    return None
def report(mode, name):
    print(mode, round(time.monotonic()-start,1), name, flush=True)
def verify(mode, port):
    cmd=['/usr/bin/curl','-q','-sf','--connect-timeout','4','--max-time','8','-o','/dev/null','-w','%{http_code}']
    if port:
        cmd+=['--proxy','http://127.0.0.1:'+str(port),'--noproxy','']
    else:
        cmd+=['--noproxy','*','-4']
    result = run(*cmd,'https://www.gstatic.com/generate_204', deadline=10)
    if active()==mode:
        report(mode, 'live-http-204' if result=='204' else 'http-check-inconclusive')
        if result=='204' and (port is None or port==effective()):
            (root/(mode+'.http')).touch()
start = time.monotonic()
original=interfaces()
prior=proxies()
original_lease=journal.exists()
if original_lease or any(prior.get(k+'Enable')=='1' for k in ['HTTP','HTTPS','SOCKS','ProxyAutoConfig','ProxyAutoDiscovery']):
    raise SystemExit('Existing proxy detected')
(root/'ready').touch()
states={}
done=set()
pool=ThreadPoolExecutor(1)
while time.monotonic()-start < 510 and not (root/'finished').exists():
    mode=active()
    if mode not in ('tunnel','proxy','login'):
        time.sleep(.2)
        continue
    procs={Path(s.strip()).name for s in run('/bin/ps','-axo','comm=').splitlines() if s.strip()}
    changes={
        'engine': 'ThroneCore' in procs,
        'proxy-helper':'ProxyLease' in procs,
        'security-agent': bool(procs.intersection({'SecurityAgent','SecurityAgentAgent','authorizationhost','CoreAuthUI','LocalAuthenticationRemoteService'})),
        'settings':'System Settings' in procs,
        'tunnel-service': 'com.irspeedy.client.mac.tunnel' in procs,
        'lease-journal': journal.exists(),
        'new-tunnel':bool(interfaces()-original)}
    port=effective()
    changes['effective-proxy']=port is not None
    if mode=='tunnel':
        changes['service-recorded']=run('/usr/bin/defaults','read','com.irspeedy.client.mac','irspeedyServiceProtocol')=='3'
        changes['daemon-loaded']=bool(run('/bin/launchctl','print','system/com.irspeedy.client.mac.tunnel'))
    for k,v in changes.items():
        if states.get((mode,k),False)!=v:
            report(mode,k+('-observed' if v else '-ended'))
            if v: (root/(mode+"."+k)).touch()
            states[mode,k]=v
    if mode!='login' and mode not in done and (root/(mode+'.ui')).exists():
        is_up = bool(port and changes['proxy-helper']) if mode=='proxy' else changes['new-tunnel'] and changes['daemon-loaded']
        if is_up and changes['engine']:
            done.add(mode)
            (root/(mode+'.network')).touch()
            pool.submit(verify,mode,port)
    time.sleep(.25)
pool.shutdown()
for _ in range(50):
    if not journal.exists() and not interfaces()-original and all(proxies().get(k)==prior.get(k) for k in ('HTTPEnable','HTTPSEnable','SOCKSEnable')):
        print("Network restored",flush=True)
        (root/'restored').touch()
        break
    time.sleep(.25)
else: print("Network restoration unverified",flush=True)
