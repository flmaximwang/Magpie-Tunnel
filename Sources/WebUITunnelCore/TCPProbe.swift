import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Outcome of an end-to-end tunnel probe (`TCPProbe.probeTunnel`).
public enum TunnelProbeResult: Equatable {
    /// Local port is not accepting TCP connections yet (or probe was cancelled).
    case localClosed
    /// Local port accepted TCP and stayed open (or sent data) past `settleTimeout`.
    case reachable
    /// Local `ssh -L` port accepted TCP, then closed/errored right away — typical
    /// when `ssh` could not open the remote forward (`SSH_MSG_CHANNEL_OPEN_FAILURE`).
    case remoteUnreachable
}

/// Outcome of an active end-to-end HTTP probe (`TCPProbe.probeHTTP`).
public enum HTTPProbeResult: Equatable {
    /// Local port is not accepting TCP connections yet (or probe was cancelled).
    case localClosed
    /// Remote endpoint replied with an HTTP status line (`HTTP/...`).
    case httpResponsive
    /// Remote endpoint replied with non-HTTP bytes (e.g. SSH/Redis/raw banner).
    case nonHTTPResponsive
    /// Local `ssh -L` port accepted TCP, then closed/errored with no response bytes
    /// (typical when the remote target service is not listening).
    case remoteUnreachable
    /// Local port accepted TCP and stayed open, but sent no bytes within `responseTimeout`
    /// (typical of a stalled/blackholed forward channel or a silent non-HTTP TCP service).
    case timedOut
}

/// TCP loopback probe used to decide whether an `ssh -L` forward is ready —
/// the Swift equivalent of the legacy bash `probe()` / `/dev/tcp` check.
public enum TCPProbe {
    /// Returns true when a TCP connection to `host:port` succeeds within `timeout`.
    public static func canConnect(host: String = "127.0.0.1", port: Int, timeout: TimeInterval = 1.0) -> Bool {
        guard let sock = openConnectedSocket(host: host, port: port, connectTimeout: timeout, shouldCancel: nil) else {
            return false
        }
        close(sock)
        return true
    }

