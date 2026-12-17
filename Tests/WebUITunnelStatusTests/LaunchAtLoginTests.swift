import AppKit
import ServiceManagement
import XCTest
@testable import WebUITunnelStatus

private final class FakeLaunchAtLoginBackend: LaunchAtLoginBackend {
    var status: LaunchAtLoginStatus
    var statusAfterRegister: LaunchAtLoginStatus?
    var statusAfterUnregister: LaunchAtLoginStatus?
    var registerError: Error?
    var unregisterError: Error?
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSystemSettingsCount = 0

    init(status: LaunchAtLoginStatus = .disabled) {
        self.status = status
    }

    func currentStatus() -> LaunchAtLoginStatus { status }

    func register() throws {
        registerCount += 1
        if let registerError { throw registerError }
        status = statusAfterRegister ?? .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if let unregisterError { throw unregisterError }
        status = statusAfterUnregister ?? .disabled
    }

    func openSystemSettings() {
        openSystemSettingsCount += 1
    }
}

final class LaunchAtLoginControllerTests: XCTestCase {
    private func assertSuccess(_ result: Result<LaunchAtLoginStatus, LaunchAtLoginError>,
                                _ expected: LaunchAtLoginStatus,
                                file: StaticString = #filePath,
                                line: UInt = #line) {
        switch result {
        case .success(let status):
            XCTAssertEqual(status, expected, file: file, line: line)
        case .failure(let error):
            XCTFail("expected success \(expected), got failure: \(error.message)", file: file, line: line)
        }
    }

    private func assertFailure(_ result: Result<LaunchAtLoginStatus, LaunchAtLoginError>,
                               _ expected: LaunchAtLoginError,
                               file: StaticString = #filePath,
                               line: UInt = #line) {
        switch result {
        case .success(let status):
            XCTFail("expected failure \(expected.message), got success: \(status)", file: file, line: line)
        case .failure(let error):
            XCTAssertEqual(error, expected, file: file, line: line)
        }
    }

    func testStatusHelpers() {
        XCTAssertTrue(LaunchAtLoginStatus.enabled.isSwitchOn)
        XCTAssertTrue(LaunchAtLoginStatus.enabled.isInteractive)
        XCTAssertTrue(LaunchAtLoginStatus.requiresApproval.isSwitchOn)
        XCTAssertTrue(LaunchAtLoginStatus.requiresApproval.isInteractive)
        XCTAssertFalse(LaunchAtLoginStatus.disabled.isSwitchOn)
        XCTAssertTrue(LaunchAtLoginStatus.disabled.isInteractive)

        let unavailable = LaunchAtLoginStatus.unavailable(reason: "不支持")
        XCTAssertFalse(unavailable.isSwitchOn)
        XCTAssertFalse(unavailable.isInteractive)
    }

    func testEnableAndDisableTransitions() {
        let backend = FakeLaunchAtLoginBackend(status: .disabled)
        let controller = LaunchAtLoginController(backend: backend)
        XCTAssertEqual(controller.status, .disabled)

        assertSuccess(controller.setEnabled(true), .enabled)
        XCTAssertEqual(backend.registerCount, 1)
        XCTAssertEqual(backend.unregisterCount, 0)
        XCTAssertEqual(controller.status, .enabled)

        assertSuccess(controller.setEnabled(false), .disabled)
        XCTAssertEqual(backend.registerCount, 1)
        XCTAssertEqual(backend.unregisterCount, 1)
        XCTAssertEqual(controller.status, .disabled)
    }

    func testRequiresApprovalAfterRegister() {
        let backend = FakeLaunchAtLoginBackend(status: .disabled)
        backend.statusAfterRegister = .requiresApproval
        let controller = LaunchAtLoginController(backend: backend)

        assertSuccess(controller.setEnabled(true), .requiresApproval)
        XCTAssertEqual(controller.status, .requiresApproval)
    }

