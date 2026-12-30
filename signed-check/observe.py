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
        p=proxies()
        port = int(p.get('HTTPPort','0'))
        if 1024 <= port <= 65535 and all(p.get(k+'Enable')=='1' and p.get(k+'Proxy')=='127.0.0.1' and p.get(k+'Port')==str(port) for k in ('HTTP','HTTPS','SOCKS')):
            return port
    except Exception: pass
    return None
def report(mode, name):
    print(mode, round(time.monotonic()-start,1), name, flush=True)
def route_valid(mode,port,host):
    if active()!=mode or not host:
        return False
    if mode!='tunnel':
        return port is not None and port==effective() and host=="127.0.0.1"
    if not re.fullmatch(r"[0-9.]+",host):
        return False
    table=run('/sbin/route','-n','get',host)
    iface=re.search(r"^\s*interface:\s*(utun[0-9]+)\s*$",table,re.M)
    return bool(iface and iface[1] in (interfaces()-original))

def verify(mode, port):
    cmd=['/usr/bin/curl','-q','-sf','--proto','=https','--connect-timeout','4','-o','/dev/null','-4']
    if port:
        cmd+=['--proxy','http://127.0.0.1:'+str(port),'--noproxy','']
    else:
        cmd+=['--noproxy','*']
    try:
        for host in ['www.gstatic.com','cp.cloudflare.com']:
            result=run(*cmd,'--max-time','5','-w','%{http_code} %{remote_ip} %{time_total}',
                       'https://'+host+'/generate_204',deadline=6).split()
            if len(result)==3 and result[0]=='204' and route_valid(mode,port,result[1]):
                report(mode,'live-http-204')
                (root/(mode+'.http')).touch()
                break
        else:
            report(mode,'http-check-inconclusive')
            return
        if mode=='repeat':
            return
        size=2097152
        sample=run(*cmd,'--max-time','9','--max-filesize',str(size),'-L','--range','0-'+str(size-1),
                   '-w','%{http_code} %{remote_ip} %{size_download} %{time_total}',
                   'https://github.com/iransearch/IRSPEEDY-MAC/releases/download/v1.2.6/IRSPEEDY-1.2.6-universal.dmg',deadline=10).split()
        if (len(sample)==4 and sample[0]=='206' and sample[2]==str(size)
            and route_valid(mode,port,sample[1]) and float(sample[3])>0):
            report(mode,'sample-kbps-'+str(round(size*8/float(sample[3])/1000)))
        else:
            report(mode,'sample-unavailable')
    except Exception:
        report(mode,'inconclusive')
    finally:
        (root/(mode+'.measured')).touch()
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
    if mode not in ('tunnel','proxy','repeat','login'):
        time.sleep(.2)
        continue
    procs={Path(s.strip()).name for s in run('/bin/ps','-axo','comm=').splitlines() if s.strip()}
    changes={
        'engine': 'ThroneCore' in procs,
        'proxy-helper':'ProxyLease' in procs,
        'security-agent': 'SecurityAgent' in procs,
        'auth-ui':bool(procs.intersection({'CoreAuthUI','LocalAuthenticationRemoteService'})),
        'settings':'System Settings' in procs,
        'tunnel-service': 'com.irspeedy.client.mac.tunnel' in procs,
        'lease-journal': journal.exists(),
        'new-tunnel':bool(interfaces()-original)}
    port=effective()
    changes['effective-proxy']=port is not None
    if mode in ('proxy','repeat','tunnel'):
        changes['service-recorded']=run('/usr/bin/defaults','read','com.irspeedy.client.mac','irspeedyServiceProtocol')=='4'
        changes['daemon-loaded']=bool(run('/bin/launchctl','print','system/com.irspeedy.client.mac.tunnel'))
    for k,v in changes.items():
        if states.get((mode,k),False)!=v:
            report(mode,k+('-observed' if v else '-ended'))
            if v: (root/(mode+"."+k)).touch()
            states[mode,k]=v
    if mode!='login' and mode not in done and (root/(mode+'.ui')).exists():
        is_up = bool(port and changes['tunnel-service'] and changes['daemon-loaded'] and not changes['proxy-helper']) if mode!='tunnel' else changes['new-tunnel'] and changes['daemon-loaded']
        if is_up and changes['engine']:
            done.add(mode)
            (root/(mode+'.network')).touch()
            pool.submit(verify,mode,None if mode=='tunnel' else port)
    time.sleep(.25)
pool.shutdown()
for _ in range(50):
    if not journal.exists() and not interfaces()-original and all(proxies().get(k)==prior.get(k) for k in ('HTTPEnable','HTTPSEnable','SOCKSEnable')):
        print("Network restored",flush=True)
        (root/'restored').touch()
        break
    time.sleep(.25)
else: print("Network restoration unverified",flush=True)
