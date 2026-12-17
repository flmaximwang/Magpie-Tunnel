import AppKit
import XCTest
@testable import WebUITunnelCore
@testable import WebUITunnelStatus

private final class FakeLaunchAtLoginBackend: LaunchAtLoginBackend {
    var status: LaunchAtLoginStatus

    init(status: LaunchAtLoginStatus = .disabled) {
        self.status = status
    }

    func currentStatus() -> LaunchAtLoginStatus { status }

    func register() throws {
        status = .enabled
    }

    func unregister() throws {
        status = .disabled
    }

    func openSystemSettings() {}
}

/// Headless AppKit tests for the unified settings window: window chrome and
/// toolbar, tab switching, draft preservation across tabs, the log polling
/// lifecycle, presentation entry points, general-tab refresh, and the ⌘1/2/3
/// shortcuts.
final class SettingsWindowControllerTests: XCTestCase {
    private var workDir: String!
    private var controllers: [SettingsWindowController] = []

    override func setUpWithError() throws {
        _ = NSApplication.shared
        workDir = NSTemporaryDirectory() + "magpie-settings-window-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: workDir + "/logs", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: workDir + "/status", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for controller in controllers {
            controller.discardDraftForQuit()
            controller.window?.close()
        }
        controllers.removeAll()
        try? FileManager.default.removeItem(atPath: workDir)
    }

    private var configPath: String { workDir + "/targets.conf" }

    private func makePaths() -> TunnelPaths {
        TunnelPaths(configPath: configPath,
                    statusDirectory: workDir + "/status",
                    logDirectory: workDir + "/logs",
                    lockDirectory: workDir + "/lock",
                    sshBinary: "/usr/bin/ssh")
    }

    private func writeConfig(_ text: String) throws {
        try text.write(toFile: configPath, atomically: false, encoding: .utf8)
    }

    private func writeLog(_ text: String, to path: String) throws {
        try text.write(toFile: path, atomically: false, encoding: .utf8)
    }

    private func makeController(
        backend: FakeLaunchAtLoginBackend = FakeLaunchAtLoginBackend(),
        paths: TunnelPaths? = nil,
        onSaved: @escaping () -> Void = {}
    ) -> SettingsWindowController {
        let resolvedPaths = paths ?? makePaths()
        let controller = SettingsWindowController(
            paths: resolvedPaths,
            daemon: DaemonController(paths: resolvedPaths),
            launchAtLogin: LaunchAtLoginController(backend: backend),
            onSaved: onSaved
        )
        controllers.append(controller)
        return controller
    }

    // MARK: - view tree helpers

    private func allSubviews(of view: NSView) -> [NSView] {
        var result: [NSView] = [view]
        for subview in view.subviews {
            result += allSubviews(of: subview)
        }
        return result
    }

    private func firstTableView(in view: NSView) -> NSTableView? {
        allSubviews(of: view).compactMap { $0 as? NSTableView }.first
    }

    private func textField(in view: NSView, placeholder: String) -> NSTextField? {
        allSubviews(of: view)
            .compactMap { $0 as? NSTextField }
            .first { $0.placeholderString == placeholder }
    }

    private func toolbarItem(_ tab: SettingsTab,
                             in controller: SettingsWindowController,
                             toolbar: NSToolbar) throws -> NSToolbarItem {
        try XCTUnwrap(controller.toolbar(toolbar,
                                         itemForItemIdentifier: tab.toolbarItemIdentifier,
                                         willBeInsertedIntoToolbar: true))
    }

    // MARK: - window chrome & toolbar

    func testSettingsTabMetadata() {
        XCTAssertEqual(SettingsTab.allCases, [.general, .tunnels, .logs])
        XCTAssertEqual(SettingsTab.allCases.map(\.title), ["通用", "隧道配置", "隧道日志"])
        XCTAssertEqual(SettingsTab.allCases.map(\.symbolName), ["gearshape", "network", "doc.text"])
        XCTAssertEqual(SettingsTab.general.toolbarItemIdentifier,
                       NSToolbarItem.Identifier("settings.general"))
        XCTAssertEqual(SettingsTab.tunnels.toolbarItemIdentifier,
                       NSToolbarItem.Identifier("settings.tunnels"))
        XCTAssertEqual(SettingsTab.logs.toolbarItemIdentifier,
                       NSToolbarItem.Identifier("settings.logs"))
        XCTAssertEqual(SettingsTab(toolbarItemIdentifier: SettingsTab.tunnels.toolbarItemIdentifier), .tunnels)
        XCTAssertNil(SettingsTab(toolbarItemIdentifier: NSToolbarItem.Identifier("settings.unknown")))
    }

    func testWindowTitleToolbarStyleAndSelectableItemsInOrder() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.title, "设置 — WebUI-Tunnel")
        XCTAssertEqual(window.toolbarStyle, .preference)

        let toolbar = try XCTUnwrap(window.toolbar)
        XCTAssertEqual(toolbar.identifier, "WebUITunnelSettingsToolbar")
        XCTAssertEqual(toolbar.displayMode, .iconAndLabel)
        XCTAssertFalse(toolbar.allowsUserCustomization)
        XCTAssertFalse(toolbar.autosavesConfiguration)
        XCTAssertTrue((toolbar.delegate as AnyObject?) === controller)

        let expected = SettingsTab.allCases.map(\.toolbarItemIdentifier)
        let selectable = controller.toolbarSelectableItemIdentifiers(toolbar)
        XCTAssertEqual(selectable, expected, "工具栏必须按 通用 / 隧道配置 / 隧道日志 的顺序提供三个可选标签")
        XCTAssertEqual(controller.toolbarDefaultItemIdentifiers(toolbar), expected)
        XCTAssertEqual(controller.toolbarAllowedItemIdentifiers(toolbar), expected)

        let items = try expected.map { identifier in
            try XCTUnwrap(controller.toolbar(toolbar,
                                             itemForItemIdentifier: identifier,
                                             willBeInsertedIntoToolbar: true))
        }
        XCTAssertEqual(items.map(\.itemIdentifier), expected)
        XCTAssertEqual(items.map(\.label), ["通用", "隧道配置", "隧道日志"])
        XCTAssertEqual(items.map(\.paletteLabel), ["通用", "隧道配置", "隧道日志"])
        XCTAssertTrue(items.allSatisfy { $0.image != nil })
        XCTAssertTrue(items.allSatisfy { $0.target === controller })
        XCTAssertTrue(items.allSatisfy { $0.action != nil })
    }

    // MARK: - tab switching

    func testSelectingTabsUpdatesSelectionToolbarAndSubview() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        let contentView = try XCTUnwrap(window.contentView)

        XCTAssertEqual(controller.selectedTab, .general)
        XCTAssertEqual(window.toolbar?.selectedItemIdentifier, SettingsTab.general.toolbarItemIdentifier)
        XCTAssertEqual(contentView.subviews.count, 1)
        XCTAssertTrue(contentView.subviews.first === controller.generalTab.view)
        XCTAssertNotNil(controller.generalTab.parent)

        controller.selectTab(.tunnels)
        XCTAssertEqual(controller.selectedTab, .tunnels)
        XCTAssertEqual(window.toolbar?.selectedItemIdentifier, SettingsTab.tunnels.toolbarItemIdentifier)
        XCTAssertEqual(contentView.subviews.count, 1)
        XCTAssertTrue(contentView.subviews.first === controller.tunnelsTab.view)
        XCTAssertNil(controller.generalTab.parent)
        XCTAssertNotNil(controller.tunnelsTab.parent)

        controller.selectTab(.logs)
        XCTAssertEqual(controller.selectedTab, .logs)
        XCTAssertEqual(window.toolbar?.selectedItemIdentifier, SettingsTab.logs.toolbarItemIdentifier)
        XCTAssertEqual(contentView.subviews.count, 1)
        XCTAssertTrue(contentView.subviews.first === controller.logsTab.view)
        XCTAssertNil(controller.tunnelsTab.parent)
        XCTAssertNotNil(controller.logsTab.parent)

        controller.selectTab(.general)
        XCTAssertEqual(controller.selectedTab, .general)
        XCTAssertEqual(window.toolbar?.selectedItemIdentifier, SettingsTab.general.toolbarItemIdentifier)
        XCTAssertEqual(contentView.subviews.count, 1)
        XCTAssertTrue(contentView.subviews.first === controller.generalTab.view)
        XCTAssertNil(controller.logsTab.parent)
    }

    func testToolbarItemActionSelectsItsTab() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let item = try toolbarItem(.tunnels, in: controller, toolbar: toolbar)
        let action = try XCTUnwrap(item.action)
        let target = try XCTUnwrap(item.target)

        XCTAssertTrue(NSApp.sendAction(action, to: target, from: item))
        XCTAssertEqual(controller.selectedTab, .tunnels)
        XCTAssertEqual(window.toolbar?.selectedItemIdentifier, SettingsTab.tunnels.toolbarItemIdentifier)
    }

    // MARK: - unsaved draft preservation

    func testUnsavedDraftSurvivesTabSwitchesAndUpdatesToolbarLabel() throws {
        try writeConfig("alpha|3430|user@host-a|443|\n")
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let tunnelsItem = try toolbarItem(.tunnels, in: controller, toolbar: toolbar)
        XCTAssertEqual(tunnelsItem.label, "隧道配置")
        XCTAssertFalse(controller.hasUnsavedChanges)

        controller.selectTab(.tunnels)
        controller.tunnelsTab.startNewTunnel()
        XCTAssertTrue(controller.tunnelsTab.hasUnsavedChanges)
        XCTAssertTrue(controller.hasUnsavedChanges)
        XCTAssertEqual(tunnelsItem.label, "隧道配置 •", "新增草稿行后工具栏标签应带未保存圆点")

        controller.selectTab(.general)
        XCTAssertEqual(controller.selectedTab, .general)
        XCTAssertTrue(controller.tunnelsTab.hasUnsavedChanges, "离开隧道配置页不得丢弃草稿")
        XCTAssertEqual(tunnelsItem.label, "隧道配置 •")

        controller.selectTab(.logs)
        XCTAssertTrue(controller.tunnelsTab.hasUnsavedChanges, "经过日志页不得丢弃草稿")
        XCTAssertEqual(tunnelsItem.label, "隧道配置 •")

        controller.selectTab(.tunnels)
        XCTAssertTrue(controller.tunnelsTab.hasUnsavedChanges, "切回隧道配置页后草稿应仍然存在")
        XCTAssertEqual(tunnelsItem.label, "隧道配置 •")

        controller.discardDraftForQuit()
        XCTAssertFalse(controller.tunnelsTab.hasUnsavedChanges)
        XCTAssertEqual(tunnelsItem.label, "隧道配置", "放弃草稿后工具栏标签应恢复")
    }

    func testSaveForQuitRestoresTunnelToolbarLabel() throws {
        try writeConfig("alpha|3430|user@host-a|443|\n")
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let tunnelsItem = try toolbarItem(.tunnels, in: controller, toolbar: toolbar)

        controller.selectTab(.tunnels)
        let nameField = try XCTUnwrap(textField(in: controller.tunnelsTab.view,
                                                placeholder: "例如 TC2C4G2026"))
        nameField.stringValue = "renamed"
        controller.tunnelsTab.commitPendingEdits()
        XCTAssertTrue(controller.hasUnsavedChanges)
        XCTAssertEqual(tunnelsItem.label, "隧道配置 •")

        let error = controller.saveForQuit()
        XCTAssertNil(error)
        XCTAssertFalse(controller.hasUnsavedChanges)
        XCTAssertEqual(tunnelsItem.label, "隧道配置", "保存后工具栏标签应去掉未保存圆点")
        let saved = try String(contentsOfFile: configPath, encoding: .utf8)
        XCTAssertTrue(saved.contains("renamed"), "保存应写入编辑后的隧道名称")
    }

    // MARK: - log polling lifecycle

    func testLogPollingLifecycleFollowsPresentationAndClose() throws {
        let paths = makePaths()
        try writeLog("first line\n", to: paths.mainLogPath)
        let controller = makeController(paths: paths)
        let window = try XCTUnwrap(controller.window)

        XCTAssertFalse(controller.logsTab.isTicking, "窗口未展示时不应轮询日志")

        controller.selectTab(.logs)
        XCTAssertEqual(controller.selectedTab, .logs)
        XCTAssertFalse(controller.logsTab.isTicking, "窗口未打开时切到日志页不应启动轮询")

        controller.present(tab: .logs)
        XCTAssertEqual(controller.selectedTab, .logs)
        XCTAssertTrue(controller.logsTab.isTicking, "present 日志页后应开始轮询")

        controller.selectTab(.general)
        XCTAssertFalse(controller.logsTab.isTicking, "切到通用页应停止轮询")

        controller.selectTab(.tunnels)
        XCTAssertFalse(controller.logsTab.isTicking)

        controller.selectTab(.logs)
        XCTAssertTrue(controller.logsTab.isTicking, "窗口打开时切回日志页应重新开始轮询")

        controller.selectTab(.tunnels)
        XCTAssertFalse(controller.logsTab.isTicking, "切到隧道配置页应停止轮询")

        controller.selectTab(.logs)
        XCTAssertTrue(controller.logsTab.isTicking)

        let closed = expectation(forNotification: .configWindowClosed, object: controller, handler: nil)
        window.close()
        wait(for: [closed], timeout: 1)
        XCTAssertFalse(controller.logsTab.isTicking, "关闭窗口后应停止轮询")
    }

    // MARK: - presentation entry points

    func testPresentTunnelsWithNewTunnelStartsDraftRow() throws {
        try writeConfig("alpha|3430|user@host-a|443|\n")
        let controller = makeController()

        controller.present(tab: .tunnels, startWithNewTunnel: true)

        XCTAssertEqual(controller.selectedTab, .tunnels)
        XCTAssertTrue(controller.hasUnsavedChanges)
        let table = try XCTUnwrap(firstTableView(in: controller.tunnelsTab.view))
        XCTAssertEqual(table.numberOfRows, 2, "startWithNewTunnel 应在列表末尾新增一条草稿行")
        XCTAssertEqual(controller.tunnelsTab.currentForm().name, "", "新草稿行应被选中并进入表单")
    }

    func testPresentGeneralShowsWindowOnGeneralTab() throws {
        let controller = makeController()
        controller.present()
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(controller.selectedTab, .general)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(controller.logsTab.isTicking)
        XCTAssertTrue(controller.windowShouldClose(window), "无未保存改动时窗口应可直接关闭")
    }

    // MARK: - general tab refresh

    func testGeneralTabRefreshesWhenReturningToGeneral() throws {
        let backend = FakeLaunchAtLoginBackend(status: .disabled)
        let controller = makeController(backend: backend)
        let toggle = try XCTUnwrap(controller.generalTab.launchAtLoginSwitch)
        XCTAssertEqual(toggle.state, .off)

        backend.status = .enabled
        controller.selectTab(.tunnels)
        XCTAssertEqual(toggle.state, .off, "离开通用页时不必刷新")

        controller.selectTab(.general)
        XCTAssertEqual(toggle.state, .on, "切回通用页时应刷新开机自动启动状态")

        backend.status = .requiresApproval
        controller.selectTab(.tunnels)
        controller.selectTab(.general)
        XCTAssertEqual(toggle.state, .on)
        XCTAssertFalse(controller.generalTab.statusLabel.isHidden,
                       "切回通用页时应显示需要系统批准登录项的提示")
    }

    // MARK: - keyboard shortcuts

    private func keyEvent(_ character: String,
                          modifiers: NSEvent.ModifierFlags = .command,
                          window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown,
                                       location: .zero,
                                       modifierFlags: modifiers,
                                       timestamp: 0,
                                       windowNumber: window.windowNumber,
                                       context: nil,
                                       characters: character,
                                       charactersIgnoringModifiers: character,
                                       isARepeat: false,
                                       keyCode: 0))
    }

    func testCommandNumberShortcutsSwitchTabs() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        let contentView = try XCTUnwrap(window.contentView)
        XCTAssertTrue(contentView is SettingsContentHostView,
                      "window.contentView 必须是处理快捷键的 SettingsContentHostView")
        XCTAssertEqual(controller.selectedTab, .general)

        XCTAssertTrue(contentView.performKeyEquivalent(with: try keyEvent("2", window: window)))
        XCTAssertEqual(controller.selectedTab, .tunnels)

        XCTAssertTrue(contentView.performKeyEquivalent(with: try keyEvent("3", window: window)))
        XCTAssertEqual(controller.selectedTab, .logs)

        XCTAssertTrue(contentView.performKeyEquivalent(with: try keyEvent("1", window: window)))
        XCTAssertEqual(controller.selectedTab, .general)
    }
}
