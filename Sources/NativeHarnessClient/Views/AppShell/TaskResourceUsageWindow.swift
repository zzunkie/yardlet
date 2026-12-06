import AppKit
import SwiftUI

struct TaskResourceUsageWindow: View {
    static let sceneID = "task-resource-usage"

    let monitor: TaskResourceMonitor
    var onOpenTask: (UUID) -> Void = { _ in }
    @State private var selection: TaskResourceOwner?
    @State private var sortOrder = [KeyPathComparator(\TaskResourceMonitor.Row.cpuSortValue, order: .reverse)]

    private var rows: [TaskResourceMonitor.Row] {
        monitor.rows.sorted(using: sortOrder)
    }

    var body: some View {
        Group {
            if monitor.rows.isEmpty {
                ContentUnavailableView(L10n.string("No running task processes"), systemImage: "cpu")
            } else {
                table
            }
        }
        .frame(minWidth: 560, minHeight: 220)
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(L10n.string("Task"), value: \.title) { row in
                HStack(spacing: 6) {
                    HarnessIdentityIcon(harness: row.harness, size: 16)
                    Text(row.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .help(row.title)
            }
            .width(min: 160, ideal: 300)
            TableColumn(L10n.string("Runs in"), value: \.location) { row in
                Text(row.location)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 80, ideal: 110)
            TableColumn(L10n.string("CPU %"), value: \.cpuSortValue) { row in
                Text(verbatim: row.cpuPercent.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "–")
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 56, ideal: 64, max: 96)
            TableColumn(L10n.string("Memory"), value: \.memoryBytes) { row in
                Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(clamping: row.memoryBytes),
                                                         countStyle: .memory))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 64, ideal: 80, max: 110)
            TableColumn(L10n.string("Processes"), value: \.processCount) { row in
                Text(verbatim: "\(row.processCount)")
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 56, ideal: 72, max: 96)
        }
        .onChange(of: selection) { _, owner in
            guard let owner else { return }
            selection = nil
            if let task = owner.taskID { onOpenTask(task) }
        }
    }

    @MainActor
    @discardableResult
    static func bringMainWindowForward() -> Bool {
        guard let window = NSApp.windows.first(where: {
            $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain
        }) else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    @MainActor static var reopenMainWindow: (() -> Void)?
}

struct TaskResourceUsageCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Button(L10n.string("Task Resource Usage")) {
                openWindow(id: TaskResourceUsageWindow.sceneID)
            }
        }
    }
}
