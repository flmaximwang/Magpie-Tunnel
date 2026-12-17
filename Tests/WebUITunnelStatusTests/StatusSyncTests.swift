import AppKit
import XCTest
@testable import WebUITunnelCore
@testable import WebUITunnelStatus

private struct NoopDaemonSystem: DaemonSystem {
    func recordedPID(lockFilePath: String) -> Int32? { nil }
    func legacyPID(lockDirectory: String) -> Int32? { nil }
    func isAlive(_ pid: Int32) -> Bool { false }
    func terminate(_ pid: Int32, grace: TimeInterval) -> Bool { true }
    func spawn(executable: String,
               logPath: String,
               arguments: [String],
               environment: [String: String]) -> Int32? { nil }
}

final class StatusSyncTests: XCTestCase {
    private var workDir: String!
    private var activeWatchers: [StatusDirectoryWatcher] = []
    private var activeDelegates: [AppDelegate] = []
    private var savedMainMenu: NSMenu?

    override func setUpWithError() throws {
        _ = NSApplication.shared
        savedMainMenu = NSApp.mainMenu
        workDir = NSTemporaryDirectory() + "magpie-status-sync-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for watcher in activeWatchers {
            watcher.stop()
        }
        activeWatchers.removeAll()

        for delegate in activeDelegates {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
            }
        }
        activeDelegates.removeAll()
        NSApp.mainMenu = savedMainMenu

        try? FileManager.default.removeItem(atPath: workDir)
    }

    private func makePaths(statusDir: String? = nil) -> TunnelPaths {
        TunnelPaths(configPath: workDir + "/targets.conf",
                    statusDirectory: statusDir ?? (workDir + "/status"),
                    logDirectory: workDir + "/logs",
                    lockDirectory: workDir + "/lock",
                    sshBinary: "/usr/bin/ssh")
    }

    private func writeConfig(_ lines: [String]) throws {
        let text = lines.joined(separator: "\n") + "\n"
        try text.write(toFile: workDir + "/targets.conf", atomically: true, encoding: .utf8)
    }

    private func makeNoopDelegate(paths: TunnelPaths, refreshInterval: TimeInterval = 60) -> AppDelegate {
        let daemon = DaemonController(paths: paths,
                                      system: NoopDaemonSystem(),
                                      locateExecutable: { nil })
        let delegate = AppDelegate(viewModel: StatusViewModel(paths: paths),
                                   refreshInterval: refreshInterval,
                                   daemon: daemon)
        activeDelegates.append(delegate)
        return delegate
    }

    private func waitUntil(timeout: TimeInterval = 2.0,
                           description: String,
                           condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "Timed out waiting for: \(description)")
    }

    // MARK: - StatusDirectoryWatcher

    func testWatcherFiresOnStatusStoreWrite() throws {
        let paths = makePaths()
        let store = try StatusStore(directory: paths.statusDirectory)
        let fired = expectation(description: "status watcher notified on write")
        fired.assertForOverFulfill = false

        let watcher = StatusDirectoryWatcher(directory: paths.statusDirectory, debounceInterval: 0.05) {
            fired.fulfill()
        }
        activeWatchers.append(watcher)
        XCTAssertTrue(watcher.start())

        store.write(name: "alpha", record: .up(port: 3430))
        wait(for: [fired], timeout: 1.5)
    }

    func testWatcherCoalescesBurstWritesAndSeesAllRecords() throws {
        let paths = makePaths()
        let store = try StatusStore(directory: paths.statusDirectory)
        var callbackCount = 0
        var latestRecords: [String: StatusRecord] = [:]

        let watcher = StatusDirectoryWatcher(directory: paths.statusDirectory, debounceInterval: 0.1) {
            callbackCount += 1
            latestRecords = store.readAll()
        }
        activeWatchers.append(watcher)
        XCTAssertTrue(watcher.start())

        for i in 1...8 {
            store.write(name: "tunnel-\(i)", record: .up(port: 3400 + i))
        }

        waitUntil(timeout: 1.5, description: "all 8 status records coalesced") {
            latestRecords.count == 8 && latestRecords.values.allSatisfy(\.isUp)
        }
        XCTAssertGreaterThanOrEqual(callbackCount, 1)
        XCTAssertLessThan(callbackCount, 8, "高频状态写入应合并为更少的 UI 刷新")
    }

    func testWatcherCreatesMissingDirectoryAndDetectsWrites() throws {
        let missingDir = workDir + "/nested/status"
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingDir))
        let fired = expectation(description: "watcher detects write after auto-creating directory")
        fired.assertForOverFulfill = false

        let watcher = StatusDirectoryWatcher(directory: missingDir, debounceInterval: 0.05) {
            fired.fulfill()
        }
        activeWatchers.append(watcher)
        XCTAssertTrue(watcher.start())
        XCTAssertTrue(FileManager.default.fileExists(atPath: missingDir))

        let store = try StatusStore(directory: missingDir)
        store.write(name: "alpha", record: .up(port: 3430))
        wait(for: [fired], timeout: 1.5)
    }

    func testWatcherStopSuppressesCallbacks() throws {
        let paths = makePaths()
        let store = try StatusStore(directory: paths.statusDirectory)
        var callbackCount = 0

        let watcher = StatusDirectoryWatcher(directory: paths.statusDirectory, debounceInterval: 0.05) {
            callbackCount += 1
        }
        activeWatchers.append(watcher)
        XCTAssertTrue(watcher.start())
        watcher.stop()

        store.write(name: "alpha", record: .up(port: 3430))
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        XCTAssertEqual(callbackCount, 0)
    }

    // MARK: - Panel ↔ Status Item sync

    func testPanelRefreshPublishesStateSnapshotsAcrossTransitions() throws {
        let paths = makePaths()
        let store = try StatusStore(directory: paths.statusDirectory)
        try writeConfig(["alpha|3430|user@host|443|"])
        store.write(name: "alpha", record: .down(reason: "初始未连接"))

        let vc = PanelViewController(
            viewModel: StatusViewModel(paths: paths),
            actions: PanelActions(openTunnel: { _ in },
                                  copyTunnel: { _ in },
                                  openSettings: {},
                                  addTunnel: {},
                                  fixConfiguration: {},
                                  restartTunnels: {},
                                  quit: {})
        )
        vc.loadViewIfNeeded()

        var reported: [PanelState] = []
        vc.onStateRefreshed = { reported.append($0) }

        let first = try XCTUnwrap(vc.refresh())
        XCTAssertEqual(first.iconState, .degraded)
        XCTAssertEqual(reported.last?.iconState, .degraded)

        store.write(name: "alpha", record: .up(port: 3430))
        let second = try XCTUnwrap(vc.refresh())
        XCTAssertEqual(second.iconState, .healthy)
        XCTAssertEqual(reported.last?.iconState, .healthy)
        XCTAssertEqual(reported.count, 2)
    }

    func testPanelRefreshSynchronizesAppDelegateStatusItemWithoutWaitingForTimer() throws {
        let paths = makePaths()
        let store = try StatusStore(directory: paths.statusDirectory)
        try writeConfig([
            "alpha|3430|user@host|443|",
            "beta|3431|user@host|444|",
        ])
        store.write(name: "alpha", record: .down(reason: "守护退出"))
        store.write(name: "beta", record: .down(reason: "守护退出"))

        let delegate = makeNoopDelegate(paths: paths, refreshInterval: 60)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        XCTAssertEqual(delegate.lastIconState, .degraded)
        XCTAssertTrue(delegate.statusItem?.button?.image === MenuIcon.image(for: .degraded))

        store.write(name: "alpha", record: .up(port: 3430))
        store.write(name: "beta", record: .up(port: 3431))

        let vc = PanelViewController(
            viewModel: StatusViewModel(paths: paths),
            actions: PanelActions(openTunnel: { _ in },
                                  copyTunnel: { _ in },
                                  openSettings: {},
                                  addTunnel: {},
                                  fixConfiguration: {},
                                  restartTunnels: {},
                                  quit: {})
        )
        vc.onStateRefreshed = { [weak delegate] state in
            delegate?.applyStatusItem(for: state)
        }
        vc.loadViewIfNeeded()
        vc.refresh()

        XCTAssertEqual(delegate.lastIconState, .healthy)
        XCTAssertTrue(delegate.statusItem?.button?.image === MenuIcon.image(for: .healthy))
        XCTAssertEqual(delegate.statusItem?.button?.accessibilityLabel(), "WebUI-Tunnel：全部隧道已连接")
    }

    func testAppDelegateWatcherUpdatesStatusItemAutomaticallyWhenAllTunnelsComeUp() throws {
        let paths = makePaths()
        let store = try StatusStore(directory: paths.statusDirectory)
        let targets = (1...8).map { "tunnel-\($0)|\(3430 + $0)|user@host|\(443 + $0)|" }
        try writeConfig(targets)
        for i in 1...8 {
            store.write(name: "tunnel-\(i)", record: .down(reason: "守护退出"))
        }

        let delegate = makeNoopDelegate(paths: paths, refreshInterval: 60)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        XCTAssertEqual(delegate.lastIconState, .degraded)
        XCTAssertTrue(delegate.statusItem?.button?.image === MenuIcon.image(for: .degraded))

        for i in 1...8 {
            store.write(name: "tunnel-\(i)", record: .up(port: 3430 + i))
        }

        waitUntil(timeout: 2.0, description: "AppDelegate updates status item via StatusDirectoryWatcher") {
            delegate.lastIconState == .healthy
                && delegate.statusItem?.button?.image === MenuIcon.image(for: .healthy)
        }
        XCTAssertEqual(delegate.statusItem?.button?.accessibilityLabel(), "WebUI-Tunnel：全部隧道已连接")
    }

    func testApplyStatusItemRepairsMismatchedButtonImageEvenWhenIconStateMatches() throws {
        let paths = makePaths()
        let store = try StatusStore(directory: paths.statusDirectory)
        try writeConfig(["alpha|3430|user@host|443|"])
        store.write(name: "alpha", record: .up(port: 3430))

        let delegate = makeNoopDelegate(paths: paths, refreshInterval: 60)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        XCTAssertEqual(delegate.lastIconState, .healthy)

        let healthyState = StatusViewModel(paths: paths).refresh()
        XCTAssertEqual(healthyState.iconState, .healthy)

        delegate.statusItem?.button?.image = MenuIcon.image(for: .degraded)
        XCTAssertFalse(delegate.statusItem?.button?.image === MenuIcon.image(for: .healthy))

        delegate.applyStatusItem(for: healthyState)
        XCTAssertEqual(delegate.lastIconState, .healthy)
        XCTAssertTrue(delegate.statusItem?.button?.image === MenuIcon.image(for: .healthy),
                      "即使 lastIconState 未变化，button.image 与目标图标不一致时也必须纠偏")
    }

    func testAppDelegateWatcherFlipsToDegradedOnTargetDownAndRecoversOnUp() throws {
        let paths = makePaths()
        let store = try StatusStore(directory: paths.statusDirectory)
        try writeConfig([
            "magpie|3430|user@host|3430|",
            "mihomo|9091|user@host|9090|||background",
        ])
        store.write(name: "magpie", record: .up(port: 3430))
        store.write(name: "mihomo", record: .up(port: 9091))

        let delegate = makeNoopDelegate(paths: paths, refreshInterval: 60)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        XCTAssertEqual(delegate.lastIconState, .healthy)
        XCTAssertTrue(delegate.statusItem?.button?.image === MenuIcon.image(for: .healthy))

        store.write(name: "mihomo", record: .targetDown(remotePort: 9090))
        waitUntil(timeout: 2.0, description: "target_down flips status item to degraded") {
            delegate.lastIconState == .degraded
                && delegate.statusItem?.button?.image === MenuIcon.image(for: .degraded)
        }
        XCTAssertEqual(delegate.statusItem?.button?.accessibilityLabel(),
                       "WebUI-Tunnel：1 条已连接，1 条目标未监听")

        store.write(name: "mihomo", record: .up(port: 9091))
        waitUntil(timeout: 2.0, description: "up flips status item back to healthy") {
            delegate.lastIconState == .healthy
                && delegate.statusItem?.button?.image === MenuIcon.image(for: .healthy)
        }
        XCTAssertEqual(delegate.statusItem?.button?.accessibilityLabel(),
                       "WebUI-Tunnel：全部隧道已连接")
    }

    func testApplicationDidFinishLaunchingInstallsMainMenuWithPasteShortcut() throws {
        let paths = makePaths()
        try writeConfig(["magpie|3430|user@host|3430|"])
        NSApp.mainMenu = nil

        let delegate = makeNoopDelegate(paths: paths, refreshInterval: 60)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        let mainMenu = try XCTUnwrap(NSApp.mainMenu)
        let pasteItem = mainMenu.items
            .compactMap(\.submenu)
            .flatMap(\.items)
            .first { $0.action == #selector(NSText.paste(_:)) }
        XCTAssertNotNil(pasteItem)
        XCTAssertEqual(pasteItem?.keyEquivalent, "v")
        XCTAssertEqual(pasteItem?.keyEquivalentModifierMask, .command)
    }
}
