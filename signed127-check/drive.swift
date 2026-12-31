// Observe the actual service without registering a system service or opening XPC.
private extension Tunnel {
    var runningTask: Process? { child }
}
private func exercise() {
    signal(SIGPIPE, SIG_IGN)
    var uid: uid_t = 0
    guard geteuid() == 0, ProcessInfo.processInfo.environment["IRSPEEDY_PROBE"] == "hosted-intel",
          SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil, consoleUser(uid),
          let line = readLine(), let canonical = SessionRequest.canonical(Data(line.utf8))
    else { print("driver precondition failed"); exit(2) }
    let session = Tunnel(uid: uid, clientPID: getpid())
    let start = ProcessInfo.processInfo.systemUptime
    DispatchQueue.global().asyncAfter(deadline: .now()+8) { session.stop { _ in exit(3) } }
    DispatchQueue.global().asyncAfter(deadline: .now()+13) { exit(4) }
    session.start(canonical) { success in
        guard success, let proc = session.runningTask, let path = proc.executableURL else {
            session.traffic { value in
                print("failure=" + TunnelStartFailure.reported(value).rawValue)
                exit(5)
            }
            return
        }
        let ms = Int(1000 * (ProcessInfo.processInfo.systemUptime - start))
        let directory = path.deletingLastPathComponent()
        let retained = proc.isRunning && directory.lastPathComponent.hasPrefix("irspeedy-") &&
            directory.deletingLastPathComponent().path == "/private/var/run" && FileManager.default.isExecutableFile(atPath: path.path)
        queue.asyncAfter(deadline: .now()+2.8) {
            session.traffic { frames in
                let counters = frames.prefix { $0 != "\n" }.split(separator: " ")
                let stats = counters.count == 5 && counters[0] == "STATS" && frames.contains("\nAPPS ")
                let payload = stats && (Int(counters[1]) ?? 0) >= 16 && (Int(counters[2]) ?? 0) >= 16
                let alive = proc.isRunning && FileManager.default.isExecutableFile(atPath: path.path)
                session.stop { stopped in
                    let clean = !FileManager.default.fileExists(atPath: directory.path) && owner == nil && session.runningTask == nil
                    let normal = !proc.isRunning && proc.terminationReason == .exit && proc.terminationStatus == 0
                    session.traffic { after in
                        let idle = stopped && normal && after.isEmpty
                        print("ready_ms=\(ms) retained=\(retained && alive) stats=\(stats) payload=\(payload) stopped=\(idle) cleaned=\(clean)")
                        exit(retained && alive && stats && payload && idle && clean ? 0 : 6)
                    }
                }
            }
        }
    }
}
exercise()
dispatchMain()
