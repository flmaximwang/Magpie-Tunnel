import Foundation

/// Ports blocked by mainstream web browsers for HTTP/HTTPS requests.
///
/// Follows the WHATWG Fetch Standard port-blocking table (which Chromium
/// enforces with `net::ERR_UNSAFE_PORT`, Firefox with `NS_ERROR_PORT_ACCESS_NOT_ALLOWED`,
/// and Safari/WebKit with a blocked-port error).
///
/// A WebUI tunnel always opens `http(s)://127.0.0.1:<local_port>/...` in the
/// user's browser, so assigning one of these ports as `localPort` makes the
/// WebUI unreachable even though the SSH tunnel itself connects fine. Remote
/// ports are not restricted because browsers only connect to `localPort`.
///
/// Sources:
/// - WHATWG Fetch Standard §2.9 Port blocking (https://fetch.spec.whatwg.org/#port-blocking)
/// - Chromium `net/base/port_util.cc` (`kRestrictedPorts`)
public enum BrowserBlockedPorts {
    /// Blocked TCP ports in `1...65535` mapped to the protocol/service that
    /// caused browsers to ban them, used to explain the rejection clearly.
    public static let services: [Int: String] = [
        1: "tcpmux",
        7: "echo",
        9: "discard",
        11: "systat",
        13: "daytime",
        15: "netstat",
        17: "qotd",
        19: "chargen",
        20: "ftp-data",
        21: "ftp",
        22: "ssh",
        23: "telnet",
        25: "smtp",
        37: "time",
        42: "name",
        43: "nicname",
        53: "domain",
        69: "tftp",
        77: "priv-rjs",
        79: "finger",
        87: "ttylink",
        95: "supdup",
        101: "hostname",
        102: "iso-tsap",
        103: "gppitnp",
        104: "acr-nema",
        109: "pop2",
        110: "pop3",
        111: "sunrpc",
        113: "auth",
        115: "sftp",
        117: "uucp-path",
        119: "nntp",
        123: "ntp",
        135: "epmap",
        137: "netbios-ns",
        139: "netbios-ssn",
        143: "imap",
        161: "snmp",
        179: "bgp",
        389: "ldap",
        427: "svrloc",
        465: "submissions",
        512: "exec",
        513: "login",
        514: "shell",
        515: "printer",
        526: "tempo",
        530: "courier",
        531: "chat",
        532: "netnews",
        540: "uucp",
        548: "afp",
        554: "rtsp",
        556: "remotefs",
        563: "nntps",
        587: "submission",
        601: "syslog-conn",
        636: "ldaps",
        989: "ftps-data",
        990: "ftps",
        993: "imaps",
        995: "pop3s",
        1719: "h323gatestat",
        1720: "h323hostcall",
        1723: "pptp",
        2049: "nfs",
        3659: "apple-sasl",
        4045: "lockd/npp",
        4190: "sieve",
        5060: "sip",
        5061: "sips",
        6000: "x11",
        6566: "sane-port",
        6665: "irc",
        6666: "irc",
        6667: "irc",
        6668: "irc",
        6669: "irc",
        6679: "osaut",
        6697: "ircs",
        10080: "amanda",
    ]

    /// Set of all browser-blocked TCP ports in `1...65535`.
    public static let ports: Set<Int> = Set(services.keys)

    /// Returns `true` when mainstream browsers block HTTP(S) access to `port`.
    public static func isBlocked(_ port: Int) -> Bool {
        ports.contains(port)
    }

    /// Well-known service name for a blocked port (e.g. `"nfs"` for 2049),
    /// or `nil` when browsers allow the port.
    public static func serviceName(for port: Int) -> String? {
        services[port]
    }

    /// Human-readable validation message explaining why `port` is rejected as a
    /// local WebUI port, or `nil` when browsers allow it.
    public static func rejectionMessage(for port: Int) -> String? {
        guard let service = services[port] else { return nil }
        return "本机端口 \(port)（\(service)）会被浏览器拦截（ERR_UNSAFE_PORT），请换用其他端口"
    }
}
