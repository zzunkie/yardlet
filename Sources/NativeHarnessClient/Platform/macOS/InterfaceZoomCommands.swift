import AppKit
import SwiftUI

struct InterfaceZoomCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()
            Button(L10n.string("Actual Size")) { InterfaceZoom.actualSize() }
                .keyboardShortcut(MacShortcut.actualSize.menuBinding)
            Button(L10n.string("Zoom In")) { InterfaceZoom.zoomIn() }
                .keyboardShortcut(MacShortcut.zoomIn.menuBinding)
            Button(L10n.string("Zoom Out")) { InterfaceZoom.zoomOut() }
                .keyboardShortcut(MacShortcut.zoomOut.menuBinding)
        }
    }

    @MainActor static func watchAlternateZoomInKey() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            takeAlternateZoomInKey(event) ? nil : event
        }
    }

    @MainActor static func takeAlternateZoomInKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let window = event.window else { return false }
        let key = MacShortcutEvent(event)
        guard MacShortcutPreferences.shared.additionalKeys(for: .zoomIn, send: .return).contains(where: { $0.matches(key) })
        else { return false }
        if !window.performKeyEquivalent(with: event) { InterfaceZoom.zoomIn() }
        return true
    }
}
