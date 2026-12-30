import AppKit
import ApplicationServices

private let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CHECK_ROOT"]!, isDirectory: true)
private let product = ProcessInfo.processInfo.environment["APP_PATH"]!
private let identifier = "com.irspeedy.client.mac"
private func file(_ item: String) -> URL { root.appendingPathComponent(item) }
private func exists(_ item: String) -> Bool { FileManager.default.fileExists(atPath:file(item).path) }
private func mark(_ item: String, _ value: String = "") throws {
    try Data(value.utf8).write(to:file(item), options:.atomic)
}
private func delay(_ count:Double) { let until = Date().addingTimeInterval(count)
    RunLoop.current.run(until: until)
    if until.timeIntervalSinceNow > 0 { Thread.sleep(until:until) } }
private func traceUI(_ text:String) {
    print("SignedCheckpoint "+text)
    guard let h = try? FileHandle(forWritingTo:file("result")) else { return }
    defer { try? h.close() }
    h.seekToEndOfFile()
    h.write(Data(("UI "+text+"\n").utf8))
}
private enum Problem:Error { case stopped }
private func require(_ value:Bool,_ why:String) throws {
    if !value { traceUI(why); throw Problem.stopped }
}
private struct Frame {
    let image:NSBitmapImageRep
    let png:Data
    let height:Double
    var reversed=false
    init(_ data:Data, height:Double, reversed:Bool=false) throws {
        guard let bitmap = NSBitmapImageRep(data:data), bitmap.pixelsWide >= 400, bitmap.pixelsHigh>=595,
              abs(Double(bitmap.pixelsHigh)/Double(bitmap.pixelsWide)*420-height)<5 else {
            traceUI("window-size-unexpected"); throw Problem.stopped
        }
        self.image=bitmap
        self.height=height
        self.png=data
        self.reversed=reversed
    }
    func rgb(_ x:Double,_ y:Double)->(Double,Double,Double) {
        let ix=Int(x*Double(image.pixelsWide)/420)
        let iy=Int((reversed ? height-y:y)*Double(image.pixelsHigh)/height)
        guard let color=image.colorAt(x:ix,y:iy)?.usingColorSpace(.sRGB) else {return (0,0,0)}
        return (Double(color.redComponent),Double(color.greenComponent),Double(color.blueComponent))
    }
    func isBlue(_ x:Double,_ y:Double)->Bool {
        let (r,g,b)=rgb(x,y);return b>0.42 && b-r>0.22 && b-g>0.13
    }
    func isRed(_ x:Double,_ y:Double)->Bool {
        let (r,g,b)=rgb(x,y);return r>0.60 && r-g>0.4 && r-b>0.4
    }
    func isGreen(_ x:Double,_ y:Double)->Bool {
        let (r,g,b)=rgb(x,y);return g>0.43 && g-r>0.25 && g-b>0.08
    }
    func textBorderChanged(from other:Frame,center:Double)->Bool {
        var count=0
        for x in 31...36 {
            for y in -9...9 {
                let (r,_,b)=rgb(Double(x),center+Double(y))
                let (a,_,c)=other.rgb(Double(x),center+Double(y))
                if abs(a-r)>0.25 || abs(c-b)>0.27 {count += 1}
            }
        }
        return count>=12
    }
    func fieldChanged(from old:Frame,center:Double)->Bool {
        var changed=0
        for x in stride(from:88, through:345, by:2) {
            for y in stride(from:-10,through:10,by:2) {
                if abs(rgb(Double(x),center+Double(y)).0-old.rgb(Double(x),center+Double(y)).0)>0.15 {changed+=1}
            }
        }
        return changed>10
    }
    var login:Bool {
        let y=min(height,679)-85
        return isBlue(79,y) && isBlue(340,y) && !isBlue(55,135) && !isBlue(80,height-42)
    }
    var dashboard:Bool { isBlue(48,133) && isBlue(171,133) && isBlue(65,height-45) && isBlue(345,height-45) }
    var settings:Bool { isRed(25,27) && isBlue(75,height-43) }
    var connected:Bool { isRed(66,height-41) && isRed(338,height-41) && isRed(145,height-38) && !isBlue(48,133) }
}
final class DesktopSession {
    private var mouseMode=0
    private var reversed=false
    private var height=0.0
    private var windowID: Int = 0
    private var left=0.0,top=0.0
    private let proc:NSRunningApplication
    init(_ app:NSRunningApplication) { proc=app }
    private func own() -> Bool {
        guard let a=NSWorkspace.shared.frontmostApplication else { return false }
        return !proc.isTerminated && a.processIdentifier == proc.processIdentifier && a.bundleIdentifier == identifier && a.bundleURL?.path == product
    }
    private func target() throws {
        try require(own(),"application-not-frontmost")
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
        for obj in list where (obj["kCGWindowOwnerPID"] as? Int32)==proc.processIdentifier && (obj["kCGWindowLayer"] as? Int)==0 {
            guard let bounds = obj["kCGWindowBounds"] as? [String:Any],
                  let id = obj["kCGWindowNumber"] as? Int,
                  let w=bounds["Width"] as? NSNumber, let h=bounds["Height"] as? NSNumber,
                  let x=bounds["X"] as? NSNumber, let y=bounds["Y"] as? NSNumber,
                  w.intValue == 420 && (600...705).contains(h.intValue) else { continue }
            if windowID != 0 && windowID != id {throw Problem.stopped}
            left=x.doubleValue;top=y.doubleValue;height=h.doubleValue;windowID=id
            return
        }
        try require(false,"window-unavailable")
    }
    private func click(_ x:Double,_ y:Double,_ settle:Double=0.85) throws {
        try target()
        let spot=CGPoint(x:left+x,y:top+y)
        for type in [CGEventType.mouseMoved,.leftMouseDown,.leftMouseUp] {
            guard let event = CGEvent(mouseEventSource:nil, mouseType:type, mouseCursorPosition:spot,mouseButton:.left) else { throw Problem.stopped }
            if type != .mouseMoved {event.setIntegerValueField(.mouseEventClickState,value:1)}
            if type != .leftMouseUp { try require(own(),"focus-lost") }
            switch mouseMode {
                case 0: event.post(tap:.cgSessionEventTap)
                case 1: event.post(tap:.cghidEventTap)
                default: event.postToPid(proc.processIdentifier)
            }
            delay(type == .mouseMoved ? 0.18:0.09)
        }
        delay(settle)
    }
    // Use real US key positions with the event text set for other layouts.
    private func typeInApp(_ text:String) throws {
        try target()
        let normal=Array("asdfhgzxcv\u{0}bqwerty123465=97-80]ou[ip\u{0}lj'k;\\,/nm.\u{0}\u{0}`")
        let upper=Array("ASDFHGZXCV\u{0}BQWERTY!@#$^%+(&_*)}OU{IP\u{0}LJ\"K:|<?NM>\u{0}\u{0}~")
        for c in text {
            try require(own(),"focus-lost")
            let chars=Array(String(c).utf16)
            let key=normal.firstIndex(of:c) ?? upper.firstIndex(of:c) ?? (c==" " ? 49:0)
            for down in [true,false] {
                guard let e=CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(key),keyDown:down) else {throw Problem.stopped}
                e.flags=upper.contains(c) ? .maskShift : []
                chars.withUnsafeBufferPointer { buf in
                    if let ptr=buf.baseAddress { e.keyboardSetUnicodeString(stringLength:buf.count,unicodeString:ptr) }
                }
                e.postToPid(proc.processIdentifier)
                delay(0.055)
            }
        }
        delay(0.4)
    }
    private func frame() throws -> Frame {
        try target()
        let dst=file("current.png")
        defer { try? FileManager.default.removeItem(at:dst) }
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
        p.arguments=["-x","-o","-l"+String(windowID),"-t","png",dst.path]
        p.standardError=FileHandle.nullDevice
        p.environment=["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        try p.run()
        p.waitUntilExit()
        try require(p.terminationStatus==0 && exists("current.png"),"capture-unavailable")
        return try Frame(Data(contentsOf:dst),height:height,reversed:reversed)
    }
    private func hint(_ text:String)->Bool {
        var seen=0
        func has(_ e:AXUIElement)->Bool {
            seen += 1
            if seen>500 {return false}
            for key in ["AXTitle","AXDescription","AXValue"] {
                var value:CFTypeRef?
                AXUIElementCopyAttributeValue(e,key as CFString,&value)
                if let t=value as? String, t.contains(text){return true}
            }
            var children:CFTypeRef?
            AXUIElementCopyAttributeValue(e,"AXChildren" as CFString,&children)
            for child in (children as? [AXUIElement] ?? []) {if has(child) {return true}}
            return false
        }
        let element=AXUIElementCreateApplication(proc.processIdentifier)
        AXUIElementSetMessagingTimeout(element,0.4)
        return has(element)
    }
    private func systemPrompts(_ mode:String) {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
        for entry in windows {
            guard let proc=entry["kCGWindowOwnerName"] as? String else {continue}
            let key: String
            if ["SecurityAgent","CoreAuthUI","LocalAuthenticationRemoteService"].contains(proc) { key = "authorization-window" }
            else if proc == "System Settings" { key = "system-settings-window" }
            else {continue}
            if !exists(mode+"."+key) {
                traceUI(mode+"-"+key)
                try? mark(mode+"."+key)
            }
        }
    }
    // One owner-authorized action, limited to a test device named exactly Mac.
    // Read only the installed client's accessible controls. No AX text is logged.
    private var confirmedRemoval = false
    private func labels() throws -> [String: [AXUIElement]] {
        try target()
        let app = AXUIElementCreateApplication(proc.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.6)
        var seen = 0
        var result: [String:[AXUIElement]] = [:]
        let allowed: Set<String> = ["برای ورود، یک دستگاه را حذف کنید","Mac","انصراف",
            "حذف دستگاه","دسترسی «Mac» از این حساب حذف شود؟","حذف"]
        func visit(_ node: AXUIElement) {
            guard seen < 650 else { return }
            seen += 1
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(node,"AXRole" as CFString,&role)
            if let s = role as? String, ["AXTextField","AXTextArea","AXSecureTextField"].contains(s) {return}
            var found = Set<String>()
            for attr in ["AXTitle","AXDescription","AXValue","AXLabel"] {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(node,attr as CFString,&value) == .success,
                      let raw = value as? String else {continue}
                let name = raw.trimmingCharacters(in:.whitespacesAndNewlines)
                if allowed.contains(name) {found.insert(name)}
            }
            if found.count == 1, let name = found.first {result[name,default:[]].append(node)}
            var children:CFTypeRef?
            AXUIElementCopyAttributeValue(node,"AXChildren" as CFString,&children)
            for child in (children as? [AXUIElement] ?? []) {visit(child)}
        }
        visit(app)
        return result
    }
    private func pressMatched(_ node: AXUIElement) throws {
        try target()
        var names: CFArray?
        if AXUIElementCopyActionNames(node, &names) == .success,
           let actions = names as? [String], actions.contains("AXPress") {
            try require(AXUIElementPerformAction(node, "AXPress" as CFString) == .success, "device-action-failed")
            delay(1.0)
            return
        }
        // Some Flutter versions expose a label inside its parent button.
        var position: CFTypeRef?, dimensions: CFTypeRef?
        var point=CGPoint.zero, size=CGSize.zero
        guard AXUIElementCopyAttributeValue(node,"AXPosition" as CFString,&position) == .success,
              AXUIElementCopyAttributeValue(node,"AXSize" as CFString,&dimensions) == .success,
              let p=position, let d=dimensions, CFGetTypeID(p)==AXValueGetTypeID(), CFGetTypeID(d)==AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue,.cgPoint,&point), AXValueGetValue(d as! AXValue,.cgSize,&size),
              size.width>0, size.width<400, size.height>5, size.height<95 else {
            traceUI("no-confirmed-device-button")
            throw Problem.stopped
        }
        let x=Double(point.x+size.width/2)-left, y=Double(point.y+size.height/2)-top
        try require(x>20 && x<400 && y>65 && y<height-20,"unsafe-device-position")
        try click(x,y,1.0)
    }
    private func deviceDialog() throws {
        try require(!confirmedRemoval,"device-limit-after-one-removal")
        delay(1.1)
        let list = try labels()
        try require(list["برای ورود، یک دستگاه را حذف کنید"] != nil, "device-list-title-not-confirmed")
        traceUI("device-limit-confirmed")
        guard let mac = list["Mac"]?.first else {
            traceUI("no-exact-device-match")
            throw Problem.stopped
        }
        traceUI("exact-test-device-matched")
        try pressMatched(mac)
        delay(0.7)
        let dialog=try labels()
        try require(dialog["حذف دستگاه"] != nil && dialog["دسترسی «Mac» از این حساب حذف شود؟"] != nil &&
                    dialog["انصراف"] != nil && dialog["برای ورود، یک دستگاه را حذف کنید"] == nil,
                    "exact-confirmation-not-found")
        guard let remove=dialog["حذف"]?.first else { traceUI("no-exact-removal-button");throw Problem.stopped }
        confirmedRemoval = true
        traceUI("approved-single-removal")
        try pressMatched(remove)
        traceUI("requested-single-removal")
        delay(2)
    }
    private func login() throws {
        try target()
        delay(0.5)
        var page=try frame()
        if !page.login {page.reversed=true;reversed=true}
        try require(page.login,"login-layout-unavailable")
        traceUI("login-window-ready")
        let previous=page.rgb(398,140).0
        var inputVerified=false
        let b=min(height,679)
        for method in 0...2 {
            mouseMode=method
            traceUI(["session-click","desktop-click","app-click"][method])
            try click(61,32,1.3)
            let switched=try frame()
            if abs(switched.rgb(398,140).0-previous)>0.42 {
                traceUI("appearance-updated")
                try click(61,32,1.1)
                inputVerified=true
                break
            }
            if let point=CGEvent(source:nil)?.location, abs(point.x-left-61)<2 && abs(point.y-top-32)<2 {traceUI("pointer-position-confirmed")}
            try click(210,b-235)
            let focused=try frame()
            if focused.login && focused.textBorderChanged(from:page, center:b-235) {
                traceUI("username-border-updated")
                inputVerified=true
                break
            }
        }
        try require(inputVerified,"input-unavailable")
        try require(try frame().login,"login-view-changed")
        traceUI("input-verified")
        let axApp=AXUIElementCreateApplication(proc.processIdentifier)
        _=AXUIElementSetAttributeValue(axApp,"AXManualAccessibility" as CFString,kCFBooleanTrue)
        delay(0.7)
        try mark("ready-for-input")
        let secret=file("credentials")
        let fields=try JSONDecoder().decode([String].self,from:Data(contentsOf:secret))
        try FileManager.default.removeItem(at:secret)
        try require(fields.count==2 && fields.allSatisfy{ !$0.isEmpty && !$0.contains(where:{$0.isNewline}) },"credentials-missing")
        try mark("mode","login")
        try click(210,b-235,0.65)
        let userFrame=try frame()
        try require(userFrame.login && userFrame.textBorderChanged(from:page,center:b-235),"username-focus-unconfirmed")
        traceUI("username-focused")
        try require(own(),"username-focus-lost")
        try typeInApp(fields[0])
        try require(try frame().fieldChanged(from:userFrame,center:b-235),"username-not-entered")
        try click(210,b-149,0.65)
        let passFrame=try frame()
        try require(passFrame.login && passFrame.textBorderChanged(from:userFrame,center:b-149) && passFrame.textBorderChanged(from:userFrame,center:b-235),"password-focus-unconfirmed")
        traceUI("second-field-focused")
        try require(own(),"password-focus-lost")
        try typeInApp(fields[1])
        try require(try frame().fieldChanged(from:passFrame,center:b-149),"second-field-not-entered")
        try click(210,b-85,0.3)
        traceUI("login-submitted")
        for i in 0..<120 {
            delay(0.7)
            if exists("login.engine") {
                delay(1.7)
                if try frame().dashboard { traceUI("authenticated");return }
            }
            if own() && i%4==1 {
                let latest=try frame()
                if latest.dashboard { traceUI("authenticated");return }
                if hint("دستگاه را حذف کنید") || (previous>0.85 && latest.rgb(405,140).0<0.7 && latest.rgb(200,height/2).0>0.8) {
                    try deviceDialog()
                    continue
                }
                if i==1 || i==13 {
                    if latest.login {traceUI("login-page-remained")}
                    else if latest.isBlue(80,b-104) {traceUI("login-notice")}
                    else {traceUI("login-page-changed")}
                }
                if hint("دستگاه را حذف") {traceUI("device-limit");throw Problem.stopped}
                if hint("ورود به حساب تأیید نشد") {traceUI("login-rejected");throw Problem.stopped}
                for (title,state) in [("ارتباط با سرویس برقرار نشد","login-service-failure"),("نام کاربری و رمز عبور را وارد کنید","login-empty"),("ظرفیت دستگاه","device-limit"),("حساب غیرفعال","inactive"),("اعتبار اشتراک تمام","expired"),("فهرست سرورها در دسترس","catalog-error"),("اطلاعات حساب دریافت نشد","account-data-error")] {
                    if hint(title) {traceUI(state);throw Problem.stopped}
                }
                if hint("جستجوی سرورها") && hint("انتخاب هوشمند") {
                    let dash=try frame()
                    if dash.dashboard {traceUI("authenticated");return}
                }
            }
        }
        traceUI("dashboard-not-verified")
        throw Problem.stopped
    }
    private func selectMode(proxy:Bool) throws {
        try require(try frame().dashboard,"server-list-not-ready")
        try click(302,28)
        try require(try frame().settings,"settings-unavailable")
        try click(210,110)
        let methods=try frame()
        try require(methods.settings && methods.isGreen(39,proxy ? 108 : 182),"methods-unavailable")
        try click(210,proxy ? 181 : 108)
        try require(try frame().isGreen(39,proxy ? 182 : 108),"method-not-set")
        try click(210,height-43)
        try require(try frame().settings,"save-not-confirmed")
        try click(31,31)
        try require(try frame().dashboard,"proxy-dashboard-unavailable")
        traceUI(proxy ? "proxy-selected" : "tunnel-selected")
    }
    private func tryMode(_ mode:String) throws {
        try require(try frame().dashboard,mode+"-dashboard-not-ready")
        try mark("mode",mode)
        traceUI(mode+"-connect")
        try click(210,height-46,0.14)
        let started=Date()
        var departed=false
        while Date().timeIntervalSince(started)<100 {
            let time=Date().timeIntervalSince(started)
            systemPrompts(mode)
            if !own() {
                if exists(mode+".authorization-window") && time>15 {traceUI(mode+"-requires-consent");throw Problem.stopped}
                if mode=="tunnel" && (exists("tunnel.settings") || exists("tunnel.system-settings-window")) && time>1 {
                    traceUI("tunnel-settings-opened")
                    guard let proc=NSRunningApplication.runningApplications(withBundleIdentifier:identifier).first(where:{$0.bundleURL?.path==product}) else {throw Problem.stopped}
                    _=proc.activate(options:[.activateIgnoringOtherApps])
                    delay(1.5)
                    if !own() && NSWorkspace.shared.frontmostApplication?.bundleIdentifier=="com.apple.systempreferences" && !exists("reopened") {
                        try mark("reopened")
                        let open=Process()
                        open.executableURL=URL(fileURLWithPath:"/usr/bin/open")
                        open.arguments=[product]
                        try open.run()
                        open.waitUntilExit()
                        delay(1.5)
                    }
                }
                if !own() {delay(0.4);continue}
            }
            let page=try frame()
            if page.connected {
                traceUI(mode+"-connected-ui")
                try mark(mode+".ui")
                for _ in 0..<104 {
                    delay(0.25)
                    if exists(mode+".measured"){break}
                }
                if exists(mode+".network") && exists(mode+".http") {
                    try page.png.write(to:file(mode+".png"),options:.atomic)
                    traceUI(mode+"-saved")
                } else { traceUI(mode+"-no-network-proof") }
                if try frame().connected {try click(210,height-41)}
                for _ in 0..<30 {
                    delay(0.5)
                    if try frame().dashboard { traceUI(mode+"-disconnected");return }
                }
                throw Problem.stopped
            }
            if !page.dashboard {departed=true}
            if page.dashboard && (departed || time>2) {
                if hint("اجازهٔ فعالیت") {traceUI(mode+"-background-approval")}
                else if hint("مجوز شبکه") {traceUI(mode+"-proxy-permission")}
                else if hint("سرویس اتصال پاسخ نداد") {traceUI(mode+"-service-unavailable")}
                else if hint("اتصال کامل راه‌اندازی نشد") {traceUI(mode+"-engine-unavailable")}
                else if hint("شبکه آماده نیست") {traceUI(mode+"-network-unavailable")}
                else if hint("پاسخی دریافت نشد") {traceUI(mode+"-health-unavailable")}
                else if hint("مک نتوانست اتصال را فعال کند") {traceUI(mode+"-registration-error")}
                else if hint("اتصال برقرار نشد") {traceUI(mode+"-connection-failed")}
                else {traceUI(mode+"-returned-to-list")}
                return
            }
            delay(time>25 ? 0.6 : 0.24)
        }
        traceUI(mode+"-wait-expired")
        throw Problem.stopped
    }
    func testInstalled() throws {

        defer { traceUI("sequence-ended") }
        try login()

        delay(6)
        try selectMode(proxy: true)
        try tryMode("proxy")
        if exists("proxy.http") {
            delay(2)
            try tryMode("repeat")
        }
        delay(2)
        try selectMode(proxy: false)
        try tryMode("tunnel")
    }
}

func begin() throws {
    traceUI("checking-desktop")
    try require(AXIsProcessTrusted() && CGPreflightPostEventAccess() && CGPreflightScreenCaptureAccess(),"desktop-authorization-unavailable")
    for _ in 0..<18 {
        if let app=NSRunningApplication.runningApplications(withBundleIdentifier:identifier).first(where:{$0.bundleURL?.path == product && !$0.isTerminated}) {
            if !app.isActive { _ = app.activate(options:[.activateIgnoringOtherApps]);delay(1.0) }
            traceUI("installed-application-running")
            try DesktopSession(app).testInstalled()
            return
        }
        delay(0.5)
    }
    try require(false,"no-application-process")
}
do { try begin() } catch { traceUI("test-stopped"); exit(1) }
