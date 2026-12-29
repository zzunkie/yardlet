import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ScheduleImportPane {
    private let model: AppModel
    private let log: QAEventLog
    private let stack = StackPanel()
    private let list = StackPanel()
    private let scroller = ScrollViewer()
    private let done = Border()
    private let status = ImportListParts.detail("")
    private let arrival: ListArrival
    private var dialog: ContentDialog?
    private var listing: ScheduleImportListing?
    private var selection: Set<String> = []
    private var generation = 0

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        arrival = ListArrival(of: list, in: stack)
        stack.spacing = 12
        stack.children.append(ImportListParts.introduction(L10n.string(
            "Scheduled tasks in the Claude app and Codex automations. Importing copies them; the originals stay as they are.")))
        ImportListParts.place(list, in: scroller, named: L10n.string("Import Schedules from Other Apps"))
        stack.children.append(scroller)
        done.background = WindowsTheme.subtleFill.brush
        done.cornerRadius = ConversationStyle.corners(8)
        done.padding = Thickness(left: 10, top: 10, right: 10, bottom: 10)
        done.visibility = .collapsed
        KeyboardRest.prepare(done)
        stack.children.append(done)
        stack.children.append(status)
    }

    func present(over owner: FrameworkElement) {
        guard dialog == nil, let root = owner.xamlRoot else { return }
        let dialog = ContentDialog()
        dialog.title = L10n.string("Import Schedules from Other Apps")
        dialog.primaryButtonText = L10n.string("Import")
        dialog.closeButtonText = L10n.string("Done")
        dialog.defaultButton = .primary
        dialog.place(over: root)
        stack.width = ContentDialog.width(660, over: root)
        scroller.height = min(360, max(160, Double(root.size.height) - 330))
        _ = dialog.resources?.insert("ContentDialogMaxWidth", 760.0)
        dialog.content = stack
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            self?.importSelection()
        }
        dialog.closed.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.dialog?.content = nil
            self.dialog = nil
            self.generation += 1
            self.log.write("schedule import closed")
        }
        self.dialog = dialog
        arrival.start(in: dialog)
        listing = nil
        selection = []
        done.visibility = .collapsed
        showList()
        load()
        Task {
            _ = try? await dialog.showAsync()?.get()
            if self.dialog === dialog {
                dialog.content = nil
                self.dialog = nil
            }
        }
        log.write("schedule import opened")
    }

    private func load() {
        generation += 1
        let current = generation
        Task { [weak self] in
            guard let found = await self?.model.scheduleImportListing(), let self, self.generation == current else { return }
            self.listing = found
            self.selection = found.preselected(now: self.model.scheduledTasks.now())
            self.log.write("schedule import: \(found.claude.count) Claude, \(found.codex.count) Codex, "
                + "\(self.selection.count) chosen")
            self.showList()
            self.arrival.finish()
        }
    }

    private func showList() {
        list.children.clear()
        if let listing {
            if listing.all.isEmpty {
                list.children.append(ImportListParts.empty(L10n.string(
                    "Neither the Claude app nor the Codex app has scheduled tasks on this PC.")))
            }
            show(listing.claude, titled: L10n.string("Claude app"), of: listing)
            show(listing.codex, titled: L10n.string("Codex app"), of: listing)
        } else {
            list.children.append(ImportListParts.loading())
        }
        showState()
    }

    private func show(_ items: [ImportableSchedule], titled title: String, of listing: ScheduleImportListing) {
        guard !items.isEmpty else { return }
        list.children.append(ImportListParts.heading(title))
        let now = model.scheduledTasks.now()
        for item in items { list.children.append(line(item, of: listing, now: now)) }
    }

    private func line(_ item: ImportableSchedule, of listing: ScheduleImportListing, now: Date) -> UIElement {
        let id = item.id, isImported = listing.isImported(item)
        let detail = listing.detail(of: item, now: now), notes = listing.notes(on: item)
        let box = CheckBox()
        box.isChecked = isImported || selection.contains(id)
        box.isEnabled = listing.canChoose(item)
        try? AutomationProperties.setName(box, ([item.name, item.harness.displayName, detail] + notes).joined(separator: ", "))
        box.click.addHandler { [weak self] sender, _ in self?.choose(id, (sender as? CheckBox)?.isChecked == true) }
        let row = ImportListParts.row(title: item.name, detail: detail,
                                      notes: notes.map { isImported ? ImportListParts.detail($0) : ImportListParts.warning($0) },
                                      harness: item.harness, box: box)
        row.opacity = item.canImport || isImported ? 1 : 0.6
        return row
    }

    private func choose(_ id: String, _ isChosen: Bool) {
        if isChosen { selection.insert(id) } else { selection.remove(id) }
        showState()
    }

    private func showState() {
        let count = listing?.chosen(selection).count ?? 0
        dialog?.isPrimaryButtonEnabled = count > 0
        WholeWords.show(L10n.format("%lld selected", Int64(count)), in: status)
    }

    private func importSelection() {
        guard var listing else { return }
        let chosen = listing.chosen(selection)
        guard !chosen.isEmpty else { return }
        let count = model.importSchedules(chosen, linkedTasks: listing.linkedTasks)
        for item in chosen where model.scheduledTasks.isImported(item.origin) { listing.imported.insert(item.id) }
        self.listing = listing
        selection = []
        let words = ImportListParts.text(L10n.format("Imported %lld.", Int64(count)) + " " + L10n.string(
            "To keep them from running twice, turn the originals off in the Claude app or the Codex app, or keep those apps closed. They run schedules only while they are open."))
        words.fontSize = 12
        let mark = ConversationStyle.icon(ConversationStyle.Glyph.error, size: 13, brush: ComposerParts.orange.brush)
        done.child = ConversationStyle.marked(mark, words, spacing: 8)
        done.visibility = .visible
        try? done.updateLayout()
        KeyboardRest.take(in: done)
        log.write("schedule import: \(count) in")
        showList()
    }
}
