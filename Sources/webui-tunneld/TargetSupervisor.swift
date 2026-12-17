import Foundation
import WebUITunnelCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Runs the connect-probe-reconnect loop for one target on a dedicated
/// thread. Writes status transitions through the shared StatusStore and
/// mirrors the legacy bash daemon's log messages.
final class TargetSupervisor {
    let target: TargetConfig

    private let sshBinary: String
    private let paths: TunnelPaths
    private let statusStore: StatusStore
    private let mainLog: RotatingFileLogger
    private let pollInterval: TimeInterval
    private let healthCheckInterval: TimeInterval
    private let probeSettleTimeout: TimeInterval

    private let stateLock = NSLock()
    private var stoppedFlag = false
    private var currentChild: SSHProcess?
    private var workThread: Thread?

    private let finishedSemaphore = DispatchSemaphore(value: 0)
    static let reconnectBackoffBase: TimeInterval = 5
    static let reconnectBackoffMax: TimeInterval = 60
    static let uptimeResetsBackoff: TimeInterval = 60
    static let targetDownRetryInterval: TimeInterval = 5.0

    var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stoppedFlag
    }

    init(target: TargetConfig,
         sshBinary: String,
         paths: TunnelPaths,
         statusStore: StatusStore,
         mainLog: RotatingFileLogger,
         pollInterval: TimeInterval,
         healthCheckInterval: TimeInterval = 10,
         probeSettleTimeout: TimeInterval = 0.8) {
        self.target = target
        self.sshBinary = sshBinary
        self.paths = paths
        self.statusStore = statusStore
        self.mainLog = mainLog
        self.pollInterval = pollInterval
        self.healthCheckInterval = healthCheckInterval
        self.probeSettleTimeout = probeSettleTimeout
    }

    func start() {
        let thread = Thread { [weak self] in
            self?.runLoop()
            self?.finishedSemaphore.signal()
        }
        thread.name = "webui-supervisor-\(target.name)"
        workThread = thread
        thread.start()
    }

    /// Phase 1 (non-blocking): mark stopped and immediately send SIGTERM to the
    /// ssh process group so multiple supervisors can tear down in parallel.
    func beginStop() {
        stateLock.lock()
        stoppedFlag = true
        let child = currentChild
        stateLock.unlock()
        child?.signalGroup(SIGTERM)
    }

    /// Phase 2: wait for the supervisor thread to reap its child and exit,
    /// escalating to SIGKILL if `grace` expires.
    func waitUntilStopped(grace: TimeInterval = 1.0) {
        if finishedSemaphore.wait(timeout: .now() + grace) == .timedOut {
            stateLock.lock()
            let child = currentChild
            stateLock.unlock()
            child?.signalGroup(SIGKILL)
            _ = finishedSemaphore.wait(timeout: .now() + 2.0)
        }
    }

    /// Signal the loop to stop, kill the running child, wait for the thread.
    func stop() {
        beginStop()
        waitUntilStopped()
    }

    // MARK: - loop

    private func runLoop() {
        var backoff = TargetSupervisor.reconnectBackoffBase
        var lastUpAt: Date?

        while !isStopped {
            // Rotate the per-target log if it grew past the legacy threshold.
            let logPath = paths.targetLogPath(name: target.name)
            let targetLog = try? RotatingFileLogger(filePath: logPath)
            targetLog?.rotateIfNeeded()
            let logFD = open(logPath, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            guard logFD >= 0 else {
                mainLog.log("[\(target.name)] 无法打开日志文件: \(logPath)")
                statusStore.write(name: target.name, record: .down(reason: "日志打开失败"))
                if !interruptibleSleep(5) { return }
                continue
            }
            defer { close(logFD) }

            stateLock.lock()
            guard !stoppedFlag else {
                stateLock.unlock()
                return
            }
            guard let child = SSHProcess(sshBinary: sshBinary, target: target, logFD: logFD) else {
                stateLock.unlock()
                mainLog.log("[\(target.name)] ssh 启动失败 (spawn)")
                statusStore.write(name: target.name, record: .down(reason: "ssh 启动失败"))
                if !interruptibleSleep(backoff) { return }
                backoff = min(backoff * 2, TargetSupervisor.reconnectBackoffMax)
                continue
            }
            currentChild = child
            stateLock.unlock()

            mainLog.log("[\(target.name)] 连接 \(target.sshTarget) (本机 127.0.0.1:\(target.localPort) -> 远端 127.0.0.1:\(target.remotePort))")
            // An ssh child now exists and the port is being probed: this is the
            // only interval the UI is allowed to call "连接中".
            statusStore.write(name: target.name, record: .connecting())

            // Probe the local port for up to 60 poll intervals (legacy: 60 × 0.5s),
            // distinguishing remote-target-down (immediate EOF) from full reachability.
            enum EstablishedState {
                case up
                case targetDown
            }

            var establishedState: EstablishedState?
            for _ in 0..<60 {
                if isStopped { break }
                if child.tryWait() != nil { break } // child already died
                let probe = TCPProbe.probeTunnel(port: target.localPort,
                                                 connectTimeout: 1.0,
                                                 settleTimeout: probeSettleTimeout,
                                                 shouldCancel: { [weak self] in self?.isStopped ?? true })
                if isStopped { break }
                if child.tryWait() != nil { break }
                switch probe {
                case .reachable:
                    establishedState = .up
                case .remoteUnreachable:
                    establishedState = .targetDown
                case .localClosed:
                    break
                }
                if establishedState != nil { break }
                if !interruptibleSleep(pollInterval) { break }
            }

            if isStopped {
                child.signalGroup(SIGTERM)
                _ = child.wait()
                break
            }

            let rc: Int32
            if var currentState = establishedState {
                lastUpAt = Date()
                backoff = TargetSupervisor.reconnectBackoffBase

                switch currentState {
                case .up:
                    statusStore.write(name: target.name, record: .up(port: target.localPort))
                    mainLog.log("[\(target.name)] 隧道就绪 127.0.0.1:\(target.localPort)")
                case .targetDown:
                    statusStore.write(name: target.name, record: .targetDown(remotePort: target.remotePort))
                    mainLog.log("[\(target.name)] 隧道已建立，远端目标 127.0.0.1:\(target.remotePort) 未监听")
                }

                // Periodically check whether the remote target service is listening while
                // keeping the SSH tunnel open for automatic recovery.
                var exitCode: Int32?
                while !isStopped {
                    let interval = (currentState == .targetDown)
                        ? min(healthCheckInterval, TargetSupervisor.targetDownRetryInterval)
                        : healthCheckInterval
                    if let code = sleepUntilStoppedOrChildExits(interval, child: child) {
                        exitCode = code
                        break
                    }
                    if isStopped { break }

                    let probe = TCPProbe.probeTunnel(port: target.localPort,
                                                     connectTimeout: 1.0,
                                                     settleTimeout: probeSettleTimeout,
                                                     shouldCancel: { [weak self] in self?.isStopped ?? true })
                    if isStopped { break }
                    if let code = child.tryWait() {
                        exitCode = code
                        break
                    }

                    switch probe {
                    case .reachable:
                        if currentState != .up {
                            currentState = .up
                            statusStore.write(name: target.name, record: .up(port: target.localPort))
                            mainLog.log("[\(target.name)] 远端目标已恢复监听 127.0.0.1:\(target.remotePort)")
                        }
                    case .remoteUnreachable:
                        if currentState != .targetDown {
                            if let code = sleepUntilStoppedOrChildExits(0.3, child: child) {
                                exitCode = code
                                break
                            }
                            if isStopped { break }
                            let confirm = TCPProbe.probeTunnel(port: target.localPort,
                                                               connectTimeout: 1.0,
                                                               settleTimeout: probeSettleTimeout,
                                                               shouldCancel: { [weak self] in self?.isStopped ?? true })
                            if isStopped { break }
                            if let code = child.tryWait() {
                                exitCode = code
                                break
                            }
                            if confirm == .remoteUnreachable {
                                currentState = .targetDown
                                statusStore.write(name: target.name, record: .targetDown(remotePort: target.remotePort))
                                mainLog.log("[\(target.name)] 远端目标 127.0.0.1:\(target.remotePort) 未监听")
                            }
                        }
                    case .localClosed:
                        // While the child is still alive, treat transient local closures as
                        // non-fatal and let the next check or child exit resolve it.
                        break
                    }
                    if exitCode != nil { break }
                }

                if isStopped {
                    child.signalGroup(SIGTERM)
                    _ = child.wait()
                    break
                }
                rc = exitCode ?? child.wait()
            } else {
                let reason = child.isRunning ? "端口未就绪" : "ssh 启动失败"
                statusStore.write(name: target.name, record: .down(reason: reason))
                mainLog.log("[\(target.name)] \(reason)")

                // Block until the ssh child exits (stop() kills it to unblock us).
                rc = child.wait()
            }

            if isStopped { break }

            statusStore.write(name: target.name, record: .down(reason: "ssh 断开 rc=\(rc)"))
            mainLog.log("[\(target.name)] ssh 断开 (rc=\(rc))，\(Int(backoff)) 秒后重连")

            // Stayed up long enough → reset the backoff ladder, else grow it.
            let uptime = lastUpAt.map { Date().timeIntervalSince($0) } ?? 0
            if uptime >= TargetSupervisor.uptimeResetsBackoff {
                backoff = TargetSupervisor.reconnectBackoffBase
            }
            if !interruptibleSleep(backoff) { return }
            backoff = min(backoff * 2, TargetSupervisor.reconnectBackoffMax)
        }
    }

    /// Sleep that wakes early when stopped. Returns false if we should exit.
    private func interruptibleSleep(_ seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if isStopped { return false }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return !isStopped
    }

    /// Sleep until `seconds` elapse, `isStopped` flips, or `child` exits.
    /// Returns the child's exit code immediately if it exits during the wait.
    private func sleepUntilStoppedOrChildExits(_ seconds: TimeInterval, child: SSHProcess) -> Int32? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if isStopped { return nil }
            if let code = child.tryWait() { return code }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if isStopped { return nil }
        return child.tryWait()
    }
}
