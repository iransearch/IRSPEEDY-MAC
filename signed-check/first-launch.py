"""Report only state of this test's signed app before entering the test account."""
import os,pathlib,subprocess,re
def get(*args):
    try:
        return subprocess.check_output(args,timeout=8,stderr=subprocess.DEVNULL,text=True).strip()
    except Exception:
        return ''
pid=get('/usr/bin/pgrep','-x','IRSPEEDY')
if not pid.isnumeric():
    print('First launch no single process')
    raise SystemExit(1)
print('First launch process state',get('/bin/ps','-p',pid,'-o','state='))
tmp=pathlib.Path(os.environ['RUNNER_TEMP'])/'launch-sample.txt'
try:
    get('/usr/bin/sample',pid,'1','5','-file',str(tmp))
    if tmp.is_file():
        before=tmp.read_text(errors='replace').partition('Call graph:')[2].split('Thread_')
        main=before[1][:7500] if len(before)>1 else ''
        for sym in ['iconservices','IconServices','LSApplication','NSStatusItem','CFRunLoopRun','mach_msg','NSEvent','NSApplication','_dispatch_sync','dispatch_semaphore_wait','__psynch_mutexwait','WaitUntil','FlutterEngine','FlutterView','-[NSWindow','NSAlert','AuthorizationCopyRights','SecItem','SwiftUI','NSOpenPanel','AppKit','std::__1::condition_variable','NSStatusBar','NSMenu','NSXPCConnection','_xpc_connection','objc_sync_enter','pthread_cond_wait','__ulock_wait','Keychain','_os_unfair_lock']:
            if sym in main: print('First launch main thread',sym)
    else:
        print('First launch sample not available')
finally:
    tmp.unlink(missing_ok=True)
