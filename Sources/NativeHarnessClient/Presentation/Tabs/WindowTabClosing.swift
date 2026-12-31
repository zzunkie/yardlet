import Foundation

struct WindowTabClosing: Equatable {
    var putsMailAside = false
    var savesNotes = false

    init(putsMailAside: Bool = false, savesNotes: Bool = false) {
        self.putsMailAside = putsMailAside
        self.savesNotes = savesNotes
    }

    init(closing items: [WindowItem], tabs: [WindowItem], pinned: Set<WindowItem>, shown: WindowItem) {
        let closing = items.filter { tabs.contains($0) && !pinned.contains($0) }
        let kept = tabs.filter { !closing.contains($0) }
        putsMailAside = closing.contains { $0.section == .mail }
            && (closing.contains(shown) || !kept.contains { $0.section == .mail })
        savesNotes = closing.contains { $0.section == .notes }
    }
}
