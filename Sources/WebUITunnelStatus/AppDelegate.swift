import AppKit
import WebUITunnelCore

/// Menu bar wiring for the status app. All content decisions live in
/// `PanelStateBuilder`/`StatusViewModel`; this layer renders the status item,
/// owns the panel popover and the unified `SettingsWindowController`, and runs
/// the app + daemon lifecycle.
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private(set) var statusItem: NSStatusItem?
    private let viewModel: StatusViewModel
    private let refreshInterval: TimeInterval
    private var refreshTimer: Timer?
    private var statusWatcher: StatusDirectoryWatcher?
    private var wakeObserver: NSObjectProtocol?
    private let daemon: DaemonController
    private(set) var lastIconState: MenuIconState?
    private var popover: NSPopover?
    private var panel: PanelViewController?
    private var popoverEventMonitors: [Any] = []
    private var isExplicitPopoverClose = false

    private var settingsWindow: SettingsWindowController?

    init(viewModel: StatusViewModel, refreshInterval: TimeInterval, daemon: DaemonController) {
        self.viewModel = viewModel
        self.refreshInterval = refreshInterval
        self.daemon = daemon
        super.init()
    }

    deinit {
        stopStatusObservations()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppMainMenu.install(on: NSApp)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.image = MenuIcon.image(for: .degraded)
            button.setAccessibilityLabel(PanelState.appDisplayName)
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseUp])
        }

        refreshStatusUI()

        let watcher = StatusDirectoryWatcher(directory: viewModel.paths.statusDirectory) { [weak self] in
            self?.refreshStatusUI()
        }
        watcher.start()
        statusWatcher = watcher

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshStatusUI()
        }

        let timer = Timer(timeInterval: refreshInterval, target: self,
                          selector: #selector(tick(_:)), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer

        // The app is the sole owner of the daemon and every tunnel: opening it
        // starts the tunnels from the saved configuration.
        daemon.startIfNeeded()
    }

    /// Closing the last window must not quit the app; the menu bar stays.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Quitting stops the daemon (which stops every ssh child). The confirmation
    /// happens in `confirmQuitDecision`; this is the path AppKit takes for a
    /// system-initiated quit (logout, `osascript quit`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch terminationState {
        case .readyToTerminate:
            return .terminateNow
        case .stoppingDaemon:
            pendingSystemTerminationReply = true
            return .terminateLater
        case .idle:
            // System-initiated quit still deserves the same "tunnels will disconnect"
            // confirmation, and the same chance to save a pending draft.
            guard confirmQuitDecision() else { return .terminateCancel }
            pendingSystemTerminationReply = true
            beginGracefulTermination()
            return .terminateLater
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        stopStatusObservations()
        removePopoverEventMonitors()
        // Belt and braces: the daemon also watches this PID, but a clean quit
        // must leave nothing behind if termination skipped the async path.
        if terminationState != .readyToTerminate {
            daemon.stopSynchronously()
        }
    }

    private func stopStatusObservations() {
        statusWatcher?.stop()
        statusWatcher = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    // MARK: - status item + panel

    @objc private func tick(_ sender: Any?) {
        refreshStatusUI()
    }

    @discardableResult
    func refreshStatusUI() -> PanelState {
        let state = viewModel.refresh()
        applyStatusItem(for: state)
        if let popover, popover.isShown {
            panel?.apply(state)
        }
        return state
    }

    func applyStatusItem(for state: PanelState) {
        let icon = MenuIcon.image(for: state.iconState)
        if lastIconState != state.iconState || statusItem?.button?.image !== icon {
            lastIconState = state.iconState
            statusItem?.button?.image = icon
            statusItem?.button?.needsDisplay = true
        }
        statusItem?.button?.setAccessibilityLabel(state.iconAccessibilityLabel)
    }

    @objc private func togglePanel(_ sender: Any?) {
        if let popover, popover.isShown {
            closePopoverExplicitly()
            return
        }
        guard let button = statusItem?.button else { return }
        let controller = PanelViewController(viewModel: viewModel, actions: panelActions())
        controller.onStateRefreshed = { [weak self] state in
            self?.applyStatusItem(for: state)
        }
        let popover = NSPopover()
        // We dismiss on clicks outside the popover ourselves (see below). The
        // transient mode alone does not fire while this LSUIElement app is
        // inactive, so clicking the desktop or another app would leave the
        // panel open until the status item was clicked a second time.
        popover.behavior = .applicationDefined
        popover.delegate = self
        popover.contentViewController = controller
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        let popoverWindow = controller.view.window
        popoverWindow?.makeKey()
        popoverWindow?.makeFirstResponder(nil)
        self.popover = popover
        self.panel = controller
        installPopoverEventMonitors(for: popover, button: button)
    }

    // MARK: - popover dismissal

    private func closePopoverExplicitly() {
        guard let popover, popover.isShown else { return }
        isExplicitPopoverClose = true
        defer { isExplicitPopoverClose = false }
        popover.performClose(nil)
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        PopoverDismissalPolicy.shouldAllowPopoverClose(isExplicitlyRequested: isExplicitPopoverClose)
    }

    private func installPopoverEventMonitors(for popover: NSPopover, button: NSStatusBarButton) {
        removePopoverEventMonitors()
        let popoverWindow = popover.contentViewController?.view.window
        let statusWindow = button.window
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        // Clicks inside this app: ignore the popover itself and the status
        // item's own button (that click is handled by togglePanel). Any other
        // window in the app counts as outside.
        if let local = NSEvent.addLocalMonitorForEvents(matching: mouseEvents, handler: { [weak self] event in
            let isInside = (event.window === popoverWindow || event.window === statusWindow)
            if PopoverDismissalPolicy.localMouseDecision(isPopoverOrStatusWindow: isInside) == .closePopover {
                self?.closePopoverExplicitly()
            }
            return event
        }) {
            popoverEventMonitors.append(local)
        }

        // Clicks delivered to any other app (desktop, Finder, another menu bar
        // item, another window). Global mouse monitors do not need accessibility
        // permission and are removed when the popover closes.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents, handler: { [weak self] _ in
            DispatchQueue.main.async { self?.closePopoverExplicitly() }
        }) {
            popoverEventMonitors.append(global)
        }

        if let key = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            let isPopoverTarget = (event.window === popoverWindow || event.window === statusWindow || (event.window == nil && NSApp.keyWindow == nil))
            switch PopoverDismissalPolicy.keyDecision(keyCode: event.keyCode,
                                                      modifierFlags: event.modifierFlags,
                                                      isPopoverOrStatusWindow: isPopoverTarget) {
            case .closePopover:
                self?.closePopoverExplicitly()
                return nil
            case .consumeWithoutClosing:
                return nil
            case .passThrough:
                return event
            }
        }) {
            popoverEventMonitors.append(key)
        }
    }

    private func removePopoverEventMonitors() {
        for monitor in popoverEventMonitors {
            NSEvent.removeMonitor(monitor)
        }
        popoverEventMonitors.removeAll()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        removePopoverEventMonitors()
        popover = nil
        panel = nil
    }

    private func panelActions() -> PanelActions {
        PanelActions(
            openTunnel: { url in
                guard let target = URL(string: url) else { return }
                NSWorkspace.shared.open(target)
            },
            copyTunnel: { url in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
            },
            openSettings: { [weak self] in self?.showSettingsWindow(tab: .general) },
            addTunnel: { [weak self] in self?.showSettingsWindow(tab: .tunnels, startWithNewTunnel: true) },
            fixConfiguration: { [weak self] in self?.showSettingsWindow(tab: .tunnels) },
            restartTunnels: { [weak self] in self?.confirmRestartTunnels() },
            quit: { [weak self] in self?.confirmQuit() }
        )
    }

    // MARK: - confirmation dialogs

    private func confirmRestartTunnels() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "重启全部隧道？"
        alert.informativeText = "现有连接会短暂中断，随后自动恢复。"
        alert.addButton(withTitle: "重启")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            daemon.restart { [weak self] in
                self?.refreshStatusUI()
            }
            refreshStatusUI()
        }
    }

    enum TerminationState: Equatable {
        case idle
        case stoppingDaemon
        case readyToTerminate
    }

    private(set) var terminationState: TerminationState = .idle
    private var pendingSystemTerminationReply = false

    private func confirmQuit() {
        guard terminationState == .idle else { return }
        guard confirmQuitDecision() else { return }
        beginGracefulTermination()
    }

    /// The quit dialog. States plainly that every tunnel will disconnect, and
    /// offers to save a pending configuration draft in the same dialog.
    private func confirmQuitDecision() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "退出 \(PanelState.appDisplayName)？"
        alert.informativeText = "退出后守护进程和所有隧道连接都会结束。"

        let hasDraft = settingsWindow?.hasUnsavedChanges == true
        if hasDraft {
            alert.informativeText += "隧道的配置改动还没有保存。"
            alert.addButton(withTitle: "保存并退出")
            alert.addButton(withTitle: "放弃更改并退出")
            alert.addButton(withTitle: "取消")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                if let failure = settingsWindow?.saveForQuit() {
                    presentError("无法保存配置", failure)
                    return false
                }
                settingsWindow?.discardDraftForQuit()
            case .alertSecondButtonReturn:
                settingsWindow?.discardDraftForQuit()
            default:
                return false
            }
        } else {
            alert.addButton(withTitle: "退出")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        return true
    }

    private func beginGracefulTermination() {
        guard terminationState == .idle else { return }
        terminationState = .stoppingDaemon

        // Dismiss all visible UI immediately so quitting feels instantaneous
        // while the daemon tears down ssh children in the background.
        refreshTimer?.invalidate()
        refreshTimer = nil
        stopStatusObservations()
        closePopoverExplicitly()
        removePopoverEventMonitors()
        settingsWindow?.close()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }

        daemon.stop(grace: 5) { [weak self] _ in
            guard let self else { return }
            self.terminationState = .readyToTerminate
            if self.pendingSystemTerminationReply {
                self.pendingSystemTerminationReply = false
                NSApp.reply(toApplicationShouldTerminate: true)
            } else {
                NSApp.terminate(nil)
            }
        }
    }

    private func presentError(_ headline: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = headline
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: - windows

    private func preferredSettingsScreen() -> NSScreen? {
        popover?.contentViewController?.view.window?.screen ?? NSApp.keyWindow?.screen
    }

    private func showSettingsWindow(tab: SettingsTab, startWithNewTunnel: Bool = false, logTunnel: String? = nil) {
        let preferredScreen = preferredSettingsScreen()
        closePopoverExplicitly()
        let window: SettingsWindowController
        if let existing = settingsWindow {
            window = existing
        } else {
            window = SettingsWindowController(paths: viewModel.paths,
                                              daemon: daemon,
                                              onSaved: { [weak self] in
                self?.refreshStatusUI()
            })
            settingsWindow = window
        }
        window.present(tab: tab,
                       startWithNewTunnel: startWithNewTunnel,
                       logTunnel: logTunnel,
                       preferredScreen: preferredScreen)
        NSApp.activate(ignoringOtherApps: true)
    }
}
