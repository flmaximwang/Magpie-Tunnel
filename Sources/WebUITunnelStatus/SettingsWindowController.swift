import AppKit
import WebUITunnelCore

/// The three pages of the unified settings window, in toolbar order.
enum SettingsTab: String, CaseIterable, Equatable {
    case general
    case tunnels
    case logs

    var title: String {
        switch self {
        case .general:
            return "通用"
        case .tunnels:
            return "隧道配置"
        case .logs:
            return "隧道日志"
        }
    }

    var symbolName: String {
        switch self {
        case .general:
            return "gearshape"
        case .tunnels:
            return "network"
        case .logs:
            return "doc.text"
        }
    }

    var toolbarItemIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("settings.\(rawValue)")
    }

    init?(toolbarItemIdentifier: NSToolbarItem.Identifier) {
        guard let tab = Self.allCases.first(where: { $0.toolbarItemIdentifier == toolbarItemIdentifier }) else {
            return nil
        }
        self = tab
    }
}

/// The view that hosts the currently selected tab's view controller.
///
/// It also owns the settings window's keyboard shortcuts: the toolbar items
/// cover the mouse, and ⌘1 / ⌘2 / ⌘3 (plus ⌘W) work from anywhere in the
/// content area without stealing text-editing shortcuts from the form fields.
final class SettingsContentHostView: NSView {
    var onSelectTab: ((SettingsTab) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
              let characters = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch characters {
        case "1":
            onSelectTab?(.general)
            return true
        case "2":
            onSelectTab?(.tunnels)
            return true
        case "3":
            onSelectTab?(.logs)
            return true
        case "w":
            window?.performClose(nil)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}

/// The unified settings window: 通用 / 隧道配置 / 隧道日志 in one place.
///
/// The three tabs are the reusable view controllers built for the standalone
/// windows; this controller only hosts them, owns the toolbar, and coordinates
/// the tab-specific lifecycle (draft commit on leave, log polling only while
/// the logs tab is on screen).
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let generalTab: GeneralSettingsViewController
    let tunnelsTab: ConfigTabViewController
    let logsTab: LogTabViewController
    private(set) var selectedTab: SettingsTab = .general
    private var isWindowOpen = false
    private let contentHostView = SettingsContentHostView()
    private let hostViewController = NSViewController()
    private var activeChildController: NSViewController?
    private var didBecomeActiveObserver: NSObjectProtocol?
    /// Toolbar items the delegate has already created, kept so the tunnels
    /// item's unsaved dot can be updated even before AppKit materializes the
    /// toolbar on screen.
    private var toolbarItems: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    init(paths: TunnelPaths,
         daemon: DaemonController,
         launchAtLogin: LaunchAtLoginController = LaunchAtLoginController(),
         onSaved: @escaping () -> Void) {
        self.generalTab = GeneralSettingsViewController(controller: launchAtLogin)
        self.tunnelsTab = ConfigTabViewController(paths: paths, daemon: daemon, onSaved: onSaved)
        self.logsTab = LogTabViewController(paths: paths)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "设置 — \(PanelState.appDisplayName)"
        window.minSize = NSSize(width: 660, height: 440)
        window.toolbarStyle = .preference
        super.init(window: window)

        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("WebUITunnelSettingsToolbar"))
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.delegate = self
        window.toolbar = toolbar

        window.delegate = self
        hostViewController.view = contentHostView
        window.contentView = contentHostView
        window.contentViewController = hostViewController
        contentHostView.onSelectTab = { [weak self] tab in
            self?.selectTab(tab)
        }
        tunnelsTab.onUnsavedChangesChanged = { [weak self] dirty in
            self?.updateTunnelsToolbarLabel(hasUnsavedChanges: dirty)
        }

        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isWindowOpen, self.selectedTab == .general else { return }
            self.generalTab.refresh()
        }

