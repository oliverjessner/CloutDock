import AppKit
import Combine
import Darwin
import SwiftUI

@main
struct CloutDockApplication {
    @MainActor
    static func main() {
        do {
            if let request = try ScreenshotRequest.parse(arguments: Array(CommandLine.arguments.dropFirst())) {
                let manifest = try ScreenshotCapture.capture(request)
                var output = try JSONEncoder().encode(manifest)
                output.append(0x0A)
                try FileHandle.standardOutput.write(contentsOf: output)
                return
            }
        } catch {
            let failure = error as? ScreenshotCaptureError
            let message = failure?.errorDescription ?? "Native screenshot capture failed."
            try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
            exit(failure?.exitCode ?? 1)
        }
        let application = NSApplication.shared
        let delegate = ApplicationDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let store: AppStore
    private let currentDate: () -> Date
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var storeChanges: AnyCancellable?
    private var languageChanges: AnyCancellable?
    private var keyboardMonitor: Any?
    private var terminationPending = false
    private var terminationReady = false

    override init() {
        store = AppStore()
        currentDate = Date.init
        super.init()
    }

    init(store: AppStore, currentDate: @escaping () -> Date = Date.init) {
        self.store = store
        self.currentDate = currentDate
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        createMenu()
        configurePopover()
        createStatusItem()
        installKeyboardShortcuts()
        // Published changes arrive before their values change. Schedule the
        // status update on the next main-run-loop turn to render current data.
        storeChanges = store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
        languageChanges = store.$language
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.createMenu()
                self?.updateStatusItem()
            }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        store.start()
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView:
            DashboardView(onClose: { [weak self] in self?.hidePopover() },
                          onQuit: { [weak self] in self?.beginTermination() })
                .environmentObject(store)
        )
        popover.contentSize = NSSize(width: 640, height: 690)
    }

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "CloutDockTotal"
        item.isVisible = true
        if let button = item.button {
            let symbol = NSImage(systemSymbolName: "person.2", accessibilityDescription: nil)
            symbol?.isTemplate = true
            button.image = symbol
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        updateStatusItem()
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        button.title = store.menuBarTitle
        button.toolTip = store.menuBarToolTip
        button.setAccessibilityLabel(store.menuBarAccessibilityLabel)
        // Keep an in-progress editor or manual login visible when the separate
        // browser activates. Ordinary overview clicks outside close the popover.
        popover.behavior = store.showingSettings || store.loginFlow != nil
            ? .applicationDefined : .transient
    }

    @objc private func statusItemClicked() {
        guard !terminationPending else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            showStatusMenu()
        } else if popover.isShown {
            hidePopover()
        } else {
            showPopover()
        }
    }

    @objc private func showPopover() {
        guard !terminationPending, let button = statusItem?.button else { return }
        let availableHeight = (button.window?.screen?.visibleFrame.height ?? 760) - 54
        popover.contentSize = NSSize(width: 640, height: min(690, max(500, availableHeight)))
        updateStatusItem()
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func hidePopover() {
        // Child sheets finish through their own Cancel/Done controls before
        // AppKit closes the parent popover, preserving in-progress input.
        popover.performClose(nil)
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        !store.showingSettings && store.loginFlow == nil
    }

    // AppKit sends this only after a real hidden-to-visible presentation;
    // activating an already shown popover does not revalidate the cache.
    func popoverDidShow(_ notification: Notification) {
        store.detailDidBecomeVisible(now: currentDate())
    }

    func popoverShouldDetach(_ popover: NSPopover) -> Bool { false }

    private func showStatusMenu() {
        guard let button = statusItem?.button else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: L10n.text("Übersicht öffnen"), action: #selector(showPopover), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.text("Jetzt aktualisieren"), action: #selector(refreshAllAccounts), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.text("Einstellungen …"), action: #selector(showSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.text("CloutDock beenden"), action: #selector(requestQuit), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
    }

    private func createMenu() {
        let main = NSMenu()
        let applicationItem = NSMenuItem()
        main.addItem(applicationItem)
        let applicationMenu = NSMenu(title: "CloutDock")
        applicationItem.submenu = applicationMenu
        applicationMenu.addItem(withTitle: L10n.text("Einstellungen …"), action: #selector(showSettings), keyEquivalent: ",").target = self
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: L10n.text("CloutDock beenden"), action: #selector(requestQuit), keyEquivalent: "q").target = self

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: L10n.text("Bearbeiten"))
        editItem.submenu = edit
        edit.addItem(withTitle: L10n.text("Widerrufen"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: L10n.text("Wiederholen"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: L10n.text("Ausschneiden"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L10n.text("Kopieren"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L10n.text("Einfügen"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L10n.text("Alles auswählen"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
    }

    private func installKeyboardShortcuts() {
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handlePopoverKeyDown(event, isPopoverShown: self.popover.isShown,
                hasAttachedSheet: self.popover.contentViewController?.view.window?.attachedSheet != nil)
        }
    }

    // The local AppKit monitor forwards the original NSEvent here. Keeping the
    // dispatch boundary callable allows regression tests without opening an app
    // or a popover, while exercising the same key filtering and refresh action.
    func handlePopoverKeyDown(_ event: NSEvent, isPopoverShown: Bool, hasAttachedSheet: Bool = false) -> NSEvent? {
        guard isPopoverShown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return event }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case ",": showSettings()
        case "r": if !hasAttachedSheet { refresh() }
        case "q": beginTermination()
        case "w": hidePopover()
        default: return event
        }
        return nil
    }

    @objc private func showSettings() {
        store.showingSettings = true
        showPopover()
        updateStatusItem()
    }

    @objc private func refresh() { store.refreshVisibleContent() }
    // The status-menu command explicitly refreshes all follower accounts, even
    // when the last selected detail is currently hidden with the popover.
    @objc private func refreshAllAccounts() { store.requestRefresh() }
    @objc private func didWake() { store.refreshIfDue() }
    @objc private func requestQuit() { beginTermination() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func beginTermination() {
        guard !terminationPending else { return }
        terminationPending = true
        store.shutdown()
        store.showingSettings = false
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(8)
            while (store.isBusy || popover.contentViewController?.view.window?.attachedSheet != nil) && Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            popover.close()
            terminationReady = true
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationReady { return .terminateNow }
        beginTermination()
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        storeChanges?.cancel()
        languageChanges?.cancel()
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
