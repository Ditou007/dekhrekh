import AppKit
import SwiftUI

/// The office as an ordinary window: drag it to a second display and make it full screen. Its
/// animation runs only while some of it is on screen.
@MainActor
final class OfficeWindowController: NSObject, NSWindowDelegate {
    private let store: Store
    private var window: NSWindow?

    init(store: Store) {
        self.store = store
    }

    var isOpen: Bool { window?.isVisible ?? false }

    func toggle() { isOpen ? close() : show() }

    func show() {
        let w = window ?? makeWindow()
        window = w
        applyCaptureSetting()
        // An accessory app has to activate itself, or the window opens behind the current app.
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        // Written only on a change, so the demo's launch argument does not end up saved.
        if !store.officeOpen { store.officeOpen = true }
        store.officeVisible = w.occlusionState.contains(.visible)
        store.markOfficeSeen()
    }

    func close() { window?.close() }

    func applyCaptureSetting() {
        window?.sharingType = store.hideFromCapture ? .none : .readOnly
    }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(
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

    func windowDidChangeOcclusionState(_ notification: Notification) {
        store.officeVisible = window?.occlusionState.contains(.visible) ?? false
    }

    func windowWillClose(_ notification: Notification) {
        store.officeVisible = false
        store.officeOpen = false
    }
}
