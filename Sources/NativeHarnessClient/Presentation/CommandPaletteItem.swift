import Foundation

struct CommandPaletteItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let systemName: String
    var isTask = false
    var isSetting = false
    var keys: String? = nil
    var isNote = false
    var searchText: String? = nil
    let action: () -> Void

    var spokenName: String { isTask || isSetting || isNote ? "\(title), \(subtitle)" : title }

    func heading(after previous: CommandPaletteItem?) -> String? {
        guard isTask || isSetting || isNote,
              previous?.isTask != isTask || previous?.isSetting != isSetting || previous?.isNote != isNote else { return nil }
        return L10n.string(isTask ? "Tasks" : isNote ? "Notes" : "Settings")
    }

    static func notes(_ notes: [NoteSummary], open: @escaping (String) -> Void) -> [CommandPaletteItem] {
        notes.map { note in
            CommandPaletteItem(id: "note-\(note.name)", title: note.title, subtitle: note.excerpt, systemName: "doc.text",
                               isNote: true, searchText: note.searchText, action: { open(note.name) })
        }
    }

    static func harnessSettings(for session: SessionRecord, action: @escaping () -> Void) -> CommandPaletteItem {
        CommandPaletteItem(
            id: "harness-settings-\(session.id)",
            title: L10n.string("Harness settings…"),
            subtitle: L10n.string("The task's harness controls, skills and plugins."),
            systemName: "slider.horizontal.3",
            action: action
        )
    }

    static func settings(_ found: [SettingsSearchItem], open: @escaping (SettingsDestination) -> Void) -> [CommandPaletteItem] {
        found.map { item in
            CommandPaletteItem(id: "settings-\(item.id)", title: item.title,
                               subtitle: item.kind == .section ? L10n.string("Settings")
                                   : L10n.format("%@ › %@", L10n.string("Settings"), item.section.title),
                               systemName: item.section.systemName, isSetting: true,
                               action: { open(item.destination) })
        }
    }
}

enum CommandPaletteSelection {
    static let recentTaskCount = 6
    static let taskLimit = 30
    static let settingLimit = 8
    static let noteLimit = 12

    static func shown(commands: [CommandPaletteItem], tasks: [CommandPaletteItem], notes: [CommandPaletteItem] = [],
                      settings: (String) -> [CommandPaletteItem] = { _ in [] },
                      query: String) -> [CommandPaletteItem] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        guard !normalized.isEmpty else { return commands + tasks.prefix(recentTaskCount) }
        let matches = { (item: CommandPaletteItem) in
            item.title.localizedLowercase.contains(normalized) || item.subtitle.localizedLowercase.contains(normalized)
                || item.searchText?.localizedLowercase.contains(normalized) == true
        }
        return Array(tasks.filter(matches).prefix(taskLimit)) + notes.filter(matches).prefix(noteLimit)
            + commands.filter(matches) + settings(query).prefix(settingLimit)
    }

    static func movedIndex(currentIndex: Int?, count: Int, offset: Int) -> Int? {
        guard count > 0, offset != 0 else { return count > 0 ? currentIndex ?? 0 : nil }
        let startingIndex = currentIndex ?? (offset > 0 ? -1 : count)
        return (startingIndex + offset).modulo(count)
    }
}

private extension Int {
    func modulo(_ divisor: Int) -> Int {
        let remainder = self % divisor
        return remainder >= 0 ? remainder : remainder + divisor
    }
}
