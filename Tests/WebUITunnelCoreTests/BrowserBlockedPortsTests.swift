import XCTest
@testable import WebUITunnelCore

final class BrowserBlockedPortsTests: XCTestCase {
    func testContainsWHATWGAndChromiumRestrictedPorts() {
        // Representative ports from WHATWG Fetch §2.9 and Chromium kRestrictedPorts
        let mustBlock: [(port: Int, service: String)] = [
            (1, "tcpmux"),
            (22, "ssh"),
            (25, "smtp"),
            (53, "domain"),
            (110, "pop3"),
            (143, "imap"),
            (465, "submissions"),
            (587, "submission"),
            (993, "imaps"),
            (995, "pop3s"),
            (1723, "pptp"),
            (2049, "nfs"),
            (3659, "apple-sasl"),
            (4045, "lockd/npp"),
            (4190, "sieve"),
            (5060, "sip"),
            (5061, "sips"),
            (6000, "x11"),
            (6566, "sane-port"),
            (6665, "irc"),
            (6666, "irc"),
            (6667, "irc"),
            (6668, "irc"),
            (6669, "irc"),
            (6679, "osaut"),
            (6697, "ircs"),
            (10080, "amanda"),
        ]

        XCTAssertEqual(BrowserBlockedPorts.ports.count, 82,
                       "WHATWG Fetch + Chromium 受限表应包含 82 个 1...65535 端口")
        XCTAssertTrue(BrowserBlockedPorts.ports.allSatisfy { (1...65535).contains($0) })

        for item in mustBlock {
            XCTAssertTrue(BrowserBlockedPorts.isBlocked(item.port),
                          "端口 \(item.port) (\(item.service)) 应被识别为浏览器拦截端口")
            XCTAssertEqual(BrowserBlockedPorts.serviceName(for: item.port), item.service)
            let message = BrowserBlockedPorts.rejectionMessage(for: item.port)
            XCTAssertNotNil(message)
            XCTAssertTrue(message?.contains("\(item.port)") == true, message ?? "")
            XCTAssertTrue(message?.contains(item.service) == true, message ?? "")
            XCTAssertTrue(message?.contains("ERR_UNSAFE_PORT") == true, message ?? "")
        }
    }

    func testAllowsCommonWebAndTunnelPorts() {
        let allowed = [80, 443, 2048, 2050, 2051, 3000, 3430, 3431, 5000, 8000, 8080, 8443, 8788, 9090, 9091, 12048]
        for port in allowed {
            XCTAssertFalse(BrowserBlockedPorts.isBlocked(port), "常用 Web/隧道端口 \(port) 不应被拦截")
            XCTAssertNil(BrowserBlockedPorts.serviceName(for: port))
            XCTAssertNil(BrowserBlockedPorts.rejectionMessage(for: port))
        }
    }

    func testBuiltInDefaultsDoNotUseBlockedLocalPorts() {
        for target in TargetConfig.builtInDefaults {
            XCTAssertFalse(BrowserBlockedPorts.isBlocked(target.localPort),
                           "内置默认目标 \(target.name) 的本机端口 \(target.localPort) 不能在拦截列表内")
        }
    }
}
