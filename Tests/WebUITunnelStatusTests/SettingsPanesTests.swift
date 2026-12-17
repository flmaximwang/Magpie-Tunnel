import XCTest
@testable import WebUITunnelCore
@testable import WebUITunnelStatus

/// Headless AppKit tests for the reusable settings tabs: the configuration tab
/// (draft editing, reconciliation, quit/discard) and the log tab (ticking
/// lifecycle and incremental append across deactivate/activate).
final class SettingsPanesTests: XCTestCase {
    private var workDir: String!

    private let twoText = "one|3430|user@host-a|443|\ntwo|3431|user@host-b|443|\n"

    override func setUpWithError() throws {
        _ = NSApplication.shared
        workDir = NSTemporaryDirectory() + "magpie-settings-panes-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: workDir + "/logs", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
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

    /// Append a tunnel the way an outside editor does: a whole new file moved
    /// over the old one, so the inode changes underneath any snapshot.
    private func appendExternally(_ line: String) throws {
        let tmp = workDir + "/external-\(UUID().uuidString).tmp"
        try (twoText + line).write(toFile: tmp, atomically: false, encoding: .utf8)
        XCTAssertEqual(rename(tmp, configPath), 0, "模拟外部保存的 rename 应成功")
    }

    // MARK: - view tree helpers

    private func allSubviews(of view: NSView) -> [NSView] {
        var result: [NSView] = [view]
        for subview in view.subviews {
            result += allSubviews(of: subview)
        }
        return result
    }

    private func firstPopUpButton(in view: NSView) -> NSPopUpButton? {
        allSubviews(of: view).compactMap { $0 as? NSPopUpButton }.first
    }

    private func firstTableView(in view: NSView) -> NSTableView? {
        allSubviews(of: view).compactMap { $0 as? NSTableView }.first
    }

    private func firstTextView(in view: NSView) -> NSTextView? {
        allSubviews(of: view).compactMap { $0 as? NSTextView }.first
    }

    private func textField(in view: NSView, placeholder: String) -> NSTextField? {
        allSubviews(of: view)
            .compactMap { $0 as? NSTextField }
            .first { $0.placeholderString == placeholder }
    }

    private func makeConfigTab(onSaved: @escaping () -> Void = {}) -> ConfigTabViewController {
        let paths = makePaths()
        return ConfigTabViewController(paths: paths, daemon: DaemonController(paths: paths), onSaved: onSaved)
    }

    // MARK: - ConfigTabViewController

    func testConfigTabCurrentFormCarriesSelectedTunnelType() throws {
        try writeConfig("alpha|3430|user@host-a|443|\n")
        let tab = makeConfigTab()

        XCTAssertEqual(tab.currentForm().type, .webUI)
        XCTAssertEqual(tab.currentForm().name, "alpha")

        let popup = try XCTUnwrap(firstPopUpButton(in: tab.view))
        popup.selectItem(at: try XCTUnwrap(TunnelType.allCases.firstIndex(of: .background)))
        XCTAssertEqual(tab.currentForm().type, .background,
                       "表单必须读取当前选中的隧道类型，否则保存时类型会被重置回 Web UI")
    }

    func testStartNewTunnelAddsDraftRowAndNotifiesUnsavedChanges() throws {
        try writeConfig("alpha|3430|user@host-a|443|\n")
        let tab = makeConfigTab()
        let table = try XCTUnwrap(firstTableView(in: tab.view))
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertFalse(tab.hasUnsavedChanges)

        var changes: [Bool] = []
        tab.onUnsavedChangesChanged = { changes.append($0) }

        tab.startNewTunnel()

        XCTAssertTrue(tab.hasUnsavedChanges)
        XCTAssertEqual(table.numberOfRows, 2, "新增后列表应出现一条新的草稿行")
        XCTAssertEqual(tab.currentForm().name, "", "新行应被选中并进入表单")
        XCTAssertEqual(changes.last, true, "新增草稿行后应通知有未保存改动")
    }

    func testCommitPendingEditsKeepsTypedEditsInDraft() throws {
        try writeConfig(twoText)
        let tab = makeConfigTab()
        let view = tab.view
        let nameField = try XCTUnwrap(textField(in: view, placeholder: "例如 TC2C4G2026"))
        XCTAssertEqual(nameField.stringValue, "one")
        XCTAssertFalse(tab.hasUnsavedChanges)

        nameField.stringValue = "renamed-one"
        tab.commitPendingEdits()

        XCTAssertTrue(tab.hasUnsavedChanges, "提交表单编辑后草稿应变为未保存状态")
        XCTAssertEqual(tab.currentForm().name, "renamed-one")

        // Prove the edit is in the draft, not just in the text field: an
        // external change must preserve the draft instead of reloading over it.
        try appendExternally("three|3432|user@host-c|443|\n")
        tab.reconcileForPresentation()
        XCTAssertTrue(tab.hasUnsavedChanges)
        XCTAssertEqual(tab.currentForm().name, "renamed-one")
    }

    func testDiscardDraftForQuitClearsUnsavedChangesAndNotifies() throws {
        try writeConfig("one|3430|user@host-a|443|\n")
        let tab = makeConfigTab()
        let view = tab.view
        let nameField = try XCTUnwrap(textField(in: view, placeholder: "例如 TC2C4G2026"))
        nameField.stringValue = "dirty-name"
        tab.commitPendingEdits()
        XCTAssertTrue(tab.hasUnsavedChanges)

        var changes: [Bool] = []
        tab.onUnsavedChangesChanged = { changes.append($0) }

        tab.discardDraftForQuit()

        XCTAssertFalse(tab.hasUnsavedChanges)
        XCTAssertEqual(changes.last, false, "放弃草稿后应通知未保存状态已清除")
        XCTAssertEqual(tab.currentForm().name, "one", "放弃后表单应回到磁盘内容")
    }

    func testReconcileWhenCleanAdoptsExternalChanges() throws {
        try writeConfig(twoText)
        let tab = makeConfigTab()
        let table = try XCTUnwrap(firstTableView(in: tab.view))
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertFalse(tab.hasUnsavedChanges)

        try appendExternally("three|3432|user@host-c|443|\n")
        tab.reconcileForPresentation()

        XCTAssertFalse(tab.hasUnsavedChanges)
        XCTAssertEqual(table.numberOfRows, 3, "无草稿时重新展示应采用磁盘上的新隧道")
        XCTAssertEqual(tab.currentForm().name, "one", "重新载入后仍按名称选中原来的隧道")
    }

    func testReconcileWhenDirtyKeepsDraftAndPreservesUnsavedChanges() throws {
        try writeConfig(twoText)
        let tab = makeConfigTab()
        let view = tab.view
        let table = try XCTUnwrap(firstTableView(in: view))
        let nameField = try XCTUnwrap(textField(in: view, placeholder: "例如 TC2C4G2026"))
        nameField.stringValue = "edited-one"
        tab.commitPendingEdits()
        XCTAssertTrue(tab.hasUnsavedChanges)

        try appendExternally("three|3432|user@host-c|443|\n")
        tab.reconcileForPresentation()

        XCTAssertTrue(tab.hasUnsavedChanges, "有草稿且文件被外部修改时应保留草稿")
        XCTAssertEqual(table.numberOfRows, 2, "冲突时列表必须保留草稿内容")
        XCTAssertEqual(tab.currentForm().name, "edited-one", "冲突时不得覆盖用户正在编辑的内容")
    }

    // MARK: - LogTabViewController

    private func writeLog(_ text: String, to path: String) throws {
        try text.write(toFile: path, atomically: false, encoding: .utf8)
    }

    private func appendLog(_ text: String, to path: String) throws {
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func testLogTabActivationStartsTickingAndLoadsExistingContent() throws {
        let paths = makePaths()
        try writeLog("first line\n", to: paths.mainLogPath)
        let tab = LogTabViewController(paths: paths)
        defer { tab.deactivate() }

        XCTAssertFalse(tab.isTicking, "activate 之前不应有轮询定时器")

        tab.activate()

        XCTAssertTrue(tab.isTicking, "activate 之后应开始轮询")
        let textView = try XCTUnwrap(firstTextView(in: tab.view))
        XCTAssertEqual(textView.string, "first line\n", "激活时应载入已有日志内容")
    }

    func testLogTabDeactivateStopsTickingAndReactivateAppendsOnlyNewLines() throws {
        let paths = makePaths()
        let logPath = paths.mainLogPath
        try writeLog("first line\n", to: logPath)
        let tab = LogTabViewController(paths: paths)
        defer { tab.deactivate() }

        tab.activate()
        let textView = try XCTUnwrap(firstTextView(in: tab.view))
        XCTAssertEqual(textView.string, "first line\n")

        tab.deactivate()
        XCTAssertFalse(tab.isTicking, "deactivate 之后应停止轮询")

        try appendLog("second line\n", to: logPath)

        tab.activate()
        XCTAssertTrue(tab.isTicking)
        XCTAssertEqual(textView.string, "first line\nsecond line\n",
                       "再次激活同一来源应只追加新行，不重复已有内容")
        XCTAssertEqual(textView.string.components(separatedBy: "first line").count - 1, 1)
    }
}
