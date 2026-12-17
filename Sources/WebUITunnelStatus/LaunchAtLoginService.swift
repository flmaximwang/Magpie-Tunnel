import AppKit
import Foundation
import ServiceManagement

/// The state of the "launch at login" registration as shown in Settings.
enum LaunchAtLoginStatus: Equatable {
    case enabled
    case disabled
    /// The system knows about the login item but the user still has to allow it.
    case requiresApproval
    /// Launching at login cannot work in the current environment.
    case unavailable(reason: String)

    /// What the switch should show. `requiresApproval` is still "registered",
    /// so the switch stays on and the approval hint explains what is missing.
    var isSwitchOn: Bool {
        switch self {
        case .enabled, .requiresApproval:
            return true
        case .disabled, .unavailable:
            return false
        }
    }

    /// Whether the user can flip the switch at all.
    var isInteractive: Bool {
        switch self {
        case .unavailable:
            return false
        case .enabled, .disabled, .requiresApproval:
            return true
        }
    }
}

struct LaunchAtLoginError: Error, LocalizedError, Equatable {
    let message: String

    var errorDescription: String? { message }
}

/// The seam between the settings UI and the system login-item APIs.
protocol LaunchAtLoginBackend {
    func currentStatus() -> LaunchAtLoginStatus
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

/// Owns the register/unregister transitions and turns any thrown error into a
/// `LaunchAtLoginError` the view can display verbatim.
final class LaunchAtLoginController {
    private let backend: LaunchAtLoginBackend

    init(backend: LaunchAtLoginBackend = LiveLaunchAtLoginBackend()) {
        self.backend = backend
    }

    var status: LaunchAtLoginStatus { backend.currentStatus() }

    func setEnabled(_ enabled: Bool) -> Result<LaunchAtLoginStatus, LaunchAtLoginError> {
        do {
            if enabled {
                try backend.register()
            } else {
                try backend.unregister()
            }
            return .success(backend.currentStatus())
        } catch let error as LaunchAtLoginError {
            return .failure(error)
        } catch {
            return .failure(LaunchAtLoginError(message: error.localizedDescription))
        }
    }

    func openSystemSettings() {
        backend.openSystemSettings()
    }
}

/// Fallback backend for macOS 12: a per-user LaunchAgent plist that runs
/// `/usr/bin/open -a <app>` at login.
struct LaunchAgentLaunchAtLoginBackend: LaunchAtLoginBackend {
    let launchAgentsDirectory: URL
    let label: String
    let appBundlePath: String

    init(launchAgentsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true),
         label: String = "com.maxim.magpie-web-tunnel",
         appBundlePath: String = Bundle.main.bundleURL.path) {
        self.launchAgentsDirectory = launchAgentsDirectory
        self.label = label
        self.appBundlePath = appBundlePath
    }

    var plistURL: URL {
        launchAgentsDirectory.appendingPathComponent("\(label).plist")
    }

    func currentStatus() -> LaunchAtLoginStatus {
        guard !appBundlePath.isEmpty else {
            return .unavailable(reason: LiveLaunchAtLoginBackend.bundleRequiredMessage)
        }
        return FileManager.default.fileExists(atPath: plistURL.path) ? .enabled : .disabled
    }

    func register() throws {
        guard !appBundlePath.isEmpty else {
            throw LaunchAtLoginError(message: LiveLaunchAtLoginBackend.bundleRequiredMessage)
        }
        try FileManager.default.createDirectory(at: launchAgentsDirectory,
                                                withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-a", appBundlePath],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist,
                                                      format: .xml,
                                                      options: 0)
        try data.write(to: plistURL, options: .atomic)
    }

    func unregister() throws {
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return }
        try FileManager.default.removeItem(at: plistURL)
    }

    func openSystemSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension",
        ]
        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            if NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}

/// The real backend. On macOS 13+ this uses `SMAppService.mainApp`, which
/// requires running from a real `.app` bundle; on macOS 12 it falls back to a
/// LaunchAgent. Outside an app bundle the feature reports itself unavailable
/// instead of failing with a system error.
struct LiveLaunchAtLoginBackend: LaunchAtLoginBackend {
    static let bundleRequiredMessage = "仅在以 WebUI-Tunnel.app 方式运行时支持开机自动启动"

    private var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    func currentStatus() -> LaunchAtLoginStatus {
        guard isAppBundle else {
            return .unavailable(reason: Self.bundleRequiredMessage)
        }
        if #available(macOS 13.0, *) {
            return Self.status(from: SMAppService.mainApp.status)
        } else {
            return LaunchAgentLaunchAtLoginBackend().currentStatus()
        }
    }

    @available(macOS 13.0, *)
    static func status(from serviceStatus: SMAppService.Status) -> LaunchAtLoginStatus {
        switch serviceStatus {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            // macOS returns `.notFound` for a valid app bundle that has never
            // been registered in BTM yet; treat it as off so the user can
            // flip the switch and call `register()`.
            return .disabled
        @unknown default:
            return .unavailable(reason: "系统登录项状态未知")
        }
    }

    func register() throws {
        guard isAppBundle else {
            throw LaunchAtLoginError(message: Self.bundleRequiredMessage)
        }
        if #available(macOS 13.0, *) {
            do {
                try SMAppService.mainApp.register()
            } catch {
                if SMAppService.mainApp.status == .requiresApproval {
                    return
                }
                throw error
            }
        } else {
            try LaunchAgentLaunchAtLoginBackend().register()
        }
    }

    func unregister() throws {
        guard isAppBundle else {
            throw LaunchAtLoginError(message: Self.bundleRequiredMessage)
        }
        if #available(macOS 13.0, *) {
            let status = SMAppService.mainApp.status
            if status == .notRegistered || status == .notFound {
                return
            }
            try SMAppService.mainApp.unregister()
        } else {
            try LaunchAgentLaunchAtLoginBackend().unregister()
        }
    }

    func openSystemSettings() {
        if #available(macOS 13.0, *) {
            SMAppService.openSystemSettingsLoginItems()
        } else {
            LaunchAgentLaunchAtLoginBackend().openSystemSettings()
        }
    }
}
