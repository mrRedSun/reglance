import AppKit
import Carbon.HIToolbox
import ChatCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private let chats = AppDelegate.makeChats()
    private let updater = Updater.forThisApp()
    private let login = LoginSettings()
    private lazy var mainWindow = MainWindowController(chats: chats)
    private lazy var settingsWindow = SettingsWindowController(login: login, hotKey: hotKeySettings, updater: updater)
    private var panel: FloatingPanelController!
    private var hotKey: HotKey?
    private var hotKeySettings: HotKeySettings!
    private var statusItem: NSStatusItem?
    private var showPanelItem: NSMenuItem?
    /// "Install ReGlance 1.2.0", "Restart to Update…", in both menus; hidden when there's nothing to do.
    private var updateItems: [NSMenuItem] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        OptionKey.shared.start()
        statusItem = makeStatusItem()
        panel = FloatingPanelController(chats: chats) { [weak self] chatID in
            self?.panel.hide()
            self?.mainWindow.show(chatID: chatID)
        }
        hotKeySettings = HotKeySettings { [weak self] combo in self?.registerHotKey(combo) ?? false }
        if let scene = DemoScene.fromEnvironment() {
            scene.run(chats: chats, panel: panel, bar: panel.composer, mainWindow: mainWindow)
        } else {
            mainWindow.show()
            updater.start()
            if let install = updater.install {
                Task { await login.follow(install) }
            }
        }
    }

    /// Replaces the global hotkey and the menu bar item's shortcut label. Nil only unregisters.
    private func registerHotKey(_ combo: HotKeyCombo?) -> Bool {
        hotKey = nil
        guard let combo else { return true }
        hotKey = HotKey(keyCode: Int(combo.keyCode), modifiers: Int(combo.modifiers)) { [weak self] in
            self?.panel.toggle()
        }
        guard hotKey != nil else { return false }
        showPanelItem?.keyEquivalent = combo.keyEquivalent
        showPanelItem?.keyEquivalentModifierMask = combo.menuModifiers
        return true
    }

    /// Demo mode swaps the saved chats and Claude for made-up chats and canned replies.
    private static func makeChats() -> ChatController {
        guard DemoMode.isEnabled else { return ChatController() }
        let store = ChatStore()
        try? DemoMode.seed(store)
        return ChatController(store: store, client: DemoClient())
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return true
    }

    /// Like other Mac chat apps, closing a window doesn't quit the app or its hotkey.
    /// Cmd-Q, the application menu and the Dock's Quit command do quit.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        chats.stopAll()
    }

    @objc private func showPanel() { panel.show() }
    @objc private func openMainWindow() { mainWindow.show() }
    @objc private func openSettings() { settingsWindow.show() }
    @objc private func newChat() { mainWindow.newChat() }

    @objc private func checkForUpdates() {
        settingsWindow.show()
        Task { await updater.check() }
    }

    @objc private func runUpdate() {
        switch updater.status {
        case .available: Task { await updater.installUpdate() }
        case .ready: updater.restart()
        default: break
        }
    }

    private func makeUpdateItem() -> NSMenuItem {
        let item = NSMenuItem(title: "", action: #selector(runUpdate), keyEquivalent: "")
        item.target = self
        item.isHidden = true
        updateItems.append(item)
        return item
    }

    /// Shows the update item while an update is available, installing or ready.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let title: String? = switch updater.status {
        case .available(let version): "Install ReGlance \(version)"
        case .installing(let version): "Installing ReGlance \(version)…"
        case .ready(let version): "Restart to Update to \(version)"
        default: nil
        }
        for item in updateItems where item.menu === menu {
            item.title = title ?? ""
            item.isHidden = title == nil
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(runUpdate), case .installing = updater.status { return false }
        return true
    }

    private func makeStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusIcon.make()
        let menu = NSMenu()
        let show = menu.addItem(withTitle: "Show Prompt Bar", action: #selector(showPanel), keyEquivalent: "")
        show.target = self
        showPanelItem = show
        menu.addItem(withTitle: "Open Chats…", action: #selector(openMainWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(makeUpdateItem())
        menu.delegate = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ReGlance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        return item
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let appMenu = NSMenu(title: "ReGlance")
        appMenu.addItem(withTitle: "About ReGlance", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        if updater.canUpdate {
            appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
            appMenu.addItem(makeUpdateItem())
            appMenu.delegate = self
        }
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide ReGlance", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit ReGlance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "ReGlance", action: nil, keyEquivalent: "").submenu = appMenu

        let file = NSMenu(title: "File")
        // Cmd-N inside the floating panel is handled by its local keyboard routing.
        file.addItem(withTitle: "New Chat", action: #selector(newChat), keyEquivalent: "n").target = self
        file.addItem(withTitle: "Open Chats", action: #selector(openMainWindow), keyEquivalent: "o").target = self
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windowMenu
        NSApp.windowsMenu = windowMenu
        return main
    }
}