    func testUnavailableStatusIsReported() {
        let reason = "仅在以 WebUI-Tunnel.app 方式运行时支持开机自动启动"
        let backend = FakeLaunchAtLoginBackend(status: .unavailable(reason: reason))
        let controller = LaunchAtLoginController(backend: backend)

        XCTAssertEqual(controller.status, .unavailable(reason: reason))

        backend.statusAfterUnregister = .unavailable(reason: reason)
        assertSuccess(controller.setEnabled(false), .unavailable(reason: reason))
        XCTAssertEqual(backend.unregisterCount, 1)
    }

    func testLaunchAtLoginErrorPropagatesUnchanged() {
        let expected = LaunchAtLoginError(message: "注册登录项失败")
        let backend = FakeLaunchAtLoginBackend(status: .disabled)
        backend.registerError = expected
        let controller = LaunchAtLoginController(backend: backend)

        assertFailure(controller.setEnabled(true), expected)
        XCTAssertEqual(controller.status, .disabled)
    }

    func testGenericErrorIsWrappedWithLocalizedDescription() {
        let backend = FakeLaunchAtLoginBackend(status: .enabled)
        backend.unregisterError = NSError(
            domain: "LaunchAtLoginTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "磁盘空间不足"]
        )
        let controller = LaunchAtLoginController(backend: backend)

        assertFailure(controller.setEnabled(false), LaunchAtLoginError(message: "磁盘空间不足"))
        XCTAssertEqual(controller.status, .enabled)
    }

    func testOpenSystemSettingsForwardsToBackend() {
        let backend = FakeLaunchAtLoginBackend()
        let controller = LaunchAtLoginController(backend: backend)

        controller.openSystemSettings()
        XCTAssertEqual(backend.openSystemSettingsCount, 1)
    }
}

final class LaunchAgentLaunchAtLoginBackendTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("webui-launch-agent-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeBackend(label: String = "com.maxim.magpie-web-tunnel",
                             appBundlePath: String = "/Applications/WebUI-Tunnel.app")
        -> LaunchAgentLaunchAtLoginBackend {
        LaunchAgentLaunchAtLoginBackend(launchAgentsDirectory: tempDir,
                                        label: label,
                                        appBundlePath: appBundlePath)
    }

    func testRegisterWritesValidXMLPlistAndUnregisterIsIdempotent() throws {
        let backend = makeBackend()
        let expectedPlistURL = tempDir.appendingPathComponent("com.maxim.magpie-web-tunnel.plist")
        XCTAssertEqual(backend.plistURL, expectedPlistURL)
        XCTAssertEqual(backend.currentStatus(), .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedPlistURL.path))

        try backend.register()
        XCTAssertEqual(backend.currentStatus(), .enabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedPlistURL.path))

        let data = try Data(contentsOf: expectedPlistURL)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("<?xml"), "LaunchAgent plist should be XML")

        var format = PropertyListSerialization.PropertyListFormat.binary
        let object = try PropertyListSerialization.propertyList(from: data,
                                                                 options: [],
                                                                 format: &format)
        XCTAssertEqual(format, .xml)
        let plist = try XCTUnwrap(object as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, "com.maxim.magpie-web-tunnel")
        XCTAssertEqual(plist["ProgramArguments"] as? [String],
                       ["/usr/bin/open", "-a", "/Applications/WebUI-Tunnel.app"])
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["LimitLoadToSessionType"] as? String, "Aqua")

        try backend.unregister()
        XCTAssertEqual(backend.currentStatus(), .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedPlistURL.path))

        XCTAssertNoThrow(try backend.unregister())
        XCTAssertEqual(backend.currentStatus(), .disabled)
    }

    func testEmptyAppBundlePathIsUnavailableAndRejectsRegistration() {
        let backend = makeBackend(appBundlePath: "")
        let expectedMessage = LiveLaunchAtLoginBackend.bundleRequiredMessage

        XCTAssertEqual(backend.currentStatus(), .unavailable(reason: expectedMessage))
        XCTAssertThrowsError(try backend.register()) { error in
            XCTAssertEqual(error as? LaunchAtLoginError,
                           LaunchAtLoginError(message: expectedMessage))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: backend.plistURL.path))
    }
}

final class GeneralSettingsViewControllerTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    private func makeViewController(status: LaunchAtLoginStatus)
        -> (GeneralSettingsViewController, FakeLaunchAtLoginBackend) {
        let backend = FakeLaunchAtLoginBackend(status: status)
        let controller = LaunchAtLoginController(backend: backend)
        let vc = GeneralSettingsViewController(controller: controller)
        vc.loadViewIfNeeded()
        return (vc, backend)
    }

    private func toggle(_ vc: GeneralSettingsViewController,
                        to state: NSControl.StateValue,
                        file: StaticString = #filePath,
                        line: UInt = #line) {
        vc.launchAtLoginSwitch.state = state
        XCTAssertTrue(vc.launchAtLoginSwitch.sendAction(vc.launchAtLoginSwitch.action,
                                                         to: vc.launchAtLoginSwitch.target),
                      file: file, line: line)
    }

    func testInitialDisabledState() {
        let (vc, _) = makeViewController(status: .disabled)

        XCTAssertEqual(vc.launchAtLoginSwitch.state, .off)
        XCTAssertTrue(vc.launchAtLoginSwitch.isEnabled)
        XCTAssertTrue(vc.statusLabel.isHidden)
        XCTAssertEqual(vc.statusLabel.stringValue, "")
        XCTAssertTrue(vc.openLoginItemsButton.isHidden)
    }

    func testInitialEnabledState() {
        let (vc, _) = makeViewController(status: .enabled)

        XCTAssertEqual(vc.launchAtLoginSwitch.state, .on)
        XCTAssertTrue(vc.launchAtLoginSwitch.isEnabled)
        XCTAssertTrue(vc.statusLabel.isHidden)
        XCTAssertEqual(vc.statusLabel.stringValue, "")
        XCTAssertTrue(vc.openLoginItemsButton.isHidden)
    }

    func testTogglingSwitchRegistersAndUnregisters() {
        let (vc, backend) = makeViewController(status: .disabled)

        toggle(vc, to: .on)
        XCTAssertEqual(backend.registerCount, 1)
        XCTAssertEqual(backend.unregisterCount, 0)
        XCTAssertEqual(backend.status, .enabled)
        XCTAssertEqual(vc.launchAtLoginSwitch.state, .on)
        XCTAssertTrue(vc.statusLabel.isHidden)
        XCTAssertTrue(vc.openLoginItemsButton.isHidden)

        toggle(vc, to: .off)
        XCTAssertEqual(backend.registerCount, 1)
        XCTAssertEqual(backend.unregisterCount, 1)
        XCTAssertEqual(backend.status, .disabled)
        XCTAssertEqual(vc.launchAtLoginSwitch.state, .off)
        XCTAssertTrue(vc.statusLabel.isHidden)
        XCTAssertTrue(vc.openLoginItemsButton.isHidden)
    }

    func testFailureRevertsSwitchAndShowsRedError() {
        let (vc, backend) = makeViewController(status: .disabled)
        backend.registerError = LaunchAtLoginError(message: "无法注册登录项")

        toggle(vc, to: .on)

        XCTAssertEqual(backend.registerCount, 1)
        XCTAssertEqual(backend.status, .disabled)
        XCTAssertEqual(vc.launchAtLoginSwitch.state, .off)
        XCTAssertTrue(vc.launchAtLoginSwitch.isEnabled)
        XCTAssertFalse(vc.statusLabel.isHidden)
        XCTAssertEqual(vc.statusLabel.stringValue, "无法注册登录项")
        XCTAssertEqual(vc.statusLabel.textColor, .systemRed)
        XCTAssertTrue(vc.openLoginItemsButton.isHidden)
    }

    func testFailureWhileRequiresApprovalKeepsLoginItemsButtonVisible() {
        let (vc, backend) = makeViewController(status: .requiresApproval)
        backend.unregisterError = LaunchAtLoginError(message: "需要先在系统设置中处理")

        toggle(vc, to: .off)

        XCTAssertEqual(vc.launchAtLoginSwitch.state, .on)
        XCTAssertFalse(vc.statusLabel.isHidden)
        XCTAssertEqual(vc.statusLabel.stringValue, "需要先在系统设置中处理")
        XCTAssertEqual(vc.statusLabel.textColor, .systemRed)
        XCTAssertFalse(vc.openLoginItemsButton.isHidden)
    }

    func testRequiresApprovalShowsGuidanceAndOpensSystemSettings() {
        let (vc, backend) = makeViewController(status: .requiresApproval)

        XCTAssertEqual(vc.launchAtLoginSwitch.state, .on)
        XCTAssertTrue(vc.launchAtLoginSwitch.isEnabled)
        XCTAssertFalse(vc.statusLabel.isHidden)
        XCTAssertEqual(
            vc.statusLabel.stringValue,
            "需要在系统设置「通用 → 登录项」中允许 WebUI-Tunnel 在后台运行或开机启动。"
        )
        XCTAssertEqual(vc.statusLabel.textColor, .systemOrange)
        XCTAssertFalse(vc.openLoginItemsButton.isHidden)
        XCTAssertEqual(vc.openLoginItemsButton.title, "打开登录项设置")

        XCTAssertTrue(vc.openLoginItemsButton.sendAction(vc.openLoginItemsButton.action,
                                                          to: vc.openLoginItemsButton.target))
        XCTAssertEqual(backend.openSystemSettingsCount, 1)
    }

    func testUnavailableDisablesSwitchAndShowsReason() {
        let reason = "仅在以 WebUI-Tunnel.app 方式运行时支持开机自动启动"
        let (vc, _) = makeViewController(status: .unavailable(reason: reason))

        XCTAssertEqual(vc.launchAtLoginSwitch.state, .off)
        XCTAssertFalse(vc.launchAtLoginSwitch.isEnabled)
        XCTAssertFalse(vc.statusLabel.isHidden)
        XCTAssertEqual(vc.statusLabel.stringValue, reason)
        XCTAssertEqual(vc.statusLabel.textColor, .secondaryLabelColor)
        XCTAssertTrue(vc.openLoginItemsButton.isHidden)
    }

    func testRefreshPicksUpBackendStatusChanges() {
        let (vc, backend) = makeViewController(status: .disabled)
        backend.status = .requiresApproval

        vc.refresh()

        XCTAssertEqual(vc.launchAtLoginSwitch.state, .on)
        XCTAssertFalse(vc.statusLabel.isHidden)
        XCTAssertEqual(vc.statusLabel.textColor, .systemOrange)
        XCTAssertFalse(vc.openLoginItemsButton.isHidden)
    }

    func testLiveSMAppServiceStatusMappingTreatsNotFoundAsDisabled() {
        if #available(macOS 13.0, *) {
            XCTAssertEqual(LiveLaunchAtLoginBackend.status(from: .enabled), .enabled)
            XCTAssertEqual(LiveLaunchAtLoginBackend.status(from: .requiresApproval), .requiresApproval)
            XCTAssertEqual(LiveLaunchAtLoginBackend.status(from: .notRegistered), .disabled)

            let notFoundStatus = LiveLaunchAtLoginBackend.status(from: .notFound)
            XCTAssertEqual(notFoundStatus, .disabled)
            XCTAssertTrue(notFoundStatus.isInteractive)
            XCTAssertFalse(notFoundStatus.isSwitchOn)
        }
    }
}
