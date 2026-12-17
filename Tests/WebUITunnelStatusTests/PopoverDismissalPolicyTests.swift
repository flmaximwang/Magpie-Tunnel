import AppKit
import XCTest
@testable import WebUITunnelCore
@testable import WebUITunnelStatus

final class PopoverDismissalPolicyTests: XCTestCase {
    // MARK: - Escape closes

    func testPlainEscapeOnPopoverCloses() {
        XCTAssertEqual(
            PopoverDismissalPolicy.keyDecision(
                keyCode: 53,
                modifierFlags: [],
                isPopoverOrStatusWindow: true
            ),
            .closePopover
        )
    }

    func testEscapeWithHarmlessFlagsOnPopoverCloses() {
        XCTAssertEqual(
            PopoverDismissalPolicy.keyDecision(
                keyCode: 53,
                modifierFlags: [.capsLock],
                isPopoverOrStatusWindow: true
            ),
            .closePopover
        )
        XCTAssertEqual(
            PopoverDismissalPolicy.keyDecision(
                keyCode: 53,
                modifierFlags: [.function],
                isPopoverOrStatusWindow: true
            ),
            .closePopover
        )
        XCTAssertEqual(
            PopoverDismissalPolicy.keyDecision(
                keyCode: 53,
                modifierFlags: [.capsLock, .function],
                isPopoverOrStatusWindow: true
            ),
            .closePopover
        )
    }

    // MARK: - Modified Escape is consumed, not closing

    func testModifiedEscapeOnPopoverIsConsumedWithoutClosing() {
        let modifiers: [(String, NSEvent.ModifierFlags)] = [
            ("command", [.command]),
            ("control", [.control]),
            ("option", [.option]),
            ("shift", [.shift]),
        ]
        for (name, flags) in modifiers {
            XCTAssertEqual(
                PopoverDismissalPolicy.keyDecision(
                    keyCode: 53,
                    modifierFlags: flags,
                    isPopoverOrStatusWindow: true
                ),
                .consumeWithoutClosing,
                "Escape with \(name) must not close the popover"
            )
        }
    }

    func testEscapeWithBlockingModifierPlusHarmlessFlagIsConsumed() {
        XCTAssertEqual(
            PopoverDismissalPolicy.keyDecision(
                keyCode: 53,
                modifierFlags: [.command, .capsLock],
                isPopoverOrStatusWindow: true
            ),
            .consumeWithoutClosing
        )
    }

    // MARK: - Non-Escape keys on popover are consumed

    func testNonEscapeKeysOnPopoverAreConsumedWithoutClosing() {
        let cases: [(String, UInt16, NSEvent.ModifierFlags)] = [
            ("space", 49, []),
            ("return", 36, []),
            ("tab", 48, []),
            ("a", 0, []),
            ("command-period", 47, [.command]),
            ("command-w", 13, [.command]),
            ("command-q", 12, [.command]),
            ("command-h", 4, [.command]),
            ("left arrow", 123, []),
            ("right arrow", 124, []),
            ("down arrow", 125, []),
            ("up arrow", 126, []),
        ]
        for (name, keyCode, flags) in cases {
            XCTAssertEqual(
                PopoverDismissalPolicy.keyDecision(
                    keyCode: keyCode,
                    modifierFlags: flags,
                    isPopoverOrStatusWindow: true
                ),
                .consumeWithoutClosing,
                "\(name) must be consumed without closing the popover"
            )
        }
    }

    // MARK: - Other windows pass through

    func testAnyKeyForNonPopoverWindowPassesThrough() {
        let cases: [(String, UInt16, NSEvent.ModifierFlags)] = [
            ("plain escape", 53, []),
            ("command-w", 13, [.command]),
            ("normal typing", 0, []),
            ("space", 49, []),
            ("return", 36, []),
        ]
        for (name, keyCode, flags) in cases {
            XCTAssertEqual(
                PopoverDismissalPolicy.keyDecision(
                    keyCode: keyCode,
                    modifierFlags: flags,
                    isPopoverOrStatusWindow: false
                ),
                .passThrough,
                "\(name) targeting another window must pass through"
            )
        }
    }

    // MARK: - Mouse

    func testLocalMouseInsidePopoverIsIgnored() {
        XCTAssertEqual(
            PopoverDismissalPolicy.localMouseDecision(isPopoverOrStatusWindow: true),
            .ignore
        )
    }

    func testLocalMouseOutsidePopoverCloses() {
        XCTAssertEqual(
            PopoverDismissalPolicy.localMouseDecision(isPopoverOrStatusWindow: false),
            .closePopover
        )
    }

    // MARK: - App deactivation and explicit close

    func testAppResignActiveNeverClosesPopover() {
        XCTAssertFalse(PopoverDismissalPolicy.shouldCloseOnAppResignActive())
    }

    func testPopoverCloseRequiresExplicitRequest() {
        XCTAssertTrue(PopoverDismissalPolicy.shouldAllowPopoverClose(isExplicitlyRequested: true))
        XCTAssertFalse(PopoverDismissalPolicy.shouldAllowPopoverClose(isExplicitlyRequested: false))
    }

    func testAppDelegatePopoverShouldCloseIsFalseForImplicitClose() throws {
        _ = NSApplication.shared
        let workDir = NSTemporaryDirectory() + "magpie-popover-policy-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: workDir + "/status",
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: workDir) }
        let tempPaths = TunnelPaths(configPath: workDir + "/targets.conf",
                                    statusDirectory: workDir + "/status",
                                    logDirectory: workDir + "/logs",
                                    lockDirectory: workDir + "/lock",
                                    sshBinary: "/usr/bin/ssh")
        let delegate = AppDelegate(viewModel: StatusViewModel(paths: tempPaths),
                                   refreshInterval: 10,
                                   daemon: DaemonController(paths: tempPaths))
        XCTAssertFalse(delegate.popoverShouldClose(NSPopover()))
    }
}
