import Foundation
import Darwin
import ServiceManagement
import CryptoKit

// Keep macOS approval independent from the app's installation location.
// The daemon can already be awaiting approval even when register() throws.
@MainActor
enum TunnelService {
    enum Issue: String { case approval, registration, service }
    static let key = "irspeedyServiceProtocol"
    // Reload a known older registration once. An enabled v4 registration is
    // shared by both modes and survives every subsequent connect/disconnect.
    static let version = 4
    private static let revisionKey = "irspeedyRegisteredHelper"
    private static let repairKey = "irspeedyServiceRepair"

    // A previous binary can still be registered even if the IPC version
    // hasn't changed. Track the actual signed executable, plist and location.
    static func revision(_ library: URL) -> Data? {
        var hash = SHA256()
        hash.update(data: Data(library.standardizedFileURL.path.utf8))
        for file in ["LaunchDaemons/\(tunnelLabel).plist", "LaunchServices/\(tunnelLabel)"] {
            guard let data = try? Data(contentsOf: library.appendingPathComponent(file), options: .mappedIfSafe),
                  !data.isEmpty else { return nil }
            hash.update(data: Data(SHA256.hash(data: data)))
        }
        return Data(hash.finalize())
    }

    // Only authorize a single registration refresh for a nonresponding,
    // already enabled service. Never repeat an actual start or bypass denial.
    static func claimRepair(defaults: UserDefaults = .standard, revision: Data,
                            status: SMAppService.Status, idle: Bool) -> Bool {
        guard idle, status == .enabled, !Task.isCancelled,
              defaults.data(forKey: repairKey) != revision else { return false }
        defaults.set(revision, forKey: repairKey)
        return true
    }

    static func prepare(defaults: UserDefaults = .standard,
                        revision: Data? = nil, repair: Bool = false,
                        status: () -> SMAppService.Status,
                        register: () throws -> Void,
                        unregister: () async throws -> Void) async -> Issue? {
        let previous = defaults.integer(forKey: key)
        var state = status()
        // A missing user preference is not evidence that the enabled daemon
        // is obsolete. Do not remove a service just approved in Settings.
        let stored = defaults.data(forKey: revisionKey)
        let changed = revision != nil && stored != nil && stored != revision
        func remember() {
            defaults.set(version, forKey: key)
            if let revision { defaults.set(revision, forKey: revisionKey) }
        }
        if state == .enabled && (repair || changed || (previous > 0 && previous < version)) {
            do {
                try await unregister()
                defaults.removeObject(forKey: key)
                defaults.removeObject(forKey: revisionKey)
                // Allow launchd to finish unloading before registering again.
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                // A stale registration may already have disappeared.
                if status() == .requiresApproval { return .approval }
                guard status() == .notRegistered || status() == .notFound else { return .registration }
            }
            state = status()
            guard state != .enabled else { return .registration }
        }

        guard !Task.isCancelled else { return .registration }
        if state == .requiresApproval { return .approval }
        if state == .enabled {
            if previous == 0 || stored != revision { remember() }
            return nil
        }
        guard state == .notRegistered || state == .notFound else { return .registration }
        // A new registration supersedes any saved version, even if the
        // framework reports approval before its status has caught up.
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: revisionKey)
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
            remember()
            return state == .enabled ? nil : .approval
        }
        return pendingApproval ? .approval : .registration
    }

    // A Mach service can lag behind its enabled status on first approval.
    // Retry only a read-only handshake, never a request to start a session.
    static func handshake(status: () -> SMAppService.Status,
                          probe: @MainActor () async -> Bool) async -> Issue? {
        func permissionIssue() -> Issue? {
            let state = status()
            if state == .requiresApproval { return .approval }
            return state == .enabled ? nil : .registration
        }
        for delay: UInt64 in [0, 400, 1000, 1800] {
            if delay > 0 {
                do { try await Task.sleep(nanoseconds: delay * 1_000_000) }
                catch { return .service }
            }
            guard !Task.isCancelled else { return .service }
            if let issue = permissionIssue() { return issue }
            if await probe() { return permissionIssue() }
        }
        return permissionIssue() ?? .service
    }
}
