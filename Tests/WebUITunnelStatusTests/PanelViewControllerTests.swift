import AppKit
import XCTest
@testable import WebUITunnelCore
@testable import WebUITunnelStatus

final class PanelViewControllerTests: XCTestCase {
    private var workDir: String!

    override func setUpWithError() throws {
        _ = NSApplication.shared
        workDir = NSTemporaryDirectory() + "magpie-panel-vc-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: workDir + "/status",
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: workDir)
    }

    private func makePaths() -> TunnelPaths {
        TunnelPaths(configPath: workDir + "/targets.conf",
                    statusDirectory: workDir + "/status",
                    logDirectory: workDir + "/logs",
                    lockDirectory: workDir + "/lock",
                    sshBinary: "/usr/bin/ssh")
    }

    private func makeController(
        onRestart: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void = {},
        onQuit: @escaping () -> Void = {}
    ) -> PanelViewController {
        let viewModel = StatusViewModel(paths: makePaths())
        let actions = PanelActions(
            openTunnel: { _ in },
            copyTunnel: { _ in },
            openSettings: onOpenSettings,
            addTunnel: {},
            fixConfiguration: {},
            restartTunnels: onRestart,
            quit: onQuit
        )
        let vc = PanelViewController(viewModel: viewModel, actions: actions)
        vc.loadViewIfNeeded()
        return vc
    }

    func testRestartButtonDisabledWhenNoTunnelsAndEnabledWhenConfigured() throws {
        let vc = makeController()
        vc.refresh()

        let restartButton = try XCTUnwrap(vc.restartButton)
        XCTAssertFalse(restartButton.isEnabled)
        XCTAssertEqual(restartButton.normalTintColor, .tertiaryLabelColor)
        XCTAssertEqual(restartButton.toolTip, "重启全部隧道 · 现有连接会短暂中断")
        XCTAssertEqual(restartButton.accessibilityLabel(), "重启全部隧道")
        XCTAssertNotNil(restartButton.image)

        try "alpha|3430|user@host|443|\n".write(
            toFile: workDir + "/targets.conf",
            atomically: true,
            encoding: .utf8
        )
        vc.refresh()

        XCTAssertTrue(restartButton.isEnabled)
        XCTAssertEqual(restartButton.normalTintColor, .secondaryLabelColor)
    }

    private func buttons(in view: NSView) -> [NSButton] {
        var result: [NSButton] = []
        if let button = view as? NSButton { result.append(button) }
        for subview in view.subviews { result += buttons(in: subview) }
        return result
    }

    private func labels(in view: NSView) -> [String] {
        var result: [String] = []
        if let field = view as? NSTextField { result.append(field.stringValue) }
        for subview in view.subviews { result += labels(in: subview) }
        return result
    }

    func testBackgroundRowHasNoOpenOrCopyButtons() throws {
        try "ui|3430|user@host|443|\ndb|3432|user@host|5432|||background\n".write(
            toFile: workDir + "/targets.conf",
            atomically: true,
            encoding: .utf8
        )
        try "up|1700000000|port=3430\n".write(
            toFile: workDir + "/status/ui", atomically: true, encoding: .utf8
        )
        try "up|1700000000|port=3432\n".write(
            toFile: workDir + "/status/db", atomically: true, encoding: .utf8
        )
        let vc = makeController()
        vc.refresh()

        let allButtons = buttons(in: vc.view)
        let openButtons = allButtons.filter { $0.title == "打开页面" }
        let copyButtons = allButtons.filter { $0.title == "复制链接" }
        XCTAssertEqual(openButtons.count, 1, "只有 Web UI 隧道有打开页面按钮")
        XCTAssertEqual(copyButtons.count, 1, "只有 Web UI 隧道有复制链接按钮")
        XCTAssertTrue(openButtons[0].isEnabled)
        XCTAssertTrue(copyButtons[0].isEnabled)
        XCTAssertTrue(labels(in: vc.view).contains("后台"), "后台隧道应显示后台标识")
    }

    func testRestartButtonDisabledWhenConfigurationBroken() throws {
        try "broken-line\n".write(
            toFile: workDir + "/targets.conf",
            atomically: true,
            encoding: .utf8
        )
        let vc = makeController()
        vc.refresh()

        let restartButton = try XCTUnwrap(vc.restartButton)
        XCTAssertFalse(restartButton.isEnabled)
        XCTAssertEqual(restartButton.normalTintColor, .tertiaryLabelColor)
    }

    func testRestartButtonTriggersRestartAction() throws {
        try "alpha|3430|user@host|443|\n".write(
            toFile: workDir + "/targets.conf",
            atomically: true,
            encoding: .utf8
        )
        var restartCount = 0
        let vc = makeController(onRestart: { restartCount += 1 })
        vc.refresh()

        let restartButton = try XCTUnwrap(vc.restartButton)
        XCTAssertTrue(restartButton.sendAction(restartButton.action, to: restartButton.target))
        XCTAssertEqual(restartCount, 1)
    }

    func testQuitButtonReplacesMoreAndHighlightsRedOnHover() throws {
        var quitCount = 0
        let vc = makeController(onQuit: { quitCount += 1 })
        vc.refresh()

        let quitButton = try XCTUnwrap(vc.quitButton)
        XCTAssertEqual(quitButton.title, "退出")
        XCTAssertEqual(quitButton.normalTintColor, .secondaryLabelColor)
        XCTAssertEqual(quitButton.hoverTintColor, .systemRed)
        XCTAssertEqual(quitButton.contentTintColor, .secondaryLabelColor)

        quitButton.updateTrackingAreas()
        XCTAssertEqual(quitButton.trackingAreas.count, 1)

        if let enterEvent = NSEvent.enterExitEvent(
            with: .mouseEntered,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        ) {
            quitButton.mouseEntered(with: enterEvent)
            XCTAssertEqual(quitButton.contentTintColor, .systemRed)
        }

        if let exitEvent = NSEvent.enterExitEvent(
            with: .mouseExited,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        ) {
            quitButton.mouseExited(with: exitEvent)
            XCTAssertEqual(quitButton.contentTintColor, .secondaryLabelColor)
        }

        XCTAssertTrue(quitButton.sendAction(quitButton.action, to: quitButton.target))
        XCTAssertEqual(quitCount, 1)
    }

    func testSettingsButtonIsInHeaderRightOfRestartAlwaysEnabledAndTriggersAction() throws {
        var settingsCount = 0
        let vc = makeController(onOpenSettings: { settingsCount += 1 })
        vc.refresh()

        let settingsButton = try XCTUnwrap(vc.settingsButton)
        let restartButton = try XCTUnwrap(vc.restartButton)
        let headerStack = try XCTUnwrap(restartButton.superview as? NSStackView)
        XCTAssertTrue(settingsButton.superview === headerStack, "设置按钮应与重启按钮在同一顶部栏")
        let restartIndex = try XCTUnwrap(headerStack.arrangedSubviews.firstIndex { $0 === restartButton })
        let settingsIndex = try XCTUnwrap(headerStack.arrangedSubviews.firstIndex { $0 === settingsButton })
        XCTAssertLessThan(restartIndex, settingsIndex, "齿轮设置按钮应排在重启按钮右侧")

        XCTAssertNotNil(settingsButton.image)
        XCTAssertEqual(settingsButton.toolTip, "设置")
        XCTAssertEqual(settingsButton.accessibilityLabel(), "设置")
        XCTAssertEqual(settingsButton.normalTintColor, .secondaryLabelColor)
        XCTAssertTrue(settingsButton.isEnabled, "无隧道时设置按钮仍可用")

        XCTAssertTrue(settingsButton.sendAction(settingsButton.action, to: settingsButton.target))
        XCTAssertEqual(settingsCount, 1)

        try "broken-line\n".write(
            toFile: workDir + "/targets.conf",
            atomically: true,
            encoding: .utf8
        )
        vc.refresh()
        XCTAssertTrue(settingsButton.isEnabled, "配置损坏时设置按钮仍可用")

        XCTAssertTrue(settingsButton.sendAction(settingsButton.action, to: settingsButton.target))
        XCTAssertEqual(settingsCount, 2)
    }

    func testFooterRemovesTextConfigAndLogButtons() throws {
        let vc = makeController()
        vc.refresh()

        let allButtons = buttons(in: vc.view)
        XCTAssertFalse(allButtons.contains { $0.title == "隧道配置" }, "页脚不应再有隧道配置文字按钮")
        XCTAssertFalse(allButtons.contains { $0.title == "隧道日志" }, "页脚不应再有隧道日志文字按钮")

        let settingsButton = try XCTUnwrap(vc.settingsButton)
        let restartButton = try XCTUnwrap(vc.restartButton)
        let quitButton = try XCTUnwrap(vc.quitButton)
        XCTAssertTrue(allButtons.contains { $0 === settingsButton })
        XCTAssertTrue(allButtons.contains { $0 === restartButton })
        XCTAssertTrue(allButtons.contains { $0 === quitButton })
        XCTAssertEqual(quitButton.title, "退出")

        let footerStack = try XCTUnwrap(quitButton.superview as? NSStackView)
        let footerButtons = buttons(in: footerStack)
        XCTAssertEqual(footerButtons.count, 1, "底栏应仅保留退出按钮")
        XCTAssertTrue(footerButtons[0] === quitButton)
    }

    func testTargetUnreachableRowShowsOrangeStateAndDisablesBrowserActions() throws {
        try "ui|8788|user@host|8788|\nmihomo|9091|user@host|9090|||background\n".write(
            toFile: workDir + "/targets.conf",
            atomically: true,
            encoding: .utf8
        )
        try "target_down|1700000000|远端 :8788\n".write(
            toFile: workDir + "/status/ui", atomically: true, encoding: .utf8
        )
        try "target_down|1700000000|远端 :9090\n".write(
            toFile: workDir + "/status/mihomo", atomically: true, encoding: .utf8
        )

        let vc = makeController()
        let state = vc.refresh()

        XCTAssertEqual(state?.iconState, .degraded)
        XCTAssertEqual(TunnelRowView.color(for: .targetUnreachable(reason: "远端 :9090")), .systemOrange)

        let allLabels = labels(in: vc.view)
        XCTAssertTrue(allLabels.contains("目标未监听"))
        XCTAssertTrue(allLabels.contains("· 远端 :8788"))
        XCTAssertTrue(allLabels.contains("· 远端 :9090"))

        let allButtons = buttons(in: vc.view)
        let openButtons = allButtons.filter { $0.title == "打开页面" }
        let copyButtons = allButtons.filter { $0.title == "复制链接" }
        XCTAssertEqual(openButtons.count, 1)
        XCTAssertEqual(copyButtons.count, 1)
        XCTAssertFalse(openButtons[0].isEnabled, "远端未监听时应禁用打开页面")
        XCTAssertFalse(copyButtons[0].isEnabled, "远端未监听时应禁用复制链接")
    }
}
