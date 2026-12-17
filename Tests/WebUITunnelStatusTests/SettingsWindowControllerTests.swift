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
    private var savedMainMenu: NSMenu?

    override func setUpWithError() throws {
        _ = NSApplication.shared
        savedMainMenu = NSApp.mainMenu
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
        NSApp.mainMenu = savedMainMenu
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
        screenEnvironment: SettingsScreenEnvironment = .live,
        onSaved: @escaping () -> Void = {}
    ) -> SettingsWindowController {
        let resolvedPaths = paths ?? makePaths()
        let controller = SettingsWindowController(
            paths: resolvedPaths,
            daemon: DaemonController(paths: resolvedPaths),
            launchAtLogin: LaunchAtLoginController(backend: backend),
            onSaved: onSaved,
            screenEnvironment: screenEnvironment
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

    // MARK: - window placement (pure rules)

    func testPlacementFirstOpenCentersOnPreferredScreenIncludingPositiveAndNegativeOffsets() {
        let primary = SettingsScreenGeometry(
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 48, width: 1440, height: 827)
        )
        let rightMonitor = SettingsScreenGeometry(
            frame: NSRect(x: 1440, y: 0, width: 2560, height: 1440),
            visibleFrame: NSRect(x: 1440, y: 0, width: 2560, height: 1415)
        )
        let leftMonitor = SettingsScreenGeometry(
            frame: NSRect(x: -1920, y: 0, width: 1920, height: 1080),
            visibleFrame: NSRect(x: -1920, y: 0, width: 1920, height: 1055)
        )
        let currentFrame = NSRect(x: 0, y: 0, width: 760, height: 550)
        let minSize = NSSize(width: 660, height: 440)

        let rightFrame = SettingsWindowPlacement.targetFrame(
            isVisible: false,
            isMiniaturized: false,
            currentFrame: currentFrame,
            minSize: minSize,
            savedFrame: nil,
            preferredScreen: rightMonitor,
            mainScreen: primary,
            mouseLocation: NSPoint(x: 100, y: 100),
            screens: [primary, rightMonitor, leftMonitor]
        )
        XCTAssertEqual(rightFrame, NSRect(x: 2340, y: 432, width: 760, height: 550))

        let leftFrame = SettingsWindowPlacement.targetFrame(
            isVisible: false,
            isMiniaturized: false,
            currentFrame: currentFrame,
            minSize: minSize,
            savedFrame: nil,
            preferredScreen: leftMonitor,
            mainScreen: primary,
            mouseLocation: NSPoint(x: 100, y: 100),
            screens: [primary, rightMonitor, leftMonitor]
        )
        XCTAssertEqual(leftFrame, NSRect(x: -1340, y: 252, width: 760, height: 550))
    }

    func testPlacementFocusedScreenResolutionPriority() {
        let primary = SettingsScreenGeometry(
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let secondary = SettingsScreenGeometry(
            frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080),
            visibleFrame: NSRect(x: 1440, y: 0, width: 1920, height: 1055)
        )
        let screens = [primary, secondary]

        XCTAssertEqual(
            SettingsWindowPlacement.focusedScreen(
                preferred: secondary,
                main: primary,
                mouseLocation: NSPoint(x: 50, y: 50),
                screens: screens
            ),
            secondary,
            "显式传入的 preferred 屏幕应优先于 main 和鼠标位置"
        )
        XCTAssertEqual(
            SettingsWindowPlacement.focusedScreen(
                preferred: nil,
                main: primary,
                mouseLocation: NSPoint(x: 2000, y: 500),
                screens: screens
            ),
            primary,
            "无 preferred 时应优先使用 mainScreen"
        )
        XCTAssertEqual(
            SettingsWindowPlacement.focusedScreen(
                preferred: nil,
                main: nil,
                mouseLocation: NSPoint(x: 2000, y: 500),
                screens: screens
            ),
            secondary,
            "preferred 与 main 均为空时应按鼠标所在屏幕定位"
        )
        XCTAssertEqual(
            SettingsWindowPlacement.focusedScreen(
                preferred: nil,
                main: nil,
                mouseLocation: NSPoint(x: 9999, y: 9999),
                screens: screens
            ),
            primary,
            "鼠标不在任何已知屏幕内时应回退到第一块屏幕"
        )
        XCTAssertNil(
            SettingsWindowPlacement.focusedScreen(
                preferred: nil,
                main: nil,
                mouseLocation: .zero,
                screens: []
            )
        )
        XCTAssertNil(
            SettingsWindowPlacement.targetFrame(
                isVisible: false,
                isMiniaturized: false,
                currentFrame: NSRect(x: 0, y: 0, width: 760, height: 520),
                minSize: NSSize(width: 660, height: 440),
                savedFrame: nil,
                preferredScreen: nil,
                mainScreen: nil,
                mouseLocation: .zero,
                screens: []
            )
        )
    }

    func testPlacementReopenPreservesReachableSavedFrameAcrossFocusedScreens() {
        let primary = SettingsScreenGeometry(
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 48, width: 1440, height: 827)
        )
        let secondary = SettingsScreenGeometry(
            frame: NSRect(x: 1440, y: 0, width: 2560, height: 1440),
            visibleFrame: NSRect(x: 1440, y: 0, width: 2560, height: 1415)
        )
        let savedFrame = NSRect(x: 1620, y: 310, width: 880, height: 610)

        let target = SettingsWindowPlacement.targetFrame(
            isVisible: false,
            isMiniaturized: false,
            currentFrame: NSRect(x: 0, y: 0, width: 760, height: 520),
            minSize: NSSize(width: 660, height: 440),
            savedFrame: savedFrame,
            preferredScreen: primary,
            mainScreen: primary,
            mouseLocation: NSPoint(x: 500, y: 500),
            screens: [primary, secondary]
        )

        XCTAssertEqual(target, savedFrame, "上次位置仍可达时，应保留后台运行期的位置与尺寸")
    }

    func testPlacementLeavesAlreadyVisibleWindowUntouched() {
        let primary = SettingsScreenGeometry(
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875)
        )

        XCTAssertNil(
            SettingsWindowPlacement.targetFrame(
                isVisible: true,
                isMiniaturized: false,
                currentFrame: NSRect(x: 200, y: 200, width: 760, height: 520),
                minSize: NSSize(width: 660, height: 440),
                savedFrame: nil,
                preferredScreen: primary,
                mainScreen: primary,
                mouseLocation: .zero,
                screens: [primary]
            ),
            "窗口已经可见时不应重新移动其位置"
        )

        XCTAssertNotNil(
            SettingsWindowPlacement.targetFrame(
                isVisible: true,
                isMiniaturized: true,
                currentFrame: NSRect(x: 200, y: 200, width: 760, height: 520),
                minSize: NSSize(width: 660, height: 440),
                savedFrame: nil,
                preferredScreen: primary,
                mainScreen: primary,
                mouseLocation: .zero,
                screens: [primary]
            ),
            "最小化窗口重新唤起时应参与位置决策"
        )
    }

    func testPlacementFallsBackToFocusedScreenCenterWhenSavedFrameUnreachable() {
        let primary = SettingsScreenGeometry(
            frame: NSRect(x: 0, y: 0, width: 1280, height: 800),
            visibleFrame: NSRect(x: 0, y: 25, width: 1280, height: 750)
        )
        let minSize = NSSize(width: 660, height: 440)

        // Secondary display disconnected: saved frame sits outside remaining screen,
        // and its size exceeds primary's visible height, so it clamps to visibleFrame.
        let disconnectedSaved = NSRect(x: 1800, y: 400, width: 900, height: 900)
        XCTAssertFalse(SettingsWindowPlacement.isFrameReachable(disconnectedSaved, on: [primary]))

        let recentered = SettingsWindowPlacement.targetFrame(
            isVisible: false,
            isMiniaturized: false,
            currentFrame: NSRect(x: 0, y: 0, width: 760, height: 520),
            minSize: minSize,
            savedFrame: disconnectedSaved,
            preferredScreen: primary,
            mainScreen: primary,
            mouseLocation: .zero,
            screens: [primary]
        )
        XCTAssertEqual(recentered, NSRect(x: 190, y: 25, width: 900, height: 750))

        // Unreachable cases: titlebar pushed below visibleFrame bottom, above screen top, or zero size.
        XCTAssertFalse(SettingsWindowPlacement.isFrameReachable(
            NSRect(x: 200, y: -490, width: 760, height: 520),
            on: [primary]
        ))
        XCTAssertFalse(SettingsWindowPlacement.isFrameReachable(
            NSRect(x: 200, y: 400, width: 760, height: 520),
            on: [primary]
        ))
        XCTAssertFalse(SettingsWindowPlacement.isFrameReachable(
            NSRect(x: 200, y: 200, width: 0, height: 520),
            on: [primary]
        ))
    }

    func testPlacementCenteredFrameOnSmallScreenClampsToMinSizeAndAnchorsTopEdge() {
        let smallVisible = NSRect(x: 100, y: 50, width: 500, height: 350)
        let frame = SettingsWindowPlacement.centeredFrame(
            size: NSSize(width: 760, height: 520),
            minSize: NSSize(width: 660, height: 440),
            in: smallVisible
        )
        XCTAssertEqual(frame, NSRect(x: 100, y: -40, width: 660, height: 440))
        XCTAssertEqual(frame.maxY, smallVisible.maxY)
    }

    // MARK: - window placement (AppKit integration)

    func testWindowDisablesCascadeAndReleaseWhenClosed() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        XCTAssertFalse(controller.shouldCascadeWindows)
        XCTAssertFalse(window.isReleasedWhenClosed)
        XCTAssertNil(controller.savedWindowFrame)
    }

    func testFirstPresentCentersWindowAndRecordsSavedFrame() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "当前测试环境没有可用屏幕")
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let geometry = SettingsScreenGeometry(screen: screen)
        let env = SettingsScreenEnvironment(
            mainScreen: { geometry },
            mouseLocation: { NSPoint(x: geometry.frame.midX, y: geometry.frame.midY) },
            screens: { [geometry] }
        )

        let controller = makeController(screenEnvironment: env)
        let window = try XCTUnwrap(controller.window)
        controller.present(preferredScreen: screen)

        XCTAssertTrue(window.isVisible)
        let visible = screen.visibleFrame
        let frame = window.frame
        XCTAssertGreaterThanOrEqual(frame.minX, visible.minX - 1)
        XCTAssertLessThanOrEqual(frame.maxX, visible.maxX + 1)
        if frame.width <= visible.width {
            XCTAssertEqual(frame.midX, visible.midX, accuracy: 2.0, "首次打开应水平居中于聚焦屏幕")
        }
        if frame.height <= visible.height {
            XCTAssertEqual(frame.midY, visible.midY, accuracy: 2.0, "首次打开应垂直居中于聚焦屏幕")
        }
        XCTAssertEqual(controller.savedWindowFrame, frame)
    }

    func testReopenPreservesMovedPositionInSessionAndNewControllerResetsToCenter() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "当前测试环境没有可用屏幕")
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let geometry = SettingsScreenGeometry(screen: screen)
        let env = SettingsScreenEnvironment(
            mainScreen: { geometry },
            mouseLocation: { NSPoint(x: geometry.frame.midX, y: geometry.frame.midY) },
            screens: { [geometry] }
        )

        let controller = makeController(screenEnvironment: env)
        let window = try XCTUnwrap(controller.window)
        controller.present(preferredScreen: screen)
        let initialFrame = window.frame

        let visible = screen.visibleFrame
        let movedOrigin = NSPoint(
            x: visible.minX + 24,
            y: visible.maxY - initialFrame.height - 24
        )
        window.setFrameOrigin(movedOrigin)
        let movedFrame = window.frame
        XCTAssertNotEqual(movedFrame.origin, initialFrame.origin)
        XCTAssertEqual(controller.savedWindowFrame, movedFrame, "窗口移动后应立即记录会话内位置")

        let closed = expectation(forNotification: .configWindowClosed, object: controller, handler: nil)
        window.close()
        wait(for: [closed], timeout: 1)
        XCTAssertEqual(controller.savedWindowFrame, movedFrame, "关闭窗口后仍应保留位置")

        controller.present(preferredScreen: screen)
        XCTAssertEqual(window.frame, movedFrame, "应用保持后台运行重新打开设置时应恢复上次位置")

        controller.present(tab: .tunnels, preferredScreen: screen)
        XCTAssertEqual(window.frame, movedFrame, "窗口已打开时切换标签不应移动位置")

        // Simulate a fresh launch after overall app quit.
        let freshController = makeController(screenEnvironment: env)
        let freshWindow = try XCTUnwrap(freshController.window)
        XCTAssertNil(freshController.savedWindowFrame)
        freshController.present(preferredScreen: screen)
        XCTAssertEqual(freshWindow.frame.origin.x, initialFrame.origin.x, accuracy: 2.0)
        XCTAssertEqual(freshWindow.frame.origin.y, initialFrame.origin.y, accuracy: 2.0)
    }

    // MARK: - standard main menu & Command+V paste

    private func allMenuItems(in menu: NSMenu) -> [NSMenuItem] {
        var result: [NSMenuItem] = []
        for item in menu.items {
            result.append(item)
            if let submenu = item.submenu {
                result.append(contentsOf: allMenuItems(in: submenu))
            }
        }
        return result
    }

    private func findMenuItem(in menu: NSMenu, action: Selector) -> NSMenuItem? {
        allMenuItems(in: menu).first { $0.action == action }
    }

    private func subviews<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        var result: [T] = []
        if let match = view as? T {
            result.append(match)
        }
        for child in view.subviews {
            result.append(contentsOf: subviews(of: type, in: child))
        }
        return result
    }

    private func withPreservedPasteboard(_ body: () throws -> Void) rethrows {
        let pasteboard = NSPasteboard.general
        let snapshot: [[(NSPasteboard.PasteboardType, Data)]] = pasteboard.pasteboardItems?.map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
        } ?? []
        defer {
            pasteboard.clearContents()
            if !snapshot.isEmpty {
                let restored: [NSPasteboardItem] = snapshot.map { pairs in
                    let item = NSPasteboardItem()
                    for (type, data) in pairs {
                        item.setData(data, forType: type)
                    }
                    return item
                }
                pasteboard.writeObjects(restored)
            }
        }
        try body()
    }

    private func triggerCommandV(in window: NSWindow, targetTextField field: NSTextField) throws {
        field.window?.layoutIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(field), "无法将输入框设为 firstResponder")
        let cmdV = try keyEvent("v", modifiers: .command, window: window)
        XCTAssertFalse(window.performKeyEquivalent(with: cmdV),
                       "设置窗口自身不应拦截 ⌘V，应交给主菜单编辑项处理")
        let mainMenu = try XCTUnwrap(NSApp.mainMenu, "设置窗口打开后应安装 mainMenu")
        if window.isKeyWindow {
            XCTAssertTrue(mainMenu.performKeyEquivalent(with: cmdV),
                          "有焦点窗口时 NSApp.mainMenu 应响应 ⌘V")
            return
        }
        let pasteItem = try XCTUnwrap(findMenuItem(in: mainMenu, action: #selector(NSText.paste(_:))))
        XCTAssertEqual(pasteItem.keyEquivalent, "v")
        XCTAssertEqual(pasteItem.keyEquivalentModifierMask, .command)
        let responder = try XCTUnwrap(window.firstResponder)
        XCTAssertTrue(responder.tryToPerform(pasteItem.action!, with: pasteItem),
                      "当前 firstResponder (\(type(of: responder))) 应支持 paste:")
    }

    func testAppMainMenuProvidesStandardEditAndWindowShortcuts() throws {
        let menu = AppMainMenu.build()
        let editSubmenu = try XCTUnwrap(menu.items.first { $0.submenu?.title == "编辑" }?.submenu)
        let windowSubmenu = try XCTUnwrap(menu.items.first { $0.submenu?.title == "窗口" }?.submenu)

        let expectedEdit: [(Selector, String, NSEvent.ModifierFlags)] = [
            (Selector(("undo:")), "z", [.command]),
            (Selector(("redo:")), "z", [.command, .shift]),
            (#selector(NSText.cut(_:)), "x", [.command]),
            (#selector(NSText.copy(_:)), "c", [.command]),
            (#selector(NSText.paste(_:)), "v", [.command]),
            (#selector(NSText.delete(_:)), "", []),
            (#selector(NSText.selectAll(_:)), "a", [.command]),
        ]
        for (selector, key, mask) in expectedEdit {
            let item = try XCTUnwrap(findMenuItem(in: editSubmenu, action: selector),
                                     "编辑菜单缺少 \(selector)")
            XCTAssertEqual(item.keyEquivalent, key)
            XCTAssertEqual(item.keyEquivalentModifierMask, mask)
            XCTAssertNil(item.target, "编辑菜单项应走响应链 (target == nil)")
        }

        let closeItem = try XCTUnwrap(findMenuItem(in: windowSubmenu, action: #selector(NSWindow.performClose(_:))))
        XCTAssertEqual(closeItem.keyEquivalent, "w")
        XCTAssertEqual(closeItem.keyEquivalentModifierMask, .command)
        XCTAssertNil(closeItem.target)

        let miniItem = try XCTUnwrap(findMenuItem(in: windowSubmenu, action: #selector(NSWindow.performMiniaturize(_:))))
        XCTAssertEqual(miniItem.keyEquivalent, "m")
        XCTAssertEqual(miniItem.keyEquivalentModifierMask, .command)
        XCTAssertNil(miniItem.target)

        let quitItem = try XCTUnwrap(findMenuItem(in: menu, action: #selector(NSApplication.terminate(_:))))
        XCTAssertEqual(quitItem.keyEquivalent, "q")
        XCTAssertEqual(quitItem.keyEquivalentModifierMask, .command)
        XCTAssertNil(quitItem.target)
    }

    func testSettingsContentHostViewPassesStandardEditShortcutsThroughToMainMenu() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        let contentView = try XCTUnwrap(window.contentView)

        for key in ["v", "c", "x", "a", "z"] {
            XCTAssertFalse(contentView.performKeyEquivalent(with: try keyEvent(key, modifiers: .command, window: window)),
                           "⌘\(key) 不应被 SettingsContentHostView 拦截")
        }
        XCTAssertFalse(contentView.performKeyEquivalent(with: try keyEvent("z", modifiers: [.command, .shift], window: window)),
                       "⇧⌘Z 不应被 SettingsContentHostView 拦截")
    }

    func testCommandVPastesIntoTunnelFormFieldsAndLogSearchField() throws {
        try withPreservedPasteboard {
            try writeConfig("alpha|3430|user@host|3430|old-key\n")
            NSApp.mainMenu = nil

            let controller = makeController()
            let window = try XCTUnwrap(controller.window)
            controller.present(tab: .tunnels)

            let mainMenu = try XCTUnwrap(NSApp.mainMenu)
            let pasteItem = try XCTUnwrap(findMenuItem(in: mainMenu, action: #selector(NSText.paste(_:))))
            XCTAssertEqual(pasteItem.keyEquivalent, "v")

            let tunnelView = controller.tunnelsTab.view
            let nameField = try XCTUnwrap(subviews(of: NSTextField.self, in: tunnelView).first {
                $0.isEditable && !($0 is NSSecureTextField) && $0.stringValue == "alpha"
            })
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString("-pasted", forType: .string)

            try triggerCommandV(in: window, targetTextField: nameField)
            XCTAssertTrue(nameField.stringValue.contains("-pasted"),
                          "名称输入框粘贴后应包含 -pasted，实际为：\(nameField.stringValue)")
            XCTAssertTrue(controller.hasUnsavedChanges, "粘贴修改表单后应触发未保存改动状态")

            let keyField = try XCTUnwrap(subviews(of: NSSecureTextField.self, in: tunnelView).first { $0.isEditable })
            pasteboard.clearContents()
            pasteboard.setString("new-secret-key", forType: .string)
            try triggerCommandV(in: window, targetTextField: keyField)
            XCTAssertTrue(keyField.stringValue.contains("new-secret-key"),
                          "密钥输入框粘贴后应包含 new-secret-key，实际为：\(keyField.stringValue)")

            controller.selectTab(.logs)
            let searchField = try XCTUnwrap(subviews(of: NSSearchField.self, in: controller.logsTab.view).first)
            pasteboard.clearContents()
            pasteboard.setString("Mihomo", forType: .string)
            try triggerCommandV(in: window, targetTextField: searchField)
            XCTAssertTrue(searchField.stringValue.contains("Mihomo"),
                          "日志搜索框粘贴后应包含 Mihomo，实际为：\(searchField.stringValue)")
        }
    }

    // MARK: - tunnels tab layout

    func testConfigTabFooterIsDockedToBottomAndListFillsAvailableHeight() throws {
        let lines = (1...6).map { "tunnel-\($0)|\(3430 + $0)|user@host|\(443 + $0)|" }.joined(separator: "\n") + "\n"
        try writeConfig(lines)

        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        controller.present(tab: .tunnels)
        window.setContentSize(NSSize(width: 760, height: 520))
        window.layoutIfNeeded()

        let tunnelView = controller.tunnelsTab.view
        let saveButton = try XCTUnwrap(subviews(of: NSButton.self, in: tunnelView).first { $0.title == "保存并应用" })
        let listScroll = try XCTUnwrap(subviews(of: NSScrollView.self, in: tunnelView).first { $0.documentView is NSTableView })

        let saveRectNormal = saveButton.convert(saveButton.bounds, to: tunnelView)
        XCTAssertLessThanOrEqual(saveRectNormal.minY, 24, "保存按钮应贴靠底栏，底部不应留白")
        let normalListHeight = listScroll.frame.height
        XCTAssertGreaterThanOrEqual(normalListHeight, 220)

        window.setContentSize(NSSize(width: 760, height: 680))
        window.layoutIfNeeded()

        let saveRectTall = saveButton.convert(saveButton.bounds, to: tunnelView)
        XCTAssertLessThanOrEqual(saveRectTall.minY, 24, "窗口拉高后保存按钮仍应贴靠底栏")
        XCTAssertGreaterThanOrEqual(listScroll.frame.height - normalListHeight, 120,
                                    "窗口增高时左侧隧道列表应随之伸展")
    }

    func testConfigTabBackgroundTunnelHasNoVerticalGapBetweenNameAndType() throws {
        try writeConfig("web|3430|user@host|3430|secret-key\nbg|9092|user@host|9090|||background\n")

        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        controller.present(tab: .tunnels)
        window.setContentSize(NSSize(width: 760, height: 520))
        window.layoutIfNeeded()

        let tunnelView = controller.tunnelsTab.view
        let tableView = try XCTUnwrap(subviews(of: NSTableView.self, in: tunnelView).first)
        tableView.selectRowIndexes([1], byExtendingSelection: false)
        window.layoutIfNeeded()

        let nameField = try XCTUnwrap(subviews(of: NSTextField.self, in: tunnelView).first {
            $0.isEditable && !($0 is NSSecureTextField) && $0.stringValue == "bg"
        })
        let typePopup = try XCTUnwrap(subviews(of: NSPopUpButton.self, in: tunnelView).first)

        let nameRect = nameField.convert(nameField.bounds, to: tunnelView)
        let typeRect = typePopup.convert(typePopup.bounds, to: tunnelView)
        let verticalGap = nameRect.minY - typeRect.maxY
        XCTAssertGreaterThan(verticalGap, 0)
        XCTAssertLessThan(verticalGap, 48, "Background 类型切换后名称与类型之间不应出现大段空白（实际 \(verticalGap)pt）")
    }

    func testConfigTabListActionButtonsSitInSingleHorizontalRow() throws {
        try writeConfig("alpha|3430|user@host|3430|\n")

        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        controller.present(tab: .tunnels)
        window.setContentSize(NSSize(width: 760, height: 520))
        window.layoutIfNeeded()

        let tunnelView = controller.tunnelsTab.view
        let listScroll = try XCTUnwrap(subviews(of: NSScrollView.self, in: tunnelView).first { $0.documentView is NSTableView })
        let listRect = listScroll.convert(listScroll.bounds, to: tunnelView)

        let allButtons = subviews(of: NSButton.self, in: tunnelView)
        let expectedLabels = ["新增", "删除", "上移", "下移"]
        let actionButtons: [NSButton] = try expectedLabels.map { label in
            try XCTUnwrap(allButtons.first { $0.accessibilityLabel() == label }, "缺少列表按钮：\(label)")
        }

        let rects = actionButtons.map { $0.convert($0.bounds, to: tunnelView) }
        let baselineY = rects[0].midY
        for rect in rects {
            XCTAssertEqual(rect.midY, baselineY, accuracy: 1.5, "新增/删除/上移/下移按钮应在同一水平工具栏行内")
            XCTAssertLessThan(rect.midY, listRect.minY, "列表工具栏应紧贴位于滚动列表下方")
        }
        for i in 1..<rects.count {
            XCTAssertLessThan(rects[i - 1].maxX, rects[i].minX + 1, "列表工具栏按钮应从左向右顺序排列")
        }
    }
}
