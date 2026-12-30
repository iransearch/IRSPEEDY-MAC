import Foundation
import Darwin
import ServiceManagement

// Keep macOS approval independent from the app's installation location.
// The daemon can already be awaiting approval even when register() throws.
@MainActor
enum TunnelService {
    enum Issue: String { case approval, registration, service }
    static let key = "irspeedyServiceProtocol"
    static let version = 3

    static func prepare(defaults: UserDefaults = .standard,
                        status: () -> SMAppService.Status,
                        register: () throws -> Void,
                        unregister: () async throws -> Void) async -> Issue? {
        let previous = defaults.integer(forKey: key)
        var state = status()
        // A missing user preference is not evidence that the enabled daemon
        // is obsolete. Do not remove a service just approved in Settings.
        if state == .enabled && previous > 0 && previous < version {
            do {
                try await unregister()
                defaults.removeObject(forKey: key)
                // Allow launchd to finish unloading before registering again.
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                return status() == .requiresApproval ? .approval : .registration
            }
            state = status()
            guard state != .enabled else { return .registration }
        }

        guard !Task.isCancelled else { return .registration }
        if state == .requiresApproval { return .approval }
        if state == .enabled {
            if previous == 0 { defaults.set(version, forKey: key) }
            return nil
        }
        guard state == .notRegistered || state == .notFound else { return .registration }
        // A new registration supersedes any saved version, even if the
        // framework reports approval before its status has caught up.
        defaults.removeObject(forKey: key)
        var pendingApproval = false
        do {
            try register()
        } catch {
            let failure = error as NSError
            pendingApproval = failure.code == kSMErrorLaunchDeniedByUser ||
                (failure.domain == "SMAppServiceErrorDomain" && failure.code == Int(EPERM))
        }
        // Use the state after registration even on an already-registered
        // response. Never connect while the system is waiting for consent.
        state = status()
        // The authorization dialog can close before the new registration is
        // visible. Poll only status, without prompting or registering again.
        for delay: UInt64 in [100, 250, 500] {
            guard state == .notRegistered || state == .notFound else { break }
            do { try await Task.sleep(nanoseconds: delay * 1_000_000) }
            catch { return .registration }
            state = status()
        }
        if state == .enabled || state == .requiresApproval {
            defaults.set(version, forKey: key)
            return state == .enabled ? nil : .approval
        }
        return pendingApproval ? .approval : .registration
    }

    // A Mach service can lag behind its enabled status on first approval.
    // Retry a read-only handshake once, never a request to start a tunnel.
    static func handshake(status: () -> SMAppService.Status,
                          probe: @MainActor () async -> Bool) async -> Issue? {
        func permissionIssue() -> Issue? {
            let state = status()
            if state == .requiresApproval { return .approval }
            return state == .enabled ? nil : .registration
        }
        for attempt in 0...1 {
            if attempt > 0 {
                do { try await Task.sleep(nanoseconds: 400_000_000) }
                catch { return .service }
            }
            guard !Task.isCancelled else { return .service }
            if let issue = permissionIssue() { return issue }
            if await probe() { return permissionIssue() }
        }
        return permissionIssue() ?? .service
    }
}