        // Land on the general page; the log tab must not start polling until it
        // is actually shown.
        selectTab(.general)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let observer = didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - toolbar delegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tab = SettingsTab(toolbarItemIdentifier: itemIdentifier) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = toolbarLabel(for: tab)
        item.paletteLabel = tab.title
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(toolbarItemSelected(_:))
        toolbarItems[itemIdentifier] = item
        return item
    }

    private func toolbarLabel(for tab: SettingsTab) -> String {
        if tab == .tunnels && tunnelsTab.hasUnsavedChanges {
            return "隧道配置 •"
        }
        return tab.title
    }

    private func updateTunnelsToolbarLabel(hasUnsavedChanges: Bool) {
        let label = hasUnsavedChanges ? "隧道配置 •" : SettingsTab.tunnels.title
        let identifier = SettingsTab.tunnels.toolbarItemIdentifier
        if let item = toolbarItems[identifier] {
            item.label = label
        }
        for item in window?.toolbar?.items ?? [] where item.itemIdentifier == identifier {
            item.label = label
        }
    }

    @objc private func toolbarItemSelected(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab(toolbarItemIdentifier: sender.itemIdentifier) else { return }
        selectTab(tab)
    }

    // MARK: - tab selection

    func selectTab(_ tab: SettingsTab, logTunnel: String? = nil) {
        if selectedTab == .tunnels && tab != .tunnels {
            tunnelsTab.commitPendingEdits()
        }
        if selectedTab == .logs && tab != .logs {
            logsTab.deactivate()
        }

        let controller: NSViewController
        switch tab {
        case .general:
            controller = generalTab
        case .tunnels:
            controller = tunnelsTab
        case .logs:
            controller = logsTab
        }

        if activeChildController !== controller {
            if let activeChildController {
                activeChildController.view.removeFromSuperview()
                activeChildController.removeFromParent()
            }
            controller.ensureViewLoaded()
            hostViewController.addChild(controller)
            let childView = controller.view
            childView.translatesAutoresizingMaskIntoConstraints = false
            contentHostView.addSubview(childView)
            NSLayoutConstraint.activate([
                childView.leadingAnchor.constraint(equalTo: contentHostView.leadingAnchor),
                childView.trailingAnchor.constraint(equalTo: contentHostView.trailingAnchor),
                childView.topAnchor.constraint(equalTo: contentHostView.topAnchor),
                childView.bottomAnchor.constraint(equalTo: contentHostView.bottomAnchor),
            ])
            activeChildController = controller
        }

        selectedTab = tab
        window?.toolbar?.selectedItemIdentifier = tab.toolbarItemIdentifier

        if tab == .general {
            generalTab.refresh()
        }
        if tab == .logs && (isWindowOpen || window?.isVisible == true) {
            logsTab.activate(selecting: logTunnel)
        }
    }

    // MARK: - presentation

    func present(tab: SettingsTab = .general,
                 startWithNewTunnel: Bool = false,
                 logTunnel: String? = nil) {
        guard let window else { return }

        if ConfigWindowController.needsPresentationReconciliation(isVisible: window.isVisible,
                                                                  isMiniaturized: window.isMiniaturized) {
            tunnelsTab.reconcileForPresentation()
            updateTunnelsToolbarLabel(hasUnsavedChanges: tunnelsTab.hasUnsavedChanges)
        }

        isWindowOpen = true
        selectTab(tab, logTunnel: logTunnel)

        showWindow(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)

        if tab == .tunnels && startWithNewTunnel {
            tunnelsTab.startNewTunnel()
        }
    }

    // MARK: - quit & close support

    var hasUnsavedChanges: Bool { tunnelsTab.hasUnsavedChanges }

    func saveForQuit() -> String? {
        let error = tunnelsTab.saveForQuit()
        updateTunnelsToolbarLabel(hasUnsavedChanges: tunnelsTab.hasUnsavedChanges)
        return error
    }

    func discardDraftForQuit() {
        tunnelsTab.discardDraftForQuit()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if tunnelsTab.hasUnsavedChanges {
            selectTab(.tunnels)
            return tunnelsTab.confirmCloseIfNeeded()
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        isWindowOpen = false
        logsTab.deactivate()
        NotificationCenter.default.post(name: .configWindowClosed, object: self)
    }
}
