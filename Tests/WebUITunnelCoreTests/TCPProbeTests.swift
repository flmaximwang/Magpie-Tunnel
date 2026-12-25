import XCTest
@testable import WebUITunnelCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class TCPProbeTests: XCTestCase {
    /// Bind port 0, learn the ephemeral port, close — returns a free port.
    func freePort() -> Int {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        precondition(sock >= 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        precondition(bindResult == 0)
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                _ = getsockname(sock, sa, &len)
            }
        }
        let port = Int(UInt16(bigEndian: bound.sin_port))
        close(sock)
        return port
    }

    var listener: Process!

    /// Start `/usr/bin/nc -l 127.0.0.1 <port>` as a throwaway listener.
    func startListener(port: Int) throws -> Process {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        proc.arguments = ["-l", "127.0.0.1", String(port)]
        try proc.run()
        // Give nc a moment to bind.
        Thread.sleep(forTimeInterval: 0.3)
        return proc
    }

    override func tearDown() {
        listener?.terminate()
        listener?.waitUntilExit()
        listener = nil
        super.tearDown()
    }

    func testProbeSucceedsAgainstOpenPort() throws {
        let port = freePort()
        listener = try startListener(port: port)
        XCTAssertTrue(TCPProbe.canConnect(port: port, timeout: 2.0))
    }

    func testProbeFailsAgainstClosedPort() {
        let port = freePort()
        XCTAssertFalse(TCPProbe.canConnect(port: port, timeout: 0.5))
    }

    func testProbeRejectsInvalidPorts() {
        XCTAssertFalse(TCPProbe.canConnect(port: 0))
        XCTAssertFalse(TCPProbe.canConnect(port: 70000))
        XCTAssertFalse(TCPProbe.canConnect(port: -5))
        XCTAssertEqual(TCPProbe.probeTunnel(port: 0, settleTimeout: 0.1), .localClosed)
        XCTAssertEqual(TCPProbe.probeTunnel(port: 70000, settleTimeout: 0.1), .localClosed)
    }

    // MARK: - probeTunnel

    private final class MockTCPServer {
        enum Mode {
            case holdOpen
            case sendBanner(Data)
            case closeImmediately
            case replyHTTP(String)
            case readThenClose
        }

        let port: Int
        private let listenFD: Int32
        private let mode: Mode
        private let lock = NSLock()
        private var stopRequested = false
        private var acceptedFDs: [Int32] = []
        private let queue = DispatchQueue(label: "tcpprobe.mockserver")
        private let stoppedSemaphore = DispatchSemaphore(value: 0)

        init(mode: Mode) throws {
            self.mode = mode
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
            let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else {
                let err = errno
                close(fd)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
            }

            var actual = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            withUnsafeMutablePointer(to: &actual) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    _ = getsockname(fd, sa, &len)
                }
            }
            self.port = Int(UInt16(bigEndian: actual.sin_port))
            guard listen(fd, 16) == 0 else {
                let err = errno
                close(fd)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
            }
            self.listenFD = fd
            queue.async { self.serve() }
        }

        private func isStopping() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopRequested
        }

        private func serve() {
            defer { stoppedSemaphore.signal() }
            while !isStopping() {
                var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, 20)
                if ready <= 0 { continue }

                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let client = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        accept(listenFD, sa, &clientLen)
                    }
                }
                guard client >= 0 else { continue }
                var noSigPipe: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

                switch mode {
                case .closeImmediately:
                    close(client)
                case .holdOpen:
                    lock.lock()
                    acceptedFDs.append(client)
                    lock.unlock()
                case .sendBanner(let data):
                    _ = data.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return 0 }
                        return send(client, base, data.count, 0)
                    }
                    lock.lock()
                    acceptedFDs.append(client)
                    lock.unlock()
                case .replyHTTP(let statusLine):
                    var buf = [UInt8](repeating: 0, count: 512)
                    _ = recv(client, &buf, buf.count, 0)
                    let payload = Data("\(statusLine)\r\nConnection: close\r\n\r\n".utf8)
                    _ = payload.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return 0 }
                        return send(client, base, payload.count, 0)
                    }
                    close(client)
                case .readThenClose:
                    var buf = [UInt8](repeating: 0, count: 512)
                    _ = recv(client, &buf, buf.count, 0)
                    close(client)
                }
            }
        }

        func stop() {
            lock.lock()
            if stopRequested {
                lock.unlock()
                return
            }
            stopRequested = true
            let clients = acceptedFDs
            acceptedFDs.removeAll()
            lock.unlock()

            close(listenFD)
            _ = stoppedSemaphore.wait(timeout: .now() + 2.0)
            for client in clients {
                close(client)
            }
        }

        deinit {
            stop()
        }
    }

    func testProbeTunnelReturnsLocalClosedWhenPortNotListening() {
        let port = freePort()
        XCTAssertEqual(TCPProbe.probeTunnel(port: port, connectTimeout: 0.3, settleTimeout: 0.2), .localClosed)
    }

    func testProbeTunnelReturnsReachableWhenConnectionStaysOpen() throws {
        let server = try MockTCPServer(mode: .holdOpen)
        defer { server.stop() }

        XCTAssertEqual(TCPProbe.probeTunnel(port: server.port, connectTimeout: 1.0, settleTimeout: 0.15), .reachable)
    }

    func testProbeTunnelReturnsReachableFastWhenBannerArrives() throws {
        let server = try MockTCPServer(mode: .sendBanner(Data("SSH-2.0-Mock\r\n".utf8)))
        defer { server.stop() }

        let start = Date()
        let result = TCPProbe.probeTunnel(port: server.port, connectTimeout: 1.0, settleTimeout: 1.0)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result, .reachable)
        XCTAssertLessThan(elapsed, 0.4, "收到服务端数据时应立即判定可达，无需等满 settleTimeout")
    }

    func testProbeTunnelReturnsRemoteUnreachableOnImmediateEOF() throws {
        let server = try MockTCPServer(mode: .closeImmediately)
        defer { server.stop() }

        let start = Date()
        let result = TCPProbe.probeTunnel(port: server.port, connectTimeout: 1.0, settleTimeout: 1.0)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result, .remoteUnreachable)
        XCTAssertLessThan(elapsed, 0.4, "收到 EOF 时应立即返回 remoteUnreachable")
    }

    func testProbeTunnelStopsEarlyWhenCancelled() throws {
        let server = try MockTCPServer(mode: .holdOpen)
        defer { server.stop() }

        let flagLock = NSLock()
        var cancelled = false
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) {
            flagLock.lock()
            cancelled = true
            flagLock.unlock()
        }

        let start = Date()
        let result = TCPProbe.probeTunnel(port: server.port, connectTimeout: 1.0, settleTimeout: 2.0) {
            flagLock.lock()
            defer { flagLock.unlock() }
            return cancelled
        }
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result, .localClosed)
        XCTAssertLessThan(elapsed, 0.5, "取消标志触发后应提前中断观察窗口")
    }

    // MARK: - probeHTTP

    func testProbeHTTPReturnsLocalClosedWhenPortNotListening() {
        let port = freePort()
        XCTAssertEqual(TCPProbe.probeHTTP(port: port, connectTimeout: 0.3, responseTimeout: 0.3), .localClosed)
    }

    func testProbeHTTPReturnsHTTPResponsiveForHTTPStatusLine() throws {
        let server = try MockTCPServer(mode: .replyHTTP("HTTP/1.1 404 Not Found"))
        defer { server.stop() }

        let start = Date()
        let result = TCPProbe.probeHTTP(port: server.port, connectTimeout: 1.0, responseTimeout: 2.0)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result, .httpResponsive)
        XCTAssertLessThan(elapsed, 0.5, "HTTP 响应应立即判定可达")
    }

    func testProbeHTTPReturnsNonHTTPResponsiveForBanner() throws {
        let server = try MockTCPServer(mode: .sendBanner(Data("SSH-2.0-Mock\r\n".utf8)))
        defer { server.stop() }

        let result = TCPProbe.probeHTTP(port: server.port, connectTimeout: 1.0, responseTimeout: 1.0)
        XCTAssertEqual(result, .nonHTTPResponsive)
    }

    func testProbeHTTPReturnsRemoteUnreachableOnImmediateClose() throws {
        let server = try MockTCPServer(mode: .closeImmediately)
        defer { server.stop() }

        let result = TCPProbe.probeHTTP(port: server.port, connectTimeout: 1.0, responseTimeout: 1.0)
        XCTAssertEqual(result, .remoteUnreachable)
    }

    func testProbeHTTPReturnsRemoteUnreachableOnCloseAfterRequest() throws {
        let server = try MockTCPServer(mode: .readThenClose)
        defer { server.stop() }

        let result = TCPProbe.probeHTTP(port: server.port, connectTimeout: 1.0, responseTimeout: 1.0)
        XCTAssertEqual(result, .remoteUnreachable)
    }

    func testProbeHTTPReturnsTimedOutWhenConnectionHangsSilently() throws {
        let server = try MockTCPServer(mode: .holdOpen)
        defer { server.stop() }

        let start = Date()
        let result = TCPProbe.probeHTTP(port: server.port, connectTimeout: 1.0, responseTimeout: 0.25)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result, .timedOut)
        XCTAssertGreaterThanOrEqual(elapsed, 0.2)
        XCTAssertLessThan(elapsed, 0.8)
    }

    func testProbeHTTPStopsEarlyWhenCancelled() throws {
        let server = try MockTCPServer(mode: .holdOpen)
        defer { server.stop() }

        let flagLock = NSLock()
        var cancelled = false
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) {
            flagLock.lock()
            cancelled = true
            flagLock.unlock()
        }

        let start = Date()
        let result = TCPProbe.probeHTTP(port: server.port, connectTimeout: 1.0, responseTimeout: 2.0) {
            flagLock.lock()
            defer { flagLock.unlock() }
            return cancelled
        }
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result, .localClosed)
        XCTAssertLessThan(elapsed, 0.5)
    }
}
