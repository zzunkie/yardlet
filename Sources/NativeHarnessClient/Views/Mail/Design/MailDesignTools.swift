import AppKit
import SwiftUI

struct MailDesignWorkspace<Content: View>: View {
    let header: TaskAreaHeader?
    let tools: MailDesignTools
    @ViewBuilder let content: (TaskAreaHeader?) -> Content

    var body: some View {
        if let header {
            let row = TaskAreaHeader(height: header.height, isTitleBar: header.isTitleBar, content: AnyView(
                HStack(alignment: .top, spacing: 0) {
                    header.content
                    MailDesignToolRow(tools: tools)
                        .frame(height: header.height)
                        .layoutPriority(1)
                }
                .background(ParityTheme.canvas)))
            content(row).environment(\.taskAreaHeader, row)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    WindowDragRegion().frame(minWidth: 8, maxWidth: .infinity)
                    MailDesignToolRow(tools: tools).layoutPriority(1)
                }
                .frame(height: ParityTheme.titleBarHeight)
                .background(ParityTheme.canvas)
                content(nil)
            }
        }
    }
}

private struct MailDesignToolRow: View {
    let tools: MailDesignTools
    @Environment(\.taskAreaShowsChat) private var showsChat

    var body: some View {
        if showsChat {
            ViewThatFits(in: .horizontal) {
                tools
                tools.trimmed(.extras)
                tools.trimmed(.labels)
            }
            .padding(.trailing, 11)
        }
    }
}

struct MailDesignTools: View {
    typealias Trim = MailToolTrim

    let center: MailboxCenter
    @Bindable var window: MailWindowState
    let actions: MailActions
    var trim = Trim.none
    @State private var isMoving = false
    @Environment(\.yardletInterfaceScale) private var scale

    func trimmed(_ trim: Trim) -> MailDesignTools {
        var tools = self
        tools.trim = trim
        return tools
    }

    var body: some View {
        HStack(spacing: 8) {
            if let composition = window.composition {
                composeTools(composition)
            } else if window.picks.keys.isEmpty, let thread = window.thread, let account = center.account(thread.summary.id.accountID) {
                threadTools(thread, account: account)
            }
        }
        .fixedSize()
    }

    @ViewBuilder private func threadTools(_ thread: MailThread, account: MailAccount) -> some View {
        let role = window.role(in: center)
        let menu = MailThreadMenu([thread.summary], role: role, in: center)
        let apply = { (change: MailThreadChange) in window.apply(change, in: center) }
        switch MailThreadTool.worded(in: role, trim: trim) {
        case .notSpam?:
            Button(L10n.string("Not spam")) { apply(.notSpam) }.designButton(.secondary)
        case .untrash?:
            Button(L10n.string("Move out of the Trash")) { apply(.untrash) }.designButton(.secondary)
        default:
            EmptyView()
        }
        DesignGlassBar {
            if menu.archives {
                DesignGlassTool(systemName: "archivebox", help: L10n.string("Archive")) { apply(.archived) }
            }
            if menu.deletes {
                DesignGlassTool(systemName: "trash", help: L10n.string("Delete")) { apply(.trashed) }
            }
            if menu.moves {
                DesignGlassTool(systemName: "folder", help: L10n.string("Move to…"), isOn: isMoving) { isMoving.toggle() }
                    .popover(isPresented: $isMoving, arrowEdge: .bottom) {
                        MailMoveList(keys: [thread.summary.id], center: center, window: window, offersSpam: menu.reportsSpam) {
                            isMoving = false
                        }
                    }
            }
            Menu {
                MailThreadMenuItems(thread: thread.summary, center: center, window: window,
                                    openOriginal: thread.webURL.map { url in { actions.openOriginal(url) } })
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(DesignGlassToolStyle())
            .fixedSize()
            .help(L10n.string("More"))
            .accessibilityLabel(L10n.string("More"))
        }
        .fixedSize()
    }

    @ViewBuilder private func composeTools(_ composition: MailComposition) -> some View {
        let isGoing = window.sendsAt != nil || window.isSending
        if trim.showsStatus {
            if window.isSaving {
                status(L10n.string("Saving…"))
            } else if composition.draftID != nil {
                status(L10n.string("Saved to Drafts"))
            }
        }
        DesignGlassBar {
            DesignGlassTool(systemName: "paperclip", help: L10n.string("Attach files…")) {
                MailAttachmentPicker.choose(for: window)
            }
            DesignGlassTool(systemName: "trash", help: L10n.string("Discard message")) { window.discard(in: center) }
            DesignGlassTool(systemName: "xmark", help: L10n.string("Close and keep as draft")) { window.close(in: center) }
        }
        .fixedSize()
        .disabled(isGoing)
        Button { window.send(in: center) } label: {
            if !trim.showsWords {
                Label(L10n.string("Send"), systemImage: "paperplane.fill").labelStyle(.iconOnly)
            } else {
                Label(L10n.string("Send"), systemImage: "paperplane.fill")
            }
        }
        .help(L10n.string("Send"))
        .designButton(.primary)
        .keyboardShortcut(MacShortcut.sendMail.binding)
        .disabled(isGoing)
    }

    private func status(_ text: String) -> some View {
        Text(text)
            .font(.parity(.caption, scale: scale))
            .foregroundStyle(ParityTheme.text2)
            .lineLimit(1)
            .fixedSize()
    }
}

@MainActor
enum MailAttachmentPicker {
    static func choose(for window: MailWindowState) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            let chosen = window.composition?.attachments ?? []
            window.composition?.attachments = chosen + panel.urls.filter { !chosen.contains($0) }
        }
    }
}
