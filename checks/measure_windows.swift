import Cocoa
let _ = NSApplication.shared
final class LayoutProbe: NSObject {
    let owner: NSWindow? = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 610),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    let open = true
    func hide(immediately: Bool) { fatalError("Drawer hidden") }
    @objc private func reposition() {
        guard open, let owner, let work = owner.screen?.visibleFrame else { return }
        let rect = owner.frame
        let scale = min(1, max(0, work.width - rect.width) / 440)
        let width = floor(440 * scale)
        guard width >= 242 else { hide(immediately: true); return }
        let height = min(work.height, floor(max(280, rect.height - 152) * scale))
        if rect.minX - work.minX < width {
            owner.setFrameOrigin(NSPoint(x: work.minX + width, y: rect.minY))
        }
        let top = owner.frame.maxY - 56 - 12 * scale
        let y = max(work.minY, min(work.maxY - height, floor(top - height)))
        panel.setFrame(NSRect(x: owner.frame.minX - width, y: y, width: width, height: height), display: true)
    }


    func inspect() {
        let w = owner!
        w.setContentSize(NSSize(width: 420, height: 700))
        w.center()
        reposition()
        let main = w.frame, drawer = panel.frame
        let box = main.union(drawer)
        precondition(drawer.maxX == main.minX && drawer.width == 440 && drawer.height == 548)
        precondition(main.width == 420 && main.height == 700 && main.maxY - drawer.maxY == 68)
        let values = [box.width, box.height, main.minX - box.minX, box.maxY - main.maxY, main.width, main.height,
                      drawer.minX - box.minX, box.maxY - drawer.maxY, drawer.width, drawer.height]
        print(values.map { String(Int($0)) }.joined(separator: " "))
    }
}
LayoutProbe().inspect()
