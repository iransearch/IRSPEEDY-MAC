import Darwin

// Disposable Intel runner only. This driver sends a generated session on stdin
// and records only closed result codes. It does not install a system daemon.
func trial(_ retain: Bool) throws {
    guard geteuid() == 0, ProcessInfo.processInfo.environment["IRSPEEDY_PROBE"] == "hosted-intel",
          let line = readLine(), let canonical = SessionRequest.canonical(Data(line.utf8)),
          var payload = SessionRequest.canonical(canonical) else { throw TunnelStartFailure.engine }
    let path = try privateCore()
    let fs = FileManager.default
    let base = path.deletingLastPathComponent()
    defer { if fs.fileExists(atPath: base.path) { try? fs.removeItem(at: base) } }
    let proc = Process(), stdin = Pipe(), stdout = Pipe()
    proc.executableURL = path
    proc.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/empty"]
    proc.arguments = ["--tun"]
    proc.standardInput = stdin
    proc.standardOutput = stdout
    proc.standardError = FileHandle.nullDevice
    let start = ProcessInfo.processInfo.systemUptime
    try proc.run()
    // A watchdog is independent of both the protocol reader and parent client.
    let timed = DispatchWorkItem {
        if proc.isRunning { try? stdin.fileHandleForWriting.close() }
    }
    DispatchQueue.global().asyncAfter(deadline: .now()+4.5, execute: timed)
    DispatchQueue.global().asyncAfter(deadline: .now()+6) { if proc.isRunning { proc.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now()+7) {
        if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
    }
    if !retain { try fs.removeItem(at: base) }
    payload.append(10)
    var frameMS = -1
    var ready = false, writeOK = false, unexpected = false
    do {
        try stdin.fileHandleForWriting.write(contentsOf: payload)
        writeOK = true
        var buffer = Data()
        let stream = stdout.fileHandleForReading
        while let chunk = try stream.read(upToCount: 4096), !chunk.isEmpty {
            buffer.append(chunk)
            if let end = buffer.firstIndex(of: 10) {
                frameMS = Int(1000 * (ProcessInfo.processInfo.systemUptime - start))
                let frame = String(decoding: buffer[..<end], as: UTF8.self)
                ready = frame.hasPrefix("READY 0 ") && proc.isRunning
                unexpected = !ready
                if ready { usleep(300000) }
                break
            }
            if buffer.count > 65536 { unexpected = true; break }
        }
    } catch { }
    try? stdin.fileHandleForWriting.close()
    proc.waitUntilExit()
    timed.cancel()
    let elapsed = Int(1000 * (ProcessInfo.processInfo.systemUptime - start))
    let state = proc.terminationReason == .exit ? "exit" : "signal"
    print("signed child write=\(writeOK) ready=\(ready) unexpected=\(unexpected) \(state)=\(proc.terminationStatus) frame_ms=\(frameMS) ms=\(elapsed)")
}
signal(SIGPIPE, SIG_IGN)
guard CommandLine.arguments.count == 2, ["keep","unlink"].contains(CommandLine.arguments[1]) else { exit(2) }
do {
    try trial(CommandLine.arguments[1] == "keep")
} catch let stage as TunnelStartFailure {
    print("staging=\(stage.rawValue)")
    exit(3)
} catch { print("trial failed during file or process operation"); exit(4) }
