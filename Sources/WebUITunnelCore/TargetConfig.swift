import Foundation

/// What a tunnel is for. Web UI tunnels are meant to be opened in a browser
/// (and get the panel's "打开页面"/"复制链接" actions); Background tunnels only
/// run in the background and are never opened from the app.
public enum TunnelType: String, Codable, Equatable, Hashable, CaseIterable {
    case webUI = "webui"
    case background = "background"

    public var displayName: String {
        switch self {
        case .webUI: return "Web UI"
        case .background: return "Background"
        }
    }

    /// Parse the optional 7th config field. Omitted or empty means Web UI so
    /// every legacy row keeps its exact meaning.
    public static func parse(_ text: String) -> TunnelType? {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "", "webui", "web-ui", "web_ui": return .webUI
        case "background", "bg": return .background
        default: return nil
        }
    }
}

/// One row of `targets.conf`:
/// `名字|本机端口|ssh目标|远端端口|访问密钥|打开地址|类型`。
///
/// The 5th field (key) may be empty, in which case the row keeps its trailing
/// `|` exactly like the legacy files do.
///
/// The 6th field is optional and generalises a tunnel from "magpie web" to any
/// SSH-reachable WebUI: a URL template whose `{port}` placeholder expands to
/// this row's local port. Empty means the legacy magpie rule
/// (`http://127.0.0.1:<port>/?k=<key>`), so every existing configuration keeps
/// its exact meaning.
///
/// The 7th field is optional: `webui` (default, omitted for legacy rows) or
/// `background`.
public struct TargetConfig: Equatable, Hashable, Codable {
    public var name: String
    public var localPort: Int
    public var sshTarget: String
    public var remotePort: Int
    public var webKey: String
    /// Optional URL template; `{port}` expands to `localPort`. Empty = legacy.
    public var urlTemplate: String
    /// Web UI (browser actions available) or Background (runs only, never opened).
    public var type: TunnelType

    public init(name: String, localPort: Int, sshTarget: String, remotePort: Int,
                webKey: String = "", urlTemplate: String = "",
                type: TunnelType = .webUI) {
        self.name = name
        self.localPort = localPort
        self.sshTarget = sshTarget
        self.remotePort = remotePort
        self.webKey = webKey
        self.urlTemplate = urlTemplate
        self.type = type
    }

    /// The exact `targets.conf` line for this target.
    /// With an empty key and template (and default Web UI type) this produces
    /// `name|port|ssh|rport|` (trailing `|`), byte-identical to the legacy
    /// configuration files.
    public var confLine: String {
        var fields = [name, String(localPort), sshTarget, String(remotePort), webKey]
        if !urlTemplate.isEmpty || type != .webUI {
            fields.append(urlTemplate)
        }
        if type != .webUI {
            fields.append(type.rawValue)
        }
        return fields.joined(separator: "|")
    }

    /// Built-in defaults mirroring the legacy daemon. Used only when the
    /// configuration file does not exist at all (fresh install); an existing
    /// file with zero targets intentionally runs zero tunnels.
    public static let builtInDefaults: [TargetConfig] = [
        TargetConfig(
            name: "TC2C4G2026",
            localPort: 3430,
            sshTarget: "ubuntu@43.142.18.254",
            remotePort: 3430,
            webKey: "3bdf4869eb195854f1f322fee217dc6c"
        ),
        TargetConfig(
            name: "ZLab4090D",
            localPort: 3431,
            sshTarget: "wangfanlin1@100.68.85.3",
            remotePort: 3430,
            webKey: ""
        ),
    ]
}
