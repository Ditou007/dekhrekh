import AppKit
import SwiftUI

/// The office as an ordinary window: drag it to a second display and make it full screen. Its
/// animation runs only while some of it is on screen.
/// Esc leaves full screen: with the title bar hidden and no Dock icon there is otherwise no
/// obvious way back to a window.
final class OfficeNSWindow: NSWindow {
    /// The top strip that acts as the title bar. The title bar is see-through and the office is
    /// drawn under it, so its double-click never reaches AppKit on its own.
    static let titleBarHeight: CGFloat = 30

    override func cancelOperation(_ sender: Any?) {
        if styleMask.contains(.fullScreen) { toggleFullScreen(nil) } else { super.cancelOperation(sender) }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, event.clickCount == 2, !styleMask.contains(.fullScreen),
           event.locationInWindow.y >= frame.height - Self.titleBarHeight {
            titleBarDoubleClick()
            return
        }
        super.sendEvent(event)
    }

    /// Does what System Settings says a title-bar double-click does: fill the screen the window is
    /// on (the default), minimise, or nothing.
    private func titleBarDoubleClick() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": miniaturize(nil)
        case "None": break
        default: zoom(nil)
        }
    }
}

@MainActor
final class OfficeWindowController: NSObject, NSWindowDelegate {
    private let store: Store
    private var window: NSWindow?

    init(store: Store) {
        self.store = store
        super.init()
        store.toggleOfficeFullScreen = { [weak self] in self?.window?.toggleFullScreen(nil) }
    }

    var isOpen: Bool { window?.isVisible ?? false }

    func toggle() { isOpen ? close() : show() }

    func show() {
        let w = window ?? makeWindow()
        window = w
        applyCaptureSetting()
        // While the office is open the app is a regular one: a Dock icon, and a place in Cmd-Tab and
        // window switchers such as AltTab, so you can get back to it. Closed, it is menu-bar only again.
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            NSApp.mainMenu = Self.mainMenu()
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        store.officeVisible = w.occlusionState.contains(.visible)
        store.markOfficeSeen()
    }

    func close() { window?.close() }

    func applyCaptureSetting() {
        window?.sharingType = store.hideFromCapture ? .none : .readOnly
    }

    private func makeWindow() -> NSWindow {
        let w = OfficeNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        w.title = "\(Config.appName) Office"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.fullScreenPrimary, .managed]
        w.minSize = NSSize(width: 860, height: 560)
        w.backgroundColor = NSColor(red: 0.086, green: 0.106, blue: 0.169, alpha: 1)
        w.contentView = NSHostingView(rootView: OfficeView(store: store))
        w.delegate = self
        if !w.setFrameUsingName("DekhrekhOffice") {
            // It is meant for the other display: open there when there is one.
            let screen = NSScreen.screens.first { $0 != NSScreen.main } ?? NSScreen.main
            if let f = screen?.visibleFrame {
                w.setFrame(f.insetBy(dx: f.width * 0.08, dy: f.height * 0.08), display: false)
            }
        }
        w.setFrameAutosaveName("DekhrekhOffice")
        return w
    }

    func windowDidBecomeKey(_ notification: Notification) { store.markOfficeSeen() }

    /// Zoom fills the visible part of the screen the window is on, not just its content's size.
    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        window.screen?.visibleFrame ?? newFrame
    }

    /// The menu bar shown while the office is the front app.
    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let app = NSMenu()
        app.addItem(withTitle: "Hide \(Config.appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(Config.appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app
        main.addItem(appItem)
        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close Office", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let full = NSMenuItem(title: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.control, .command]
        window.addItem(full)
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.windowsMenu = window
        return main
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        store.officeVisible = window?.occlusionState.contains(.visible) ?? false
    }

    func windowDidEnterFullScreen(_ notification: Notification) { store.officeFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { store.officeFullScreen = false }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        store.officeVisible = false
        // Closing the window by hand leaves the widget, so something stays on screen.
        if store.displayMode != .widget { store.displayMode = .widget }
    }
}
