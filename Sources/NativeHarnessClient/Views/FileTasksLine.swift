import SwiftUI

struct ConversationPlace {
    let request: ConversationPlaceRequest
    let done: @MainActor () -> Void
}

private struct FileTaskServicesKey: EnvironmentKey {
    static let defaultValue: FileTaskServices? = nil
}

private struct ConversationPlaceKey: EnvironmentKey {
    static let defaultValue: ConversationPlace? = nil
}

extension EnvironmentValues {
    var fileTaskServices: FileTaskServices? {
        get { self[FileTaskServicesKey.self] }
        set { self[FileTaskServicesKey.self] = newValue }
    }

    var conversationPlace: ConversationPlace? {
        get { self[ConversationPlaceKey.self] }
        set { self[ConversationPlaceKey.self] = newValue }
    }
}

extension View {
    func loadsFileTasks(for fileURL: URL?, refresh: String = "", into tasks: Binding<FileTasks>) -> some View {
        modifier(FileTasksLoader(fileURL: fileURL, refresh: refresh, tasks: tasks))
    }
}

private struct FileTasksLoader: ViewModifier {
    let fileURL: URL?
    let refresh: String
    @Binding var tasks: FileTasks
    @State private var shownFile: URL?
    @Environment(\.fileTaskServices) private var services

    func body(content: Content) -> some View {
        content.task(id: "\(fileURL?.path(percentEncoded: false) ?? "")|\(refresh)") {
            guard let fileURL, let services else { return }
            if shownFile != fileURL {
                shownFile = fileURL
                tasks = FileTasks()
            }
            let found = await services.lookup(fileURL)
            guard !Task.isCancelled else { return }
            tasks = found
        }
    }
}

struct FileTasksLine: View {
    let tasks: FileTasks

    @Environment(\.fileTaskServices) private var services

    var body: some View {
        if let services, !tasks.isEmpty {
            HStack(spacing: 6) {
                if !tasks.edited.isEmpty {
                    Text(L10n.string("Edited in")).foregroundStyle(.secondaryText).fixedSize()
                    ForEach(Array(tasks.edited.prefix(FileTasks.lineLimit).enumerated()), id: \.element.id) { offset, item in
                        if offset > 0 { Text(verbatim: "·").foregroundStyle(.tertiaryText) }
                        taskButton(item, services: services)
                    }
                }
                if let title = tasks.moreTitle { moreMenu(title, services: services) }
                Spacer(minLength: 0)
            }
            .font(.caption)
            .lineLimit(1)
        }
    }

    private func taskButton(_ item: FileTasks.Item, services: FileTaskServices) -> some View {
        Button { services.open(item) } label: {
            HStack(spacing: 4) {
                Text(item.name(in: services.currentTaskID)).foregroundStyle(ParityTheme.accentText).truncationMode(.tail)
                Text(RelativeTime.day(item.at)).foregroundStyle(.secondaryText).fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(item.help)
        .accessibilityLabel("\(item.name(in: services.currentTaskID)), \(RelativeTime.day(item.at))")
    }

    private func moreMenu(_ title: String, services: FileTaskServices) -> some View {
        Menu {
            if !tasks.more.isEmpty {
                Section(L10n.string("Edited in")) {
                    ForEach(tasks.more.prefix(FileTasks.menuLimit)) { item in menuItem(item, services: services) }
                }
            }
            if !tasks.readOnly.isEmpty {
                Section(L10n.string("Only read in")) {
                    ForEach(tasks.readOnly.prefix(FileTasks.menuLimit)) { item in menuItem(item, services: services) }
                }
            }
        } label: {
            Text(title).font(.caption)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .foregroundStyle(.secondaryText)
        .fixedSize()
        .parityPointer()
        .help(L10n.string("Tasks that edited or read this file"))
    }

    private func menuItem(_ item: FileTasks.Item, services: FileTaskServices) -> some View {
        Button("\(item.name(in: services.currentTaskID)) · \(RelativeTime.day(item.at))") { services.open(item) }
    }
}
