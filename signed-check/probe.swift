import AppKit
import ApplicationServices
import SystemConfiguration

func info(_ text: String) { print(text); fflush(stdout) }
let bid = "com.irspeedy.client.mac"
let path = ProcessInfo.processInfo.environment["APP_PATH"]!
let app = NSRunningApplication.runningApplications(withBundleIdentifier:bid).first { $0.bundleURL?.path == path }
guard let app = app else { info("Window probe: application not running"); exit(2) }
defer {
    if app.isActive && CGPreflightPostEventAccess() {
        for down in [true,false] {
            if let e=CGEvent(keyboardEventSource:nil,virtualKey:12,keyDown:down) {
                e.flags = .maskCommand
                e.postToPid(app.processIdentifier)
                Thread.sleep(forTimeInterval:0.1)
            }
        }
        info("Requested Command-Q")
    } else { info("Normal quit request accepted: \(app.terminate())") }
}
let ax = AXIsProcessTrusted()
info("UI preflight: AX=\(ax) event=\(CGPreflightPostEventAccess()) capture=\(CGPreflightScreenCaptureAccess())")
let initial = SCDynamicStoreCopyProxies(nil) as? [String:Any] ?? [:]
let used = ["HTTPEnable","HTTPSEnable","SOCKSEnable","ProxyAutoConfigEnable","ProxyAutoDiscoveryEnable"].contains { (initial[$0] as? NSNumber)?.boolValue == true }
info("Prior system proxy enabled: \(used)")
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
for w in list where (w["kCGWindowOwnerPID"] as? Int32)==app.processIdentifier && (w["kCGWindowLayer"] as? Int)==0 {
    guard let rect = w["kCGWindowBounds"] as? [String:Any] else {continue}
    let width = rect["Width"] as? Int ?? 0, height = rect["Height"] as? Int ?? 0
    info("Window: \(width)x\(height), front=\(app.isActive)")
}
if ax {
    let root = AXUIElementCreateApplication(app.processIdentifier)
    var count=0, fields=0, labels=0
    func walk(_ item:AXUIElement){
        if count>300 {return}
        count += 1
        var role:CFTypeRef?, children:CFTypeRef?
        AXUIElementCopyAttributeValue(item,kAXRoleAttribute as CFString,&role)
        if role as? String == "AXTextField" { fields += 1 }
        if role as? String == "AXStaticText" { labels += 1 }
        AXUIElementCopyAttributeValue(item,kAXChildrenAttribute as CFString,&children)
        for child in (children as? [AXUIElement] ?? []) {walk(child)}
    }
    walk(root)
    Thread.sleep(forTimeInterval: 1)
    count=0; fields=0; labels=0; walk(root)
    info("AX elements=\(count) fields=\(fields) labels=\(labels)")
}
