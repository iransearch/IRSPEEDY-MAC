import AppKit
import XCTest

private let root = URL(fileURLWithPath: "CHECK_ROOT_PATH", isDirectory: true)
private let product = "INSTALLED_APP_PATH"
private let identifier = "com.irspeedy.client.mac"
private func file(_ item: String) -> URL { root.appendingPathComponent(item) }
private func exists(_ item: String) -> Bool { FileManager.default.fileExists(atPath:file(item).path) }
private func mark(_ item: String, _ value: String = "") throws {
    try Data(value.utf8).write(to:file(item), options:.atomic)
}
private func delay(_ count:Double) { RunLoop.current.run(until: Date().addingTimeInterval(count)) }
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
    var login:Bool {
        let y=min(height,679)-85
        return isBlue(79,y) && isBlue(340,y) && !isBlue(55,135) && !isBlue(80,height-42)
    }
    var dashboard:Bool { isBlue(48,133) && isBlue(171,133) && isBlue(65,height-45) && isBlue(345,height-45) }
    var settings:Bool { isRed(25,27) && isBlue(75,height-43) }
    var connected:Bool { isRed(66,height-41) && isRed(338,height-41) && isRed(145,height-38) && !isBlue(48,133) }
}
@MainActor
final class SignedUI:XCTestCase {
    private let app=XCUIApplication(url:URL(fileURLWithPath:product))
    private var reversed=false
    private var height=0.0
    private var window:XCUIElement { app.windows.firstMatch }
    private func own() -> Bool {
        guard let a=NSWorkspace.shared.frontmostApplication else { return false }
        return a.bundleIdentifier == identifier && a.bundleURL?.path == product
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
    private func target() throws {
        try require(own(),"application-not-frontmost")
        let f=window.frame
        try require(abs(f.width-420)<2 && f.height>=600 && f.height<=705,"unexpected-window")
        height=Double(f.height)
    }
    private func click(_ x:Double,_ y:Double,_ settle:Double=0.85) throws {
        try target()
        let point=window.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:x,dy:y))
        try require(own(),"focus-lost")
        point.click()
        delay(settle)
    }
    private func frame() throws -> Frame {
        try target()
        return try Frame(window.screenshot().pngRepresentation,height:height,reversed:reversed)
    }
    private func hint(_ text:String)->Bool {
        let p=NSPredicate(format:"label CONTAINS %@ OR title CONTAINS %@",text,text)
        return window.descendants(matching:.any).matching(p).firstMatch.exists
    }
    private func login() throws {
        traceUI("checking-signed-login")
        try require(app.wait(for:.runningForeground,timeout:15),"app-not-running")
        try require(window.waitForExistence(timeout:10),"app-window-unavailable")
        delay(1)
        var page=try frame()
        if !page.login {page.reversed=true;reversed=true}
        try require(page.login,"login-layout-unavailable")
        traceUI("login-window-ready")
        if exists("probeonly") {
            try click(210, min(height,679)-235,0.5)
            traceUI("login-field-clicked")
            return
        }
        try mark("ready-for-input")
        let secret=file("credentials")
        let fields=try JSONDecoder().decode([String].self,from:Data(contentsOf:secret))
        try FileManager.default.removeItem(at:secret)
        try require(fields.count==2 && fields.allSatisfy{ !$0.isEmpty && !$0.contains(where:{$0.isNewline}) },"credentials-missing")
        try mark("mode","login")
        let b=min(height,679)
        try click(210,b-235,0.4)
        traceUI("username-focused")
        try require(own(),"username-focus-lost")
        app.typeText(fields[0])
        try click(210,b-149,0.4)
        traceUI("second-field-focused")
        try require(own(),"password-focus-lost")
        app.typeText(fields[1])
        try click(210,b-85,0.3)
        traceUI("login-submitted")
        for i in 0..<120 {
            delay(0.7)
            if exists("login.engine") {
                delay(1.7)
                if try frame().dashboard { traceUI("authenticated");return }
            }
            if i%6==4 && own() {
                if hint("دستگاه را حذف") {traceUI("device-limit");throw Problem.stopped}
                if hint("ورود به حساب تأیید نشد") {traceUI("login-rejected");throw Problem.stopped}
                if hint("جستجوی سرورها") && hint("انتخاب هوشمند") {
                    let dash=try frame()
                    if dash.dashboard {traceUI("authenticated");return}
                }
            }
        }
        traceUI("dashboard-not-verified")
        throw Problem.stopped
    }
    private func selectProxy() throws {
        try require(try frame().dashboard,"server-list-not-ready")
        try click(302,28)
        try require(try frame().settings,"settings-unavailable")
        try click(210,110)
        let methods=try frame()
        try require(methods.settings && methods.isGreen(39,108),"methods-unavailable")
        try click(210,181)
        try require(try frame().isGreen(39,182),"proxy-toggle-not-set")
        try click(210,height-43)
        try require(try frame().settings,"save-not-confirmed")
        try click(31,31)
        try require(try frame().dashboard,"proxy-dashboard-unavailable")
        traceUI("proxy-selected")
    }
    private func tryMode(_ mode:String) throws {
        try require(try frame().dashboard,mode+"-dashboard-not-ready")
        try mark("mode",mode)
        traceUI(mode+"-connect")
        try click(210,height-46,0.14)
        let started=Date()
        var departed=false
        while Date().timeIntervalSince(started)<145 {
            let time=Date().timeIntervalSince(started)
            systemPrompts(mode)
            if !own() {
                if mode=="tunnel" && (exists("tunnel.settings") || exists("tunnel.system-settings-window")) && time>1 {
                    traceUI("tunnel-settings-opened")
                    guard let proc=NSRunningApplication.runningApplications(withBundleIdentifier:identifier).first(where:{$0.bundleURL?.path==product}) else {throw Problem.stopped}
                    _=proc.activate(options:[.activateIgnoringOtherApps])
                    delay(1.5)
                }
                if !own() {delay(0.4);continue}
            }
            let page=try frame()
            if page.connected {
                traceUI(mode+"-connected-ui")
                try mark(mode+".ui")
                for _ in 0..<48 {
                    delay(0.25)
                    if exists(mode+".http"){break}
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
                else if hint("ثبت کند") {traceUI(mode+"-registration-error")}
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
        continueAfterFailure=false
        defer { traceUI("sequence-ended") }
        try login()
        if exists("probeonly") { return }
        delay(6)
        try tryMode("tunnel")
        delay(2)
        try selectProxy()
        try tryMode("proxy")
    }
}
