import AppKit
import SwiftUI

@main
struct CloutDockApplication {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = ApplicationDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = AppStore()
    private var window: NSWindow?
    private var terminationPending = false
    private var terminationReady = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        createMenu()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 690),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "CloutDock"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.minSize = NSSize(width: 560, height: 540)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: DashboardView().environmentObject(store))
        window.setFrameAutosaveName("CloutDockOverview")
        window.center()
        self.window = window
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        showWindow()
        store.start()
    }

    private func createMenu() {
        let main = NSMenu()
        let applicationItem = NSMenuItem()
        main.addItem(applicationItem)
        let applicationMenu = NSMenu(title: "CloutDock")
        applicationItem.submenu = applicationMenu
        applicationMenu.addItem(withTitle: "Über CloutDock", action: #selector(showAbout), keyEquivalent: "").target = self
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "Einstellungen …", action: #selector(showSettings), keyEquivalent: ",").target = self
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "CloutDock ausblenden", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = applicationMenu.addItem(withTitle: "Andere ausblenden", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        applicationMenu.addItem(withTitle: "Alle einblenden", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "CloutDock beenden", action: #selector(requestQuit), keyEquivalent: "q").target = self

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Bearbeiten")
        editItem.submenu = edit
        edit.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Einfügen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let view = NSMenu(title: "Ansicht")
        viewItem.submenu = view
        view.addItem(withTitle: "Übersicht anzeigen", action: #selector(showWindow), keyEquivalent: "1").target = self
        view.addItem(withTitle: "Jetzt aktualisieren", action: #selector(refresh), keyEquivalent: "r").target = self

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Fenster")
        windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimieren", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Fenster schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = main
    }

    @objc private func showWindow() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showSettings() {
        showWindow()
        store.showingSettings = true
    }

    @objc private func refresh() { store.requestRefresh() }
    @objc private func didWake() { store.refreshIfDue() }
    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "CloutDock",
            .applicationVersion: "0.1.0",
            .version: "1",
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "© 2026 Oliver Jessner · MIT License",
            .credits: NSAttributedString(string: "Deine Social-Accounts auf einen Blick.\nNative macOS-App mit Fetchary.\nhttps://oliverjessner.at")
        ])
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Übersicht anzeigen", action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Jetzt aktualisieren", action: #selector(refresh), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Einstellungen …", action: #selector(showSettings), keyEquivalent: "").target = self
        return menu
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc private func requestQuit() {
        beginTermination()
    }

    private func beginTermination() {
        guard !terminationPending else { return }
        terminationPending = true
        store.shutdown()
        store.showingSettings = false
        // Keep the ordinary run loop running while SwiftUI dismisses its sheet
        // and async worker cleanup completes. terminateLater switches AppKit's
        // run-loop mode and can prevent those continuations from progressing.
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(8)
            while (store.isBusy || window?.attachedSheet != nil) && Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            terminationReady = true
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationReady { return .terminateNow }
        if !store.isBusy && window?.attachedSheet == nil {
            store.shutdown()
            return .terminateNow
        }
        // Dock/system requests use the same cleanup as the explicitly targeted
        // Quit menu item. Retry termination after returning to the normal loop.
        beginTermination()
        return .terminateCancel
    }
}
