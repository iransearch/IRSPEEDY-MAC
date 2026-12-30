import AppKit
let path = ProcessInfo.processInfo.environment["APP_PATH"]
for proc in NSRunningApplication.runningApplications(withBundleIdentifier: "com.irspeedy.client.mac") where proc.bundleURL?.path == path {
    _ = proc.terminate()
}
