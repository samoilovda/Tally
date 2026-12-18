import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = SheetStore()
    private let ratesService = RatesService()
    private let hotKeyManager = HotKeyManager()

    private var statusItem: NSStatusItem?
    private var mainWindow: NSWindow?
    private var statusMenu: NSMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar app (no Dock icon), matching LSUIElement = true.
        NSApp.setActivationPolicy(.accessory)

        setupMainMenu()
        setupStatusItem()
        setupMainWindow()

        hotKeyManager.start { [weak self] in
            self?.toggleWindow()
        }

        // Refresh currency rates at most once every 24 hours (if toggle is ON).
        ratesService.refreshIfStale()

        // Show window on initial launch so the user sees it immediately.
        showWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.flushPendingSave()
        hotKeyManager.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Hide back into the menu bar instead of destroying the window.
        store.flushPendingSave()
        sender.orderOut(nil)
        return false
    }

    // MARK: - Status Bar Item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let symbol = NSImage(systemSymbolName: "equal.square", accessibilityDescription: "Tally — калькулятор-блокнот")
            symbol?.isTemplate = true
            button.image = symbol
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Tally (\(hotKeyManager.config.displayString))"
            button.setAccessibilityLabel("Tally — открыть или скрыть калькулятор")
        }
        self.statusItem = item

        let menu = NSMenu()
        let toggleItem = NSMenuItem(title: "Показать / скрыть окно", action: #selector(toggleWindowAction), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let newSheetItem = NSMenuItem(title: "Новый лист", action: #selector(newSheetAction), keyEquivalent: "n")
        newSheetItem.target = self
        menu.addItem(newSheetItem)

        let settingsItem = NSMenuItem(title: "Настройки…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Завершить Tally", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        self.statusMenu = menu
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            toggleWindow()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            if let menu = statusMenu, let statusItem {
                statusItem.menu = menu
                statusItem.button?.performClick(nil)
                statusItem.menu = nil
            }
        } else {
            toggleWindow()
        }
    }

    @objc private func toggleWindowAction() {
        toggleWindow()
    }

    @objc private func newSheetAction() {
        showWindow()
        NotificationCenter.default.post(name: .tallyNewSheet, object: nil)
    }

    @objc private func openSettingsAction() {
        showWindow()
        NotificationCenter.default.post(name: .tallyOpenSettings, object: nil)
    }

    @objc private func quitAction() {
        store.flushPendingSave()
        NSApp.terminate(nil)
    }

    // MARK: - Window

    private func setupMainWindow() {
        let rootView = MainView(
            store: store,
            ratesService: ratesService,
            hotKeyManager: hotKeyManager
        )
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = "Tally"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 760, height: 500))
        window.minSize = NSSize(width: 560, height: 380)
        window.center()
        window.setFrameAutosaveName("TallyMainWindow")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.moveToActiveSpace]

        self.mainWindow = window
    }

    private func toggleWindow() {
        guard let window = mainWindow else { return }
        if window.isVisible && NSApp.isActive {
            store.flushPendingSave()
            window.orderOut(nil)
        } else {
            showWindow()
        }
    }

    private func showWindow() {
        guard let window = mainWindow else { return }
        // The app runs for weeks: also catch up after a failed or skipped refresh.
        ratesService.refreshIfStale()
        // The app has no Dock icon to click: bring a minimized window back from here.
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Standard App / Edit Menu (ensures ⌘Z, ⌘C, ⌘V, ⌘A, ⌘W, ⌘Q work in NSTextView)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Tally")
        let settingsItem = NSMenuItem(title: "Настройки…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Завершить Tally", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File Menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "Файл")
        let newItem = NSMenuItem(title: "Новый лист", action: #selector(newSheetAction), keyEquivalent: "n")
        newItem.target = self
        fileMenu.addItem(newItem)
        fileMenu.addItem(NSMenuItem(title: "Скрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit Menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Правка")
        editMenu.addItem(NSMenuItem(title: "Отменить", action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "Повторить", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Скопировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Выбрать всё", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