    /// Probes an `ssh -L` forwarded port end-to-end: after TCP connect succeeds,
    /// watches the socket for `settleTimeout` to detect an immediate EOF/RST from
    /// `ssh` when the remote target service is not listening.
    public static func probeTunnel(host: String = "127.0.0.1",
                                   port: Int,
                                   connectTimeout: TimeInterval = 1.0,
                                   settleTimeout: TimeInterval = 0.8,
                                   shouldCancel: (() -> Bool)? = nil) -> TunnelProbeResult {
        guard let sock = openConnectedSocket(host: host,
                                             port: port,
                                             connectTimeout: connectTimeout,
                                             shouldCancel: shouldCancel) else {
            return .localClosed
        }
        defer { close(sock) }

        guard settleTimeout > 0 else { return .reachable }

        let settleDeadline = ProcessInfo.processInfo.systemUptime + settleTimeout
        while true {
            if shouldCancel?() == true { return .localClosed }
            let remaining = settleDeadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { break }

            let sliceMs = min(50, max(1, Int32(ceil(remaining * 1000))))
            var pfd = pollfd(fd: sock, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            let ready = poll(&pfd, 1, sliceMs)
            if ready < 0 {
                if errno == EINTR { continue }
                return .remoteUnreachable
            }
            if ready == 0 {
                continue
            }
            if (pfd.revents & Int16(POLLERR | POLLNVAL)) != 0 {
                return .remoteUnreachable
            }

            var byte: UInt8 = 0
            let n = recv(sock, &byte, 1, MSG_PEEK)
            if n > 0 {
                return .reachable
            }
            if n == 0 {
                return .remoteUnreachable
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                if (pfd.revents & Int16(POLLHUP)) != 0 {
                    return .remoteUnreachable
                }
                continue
            }
            return .remoteUnreachable
        }

        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(sock, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
            return .remoteUnreachable
        }
        return .reachable
    }

    /// Probes an `ssh -L` forwarded port end-to-end with a lightweight HTTP `HEAD /`
    /// request. Distinguishes responsive HTTP targets, non-HTTP banner/reply targets,
    /// immediate remote-unreachable EOF/RST, and silent/stalled forwarding channels.
    public static func probeHTTP(host: String = "127.0.0.1",
                                 port: Int,
                                 connectTimeout: TimeInterval = 1.0,
                                 responseTimeout: TimeInterval = 3.0,
                                 shouldCancel: (() -> Bool)? = nil) -> HTTPProbeResult {
        guard let sock = openConnectedSocket(host: host,
                                             port: port,
                                             connectTimeout: connectTimeout,
                                             shouldCancel: shouldCancel) else {
            return .localClosed
        }
        defer { close(sock) }

        #if canImport(Darwin)
        var noSigPipe: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        #endif

        let deadline = ProcessInfo.processInfo.systemUptime + max(0.05, responseTimeout)
        let request = Data("HEAD / HTTP/1.0\r\nHost: \(host):\(port)\r\nConnection: close\r\n\r\n".utf8)
        let sentAll = sendAll(sock: sock, data: request, deadline: deadline, shouldCancel: shouldCancel)
        switch sentAll {
        case .sent:
            break
        case .cancelled:
            return .localClosed
        case .closed:
            return .remoteUnreachable
        case .timedOut:
            return .timedOut
        }

        var prefix = [UInt8]()
        prefix.reserveCapacity(8)
        var scratch = [UInt8](repeating: 0, count: 16)
        let httpPrefix: [UInt8] = Array("HTTP/".utf8)

        while true {
            if shouldCancel?() == true { return .localClosed }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                return prefix.isEmpty ? .timedOut : .nonHTTPResponsive
            }

            let sliceMs = min(50, max(1, Int32(ceil(remaining * 1000))))
            var pfd = pollfd(fd: sock, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            let ready = poll(&pfd, 1, sliceMs)
            if ready < 0 {
                if errno == EINTR { continue }
                return prefix.isEmpty ? .remoteUnreachable : .nonHTTPResponsive
            }
            if ready == 0 {
                continue
            }
            if (pfd.revents & Int16(POLLERR | POLLNVAL)) != 0 {
                return prefix.isEmpty ? .remoteUnreachable : .nonHTTPResponsive
            }

            let n = recv(sock, &scratch, scratch.count, 0)
            if n > 0 {
                let needed = httpPrefix.count - prefix.count
                if needed > 0 {
                    prefix.append(contentsOf: scratch.prefix(min(Int(n), needed)))
                }
                if prefix.count >= httpPrefix.count {
                    return prefix.starts(with: httpPrefix) ? .httpResponsive : .nonHTTPResponsive
                }
                // Wait briefly for the remaining bytes of the status line, or
                // classify immediately if the first byte already cannot be "HTTP/".
                if !httpPrefix.starts(with: prefix) {
                    return .nonHTTPResponsive
                }
                continue
            }
            if n == 0 {
                if prefix.isEmpty { return .remoteUnreachable }
                return prefix.starts(with: httpPrefix) ? .httpResponsive : .nonHTTPResponsive
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                if (pfd.revents & Int16(POLLHUP)) != 0 {
                    if prefix.isEmpty { return .remoteUnreachable }
                    return prefix.starts(with: httpPrefix) ? .httpResponsive : .nonHTTPResponsive
                }
                continue
            }
            return prefix.isEmpty ? .remoteUnreachable : .nonHTTPResponsive
        }
    }

    private enum SendAllResult {
        case sent
        case closed
        case timedOut
        case cancelled
    }

    private static func sendAll(sock: Int32,
                                data: Data,
                                deadline: TimeInterval,
                                shouldCancel: (() -> Bool)?) -> SendAllResult {
        var offset = 0
        let total = data.count
        while offset < total {
            if shouldCancel?() == true { return .cancelled }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { return .timedOut }

            let sliceMs = min(50, max(1, Int32(ceil(remaining * 1000))))
            var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&pfd, 1, sliceMs)
            if ready < 0 {
                if errno == EINTR { continue }
                return .closed
            }
            if ready == 0 { continue }
            if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                return .closed
            }

            let written = data.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                let ptr = base.advanced(by: offset)
                #if canImport(Glibc)
                return send(sock, ptr, total - offset, Int32(MSG_NOSIGNAL))
                #else
                return send(sock, ptr, total - offset, 0)
                #endif
            }
            if written > 0 {
                offset += written
                continue
            }
            if written == 0 { return .closed }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { continue }
            return .closed
        }
        return .sent
    }

    private static func openConnectedSocket(host: String,
                                            port: Int,
                                            connectTimeout: TimeInterval,
                                            shouldCancel: (() -> Bool)?) -> Int32? {
        guard port > 0, port <= 65535 else { return nil }
        if shouldCancel?() == true { return nil }

        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return nil }

        let flags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            close(sock)
            return nil
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if connectResult != 0 {
            guard errno == EINPROGRESS else {
                close(sock)
                return nil
            }
            let connectDeadline = ProcessInfo.processInfo.systemUptime + max(0, connectTimeout)
            while true {
                if shouldCancel?() == true {
                    close(sock)
                    return nil
                }
                let remaining = connectDeadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 {
                    close(sock)
                    return nil
                }
                let sliceMs = min(50, max(1, Int32(ceil(remaining * 1000))))
                var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&pfd, 1, sliceMs)
                if ready < 0 {
                    if errno == EINTR { continue }
                    close(sock)
                    return nil
                }
                if ready > 0 { break }
            }
        }

        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(sock, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
            close(sock)
            return nil
        }
        return sock
    }
}
