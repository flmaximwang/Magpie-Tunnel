import AppKit

/// What the popover key monitor should do with a key-down event.
enum PopoverKeyDecision: Equatable {
    /// Close the popover.
    case closePopover
    /// Swallow the event so AppKit never sees it, but leave the popover open.
    case consumeWithoutClosing
    /// Hand the event to the normal responder chain untouched.
    case passThrough
}

/// What the local mouse monitor should do with a mouse-down event.
enum PopoverMouseDecision: Equatable {
    /// The click landed inside the popover or status item; leave it alone.
    case ignore
    /// The click landed outside the popover; close it.
    case closePopover
}

/// Pure decision logic for popover dismissal.
///
/// The popover is only dismissed by an explicit Escape key press (no
/// Command/Control/Option/Shift modifiers) or a click outside it. Every other
/// key is consumed while the popover/status window is the key window so that
/// AppKit shortcuts (`cancelOperation:`, `⌘.`, `⌘W`, Space, Return, arrow keys,
/// …) and system shortcuts (global hotkeys, `⌘Tab`, `⌘Space`, input source
/// switchers, screenshot shortcuts) cannot close it. Events targeting any other
/// window (Settings, `NSAlert`, …) pass straight through to normal handling.
enum PopoverDismissalPolicy {
    static let escapeKeyCode: UInt16 = 53
    static let blockingModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    static func keyDecision(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        isPopoverOrStatusWindow: Bool
    ) -> PopoverKeyDecision {
        guard isPopoverOrStatusWindow else { return .passThrough }
        let isPlainEscape = keyCode == escapeKeyCode
            && modifierFlags.intersection(blockingModifiers).isEmpty
        return isPlainEscape ? .closePopover : .consumeWithoutClosing
    }

    static func localMouseDecision(isPopoverOrStatusWindow: Bool) -> PopoverMouseDecision {
        isPopoverOrStatusWindow ? .ignore : .closePopover
    }

    static func shouldCloseOnAppResignActive() -> Bool {
        false
    }

    static func shouldAllowPopoverClose(isExplicitlyRequested: Bool) -> Bool {
        isExplicitlyRequested
    }
}
