import AppKit
import SwiftUI
import RainMacCore

@MainActor
final class RainMacAppDelegate: NSObject, NSApplicationDelegate {
    private var managerWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private let managerUIState = ManagerViewState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        setupMenuBar()
        setupAppMainMenu()

        let store = WorkspaceStore.shared
        store.onRequestShowManager = { [weak self] in
            self?.showManagerWindow()
        }

        let args = Array(CommandLine.arguments.dropFirst())
        for arg in args where !arg.hasPrefix("-") {
            let url = URL(fileURLWithPath: arg)
            if FileManager.default.fileExists(atPath: url.path) {
                store.importFile(at: url)
            }
        }

        showManagerWindow()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            WorkspaceStore.shared.importFile(at: url)
        }
        showManagerWindow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {

        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showManagerWindow()
        return true
    }

    func showManagerWindow() {
        if let existing = managerWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = ManagerView(store: WorkspaceStore.shared, uiState: managerUIState)
        let hosting = NSHostingView(rootView: contentView)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Macrain — Rainmeter for macOS"
        win.center()
        win.contentView = hosting
        win.isReleasedWhenClosed = false
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.managerWindow = win
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "drop.fill", accessibilityDescription: "Macrain")
            button.toolTip = "Macrain Desktop Widgets"
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Open Macrain Manager", action: #selector(menuOpenManager), keyEquivalent: "m"))
        menu.addItem(NSMenuItem(title: "Import .rmskin / .macskin...", action: #selector(menuImport), keyEquivalent: "i"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Refresh All Widgets", action: #selector(menuRefreshAll), keyEquivalent: "r"))
        menu.addItem(NSMenuItem(title: "Unload All Widgets", action: #selector(menuUnloadAll), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Macrain", action: #selector(menuQuit), keyEquivalent: "q"))
        item.menu = menu
        self.statusItem = item
    }

    private func setupAppMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Open Macrain Manager", action: #selector(menuOpenManager), keyEquivalent: "m"))
        appMenu.addItem(NSMenuItem(title: "Import .rmskin / .macskin...", action: #selector(menuImport), keyEquivalent: "o"))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Macrain", action: #selector(menuQuit), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuOpenManager() {
        showManagerWindow()
    }

    @objc private func menuImport() {
        showManagerWindow()
        let panel = NSOpenPanel()
        panel.title = "Import Rainmeter .rmskin or .macskin"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls {
                WorkspaceStore.shared.importFile(at: url)
            }
        }
    }

    @objc private func menuRefreshAll() {
        WorkspaceStore.shared.refreshAllWidgets()
    }

    @objc private func menuUnloadAll() {
        WorkspaceStore.shared.unloadAllWidgets()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = RainMacAppDelegate()
    app.delegate = delegate
    app.run()
}
