import Foundation

/// Builds the local browser URL for a tunnel target.
///
/// Two cases:
/// 1. Legacy (no template, the default for every existing config file):
///    `http://127.0.0.1:<local_port>/?k=<web_key>`, or without the key
///    `http://127.0.0.1:<local_port>/`. Magpie web only accepts the query
///    parameter name `k` — never `?key=` (that returns 401).
/// 2. Custom template (6th config field): `{port}` is replaced by the local
///    port and `{key}` by the percent-encoded key, so any WebUI (Jupyter,
///    MetaCubeXD, Grafana…) can be described without special-casing.
public enum TunnelURLBuilder {
    public static let host = "127.0.0.1"

    /// Full URL: template if present, else `http://127.0.0.1:<port>/?k=<key>`.
    public static func url(for target: TargetConfig) -> String {
        let key = target.webKey.trimmingCharacters(in: .whitespaces)
        let template = target.urlTemplate.trimmingCharacters(in: .whitespaces)
        if !template.isEmpty {
            return template
                .replacingOccurrences(of: "{port}", with: String(target.localPort))
                .replacingOccurrences(of: "{key}", with: encodeKey(key))
        }
        let base = "http://\(host):\(target.localPort)/"
        guard !key.isEmpty else { return base }
        return base + "?k=" + encodeKey(key)
    }

    /// Short menu label like `localhost:3430`.
    public static func hostPort(for target: TargetConfig) -> String {
        "localhost:\(target.localPort)"
    }

    /// Percent-encode a web key. Keys are normally alphanumeric hex, in which
    /// case this is the identity mapping; anything reserved still produces a
    /// valid URL component.
    static func encodeKey(_ key: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
    }
}
