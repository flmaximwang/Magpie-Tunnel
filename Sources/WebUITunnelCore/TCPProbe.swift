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
