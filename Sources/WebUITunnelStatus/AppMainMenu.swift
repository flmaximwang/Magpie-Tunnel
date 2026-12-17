import AppKit

/// Builds and installs the standard macOS main menu for this pure-SwiftPM
/// menu-bar app. Without an `.xib`/storyboard, `NSApp.mainMenu` starts out nil,
/// which prevents `NSTextField`, `NSSecureTextField`, `NSSearchField`, and
/// `NSTextView` from receiving responder-chain editing commands like ⌘V/⌘C/⌘X/⌘A/⌘Z.
enum AppMainMenu {
    static func build(appName: String = PanelState.appDisplayName) -> NSMenu {
        let mainMenu = NSMenu(title: "MainMenu")

        let appItem = NSMenuItem()
        let appSubmenu = NSMenu(title: appName)
        let quitItem = NSMenuItem(
            title: "退出 \(appName)",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = nil
        appSubmenu.addItem(quitItem)
        appItem.submenu = appSubmenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editSubmenu = NSMenu(title: "编辑")
        editSubmenu.addItem(makeItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"))
        editSubmenu.addItem(makeItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z", modifiers: [.command, .shift]))
        editSubmenu.addItem(.separator())
        editSubmenu.addItem(makeItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editSubmenu.addItem(makeItem(title: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editSubmenu.addItem(makeItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editSubmenu.addItem(makeItem(title: "删除", action: #selector(NSText.delete(_:)), keyEquivalent: "", modifiers: []))
        editSubmenu.addItem(makeItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editSubmenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowSubmenu = NSMenu(title: "窗口")
        windowSubmenu.addItem(makeItem(title: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowSubmenu.addItem(makeItem(title: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = windowSubmenu
        mainMenu.addItem(windowItem)

        return mainMenu
    }

    static func install(on application: NSApplication = .shared) {
        application.mainMenu = build()
    }

    static func installIfNeeded(on application: NSApplication = .shared) {
        guard application.mainMenu == nil else { return }
        install(on: application)
    }

    private static func makeItem(title: String,
                                 action: Selector,
                                 keyEquivalent: String,
                                 modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = modifiers
        item.target = nil
        return item
    }
}
