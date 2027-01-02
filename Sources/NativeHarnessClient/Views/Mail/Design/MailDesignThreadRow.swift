import AppKit
import SwiftUI

struct MailDesignListRow: View {
    let thread: MailThreadSummary
    let center: MailboxCenter
    let window: MailWindowState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let account = center.account(thread.id.accountID)
        let showsAccount = center.accounts.count > 1 && window.mailbox.accountID == nil
        let picks = window.picks
        MailDesignThreadRow(
            thread: thread, me: account?.address, account: showsAccount ? account : nil,
            tint: MailAccountTint.color(of: thread.id.accountID, in: center, colorScheme),
            isSetAside: window.role(of: thread, in: center)?.isSetAside == true, isSelected: !picks.isActive && window.selection == thread.id,
            isPicked: picks.isActive ? picks.contains(thread.id) : nil,
            menu: MailThreadMenu([thread], in: window, center),
            onClick: { window.click(thread.id, as: $0, in: center) },
            onChange: { window.apply($0, to: [thread.id], in: center) })
            .contextMenu { MailThreadMenuItems(threads: window.targets(of: thread, in: center), center: center, window: window) }
            .onDrag {
                MailDrag.begin(window.dragging, window.carry(window.targets(of: thread, in: center), in: center),
                               as: .yardletMailReference)
            } preview: {
                let moving = window.targets(of: thread, in: center)
                MailDragPreview(title: moving.count > 1 ? MailDesignSelection.title(moving.count)
                                : MailText.senders(thread, me: account?.address))
            }
    }
}

struct MailDesignThreadRow: View {
    let thread: MailThreadSummary
    let me: String?
    let account: MailAccount?
    var tint: Color = ParityTheme.text2
    var isSetAside = false
    let isSelected: Bool
    var isPicked: Bool?
    var menu: MailThreadMenu?
    let onClick: (MailListClick) -> Void
    var onChange: (MailThreadChange) -> Void = { _ in }
    @State var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let sender = MailText.senders(thread, me: me)
        Button { onClick(Self.click(NSApp.currentEvent?.modifierFlags ?? [])) } label: { face(sender) }
            .buttonStyle(.plain)
            .parityPointer()
            .overlay(alignment: .topTrailing) {
                if showsQuickActions, let menu { quickActions(menu) }
            }
            .onHover { isHovering = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(sender)
            .accessibilityValue(MailThreadRow.accessibilityValue(thread, account: account))
            .accessibilityAddTraits(isSelected || isPicked == true ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { onClick(.open) }
            .accessibilityActions {
                if let menu {
                    if menu.archives { Button(L10n.string("Archive")) { onChange(.archived) } }
                    if menu.deletes { Button(L10n.string("Delete")) { onChange(.trashed) } }
                }
            }
    }

    private var showsQuickActions: Bool { isHovering && isPicked == nil && menu != nil }

    static func click(_ flags: NSEvent.ModifierFlags) -> MailListClick {
        flags.contains(.shift) ? .extend : flags.contains(.command) ? .toggle : .open
    }

    private func face(_ sender: String) -> some View {
        HStack(spacing: 10) {
            if let isPicked {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15 * scale))
                    .foregroundStyle(isPicked ? ParityTheme.text : ParityTheme.text2)
            }
            VStack(alignment: .leading, spacing: 3 * scale) {
                HStack(spacing: 6 * scale) {
                    Text(sender)
                        .font(.parity(.control, weight: thread.isUnread ? .semibold : .regular, scale: scale))
                    if thread.isUnread {
                        Circle().fill(ParityTheme.accent).frame(width: 6 * scale, height: 6 * scale)
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 6 * scale) {
                        if thread.isStarred { mark("star.fill") }
                        if thread.hasAttachments { mark("paperclip") }
                        Text(MailText.listTime(thread.date))
                            .font(.parity(.caption, scale: scale).monospacedDigit())
                            .foregroundStyle(ParityTheme.text2)
                            .fixedSize()
                    }
                    .opacity(showsQuickActions ? 0 : 1)
                }
                HStack(spacing: 4) {
                    if thread.hasDraft {
                        Text(L10n.string("Draft"))
                            .font(.parity(.control, weight: .semibold, scale: scale))
                    }
                    Text(MailText.subject(thread.subject))
                        .font(.parity(.control, weight: thread.isUnread ? .medium : .regular, scale: scale))
                }
                HStack(spacing: 8) {
                    Text(thread.snippet).foregroundStyle(ParityTheme.text2)
                    if let account {
                        Spacer(minLength: 0)
                        Text(account.shortName).fontWeight(.medium).foregroundStyle(tint).layoutPriority(1)
                    }
                }
                .font(.parity(.caption, scale: scale))
            }
        }
        .lineLimit(1)
        .foregroundStyle(ParityTheme.text)
        .opacity(isSetAside ? 0.72 : 1)
        .padding(.horizontal, 11)
        .padding(.vertical, 9 * scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected || isPicked == true ? ParityTheme.selectedFill : isHovering ? ParityTheme.hoverFill : .clear,
                    in: RoundedRectangle(cornerRadius: ParityRadius.row + 2, style: .continuous))
        .contentShape(Rectangle())
    }

    private func mark(_ systemName: String) -> some View {
        Image(systemName: systemName).font(.parity(.caption, scale: scale)).foregroundStyle(ParityTheme.text2)
    }

    private func quickActions(_ menu: MailThreadMenu) -> some View {
        HStack(spacing: 0) {
            if menu.archives { quick("archivebox", L10n.string("Archive"), .archived) }
            if menu.deletes { quick("trash", L10n.string("Delete"), .trashed) }
            if menu.star != nil {
                quick(thread.isStarred ? "star.fill" : "star", L10n.string(thread.isStarred ? "Remove star" : "Star"),
                      .starred(!thread.isStarred))
            }
        }
        .padding(.horizontal, 3)
        .background(ParityTheme.raised, in: .capsule)
        .designFloating(in: Capsule(), isControl: true)
        .padding(.top, 4)
        .padding(.trailing, 6)
    }

    private func quick(_ systemName: String, _ help: String, _ change: MailThreadChange) -> some View {
        DesignIconButton(systemName: systemName, help: help, size: DesignMailMetrics.chip) { onChange(change) }
    }
}
