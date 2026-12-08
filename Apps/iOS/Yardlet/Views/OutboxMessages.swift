import SwiftUI
import UIKit
import YardletMobileCore
import YardletRemote

struct OutboxMessageView: View {
    let row: MobileOutboxRow
    let outbox: MobileOutbox
    let session: HostSession
    @State private var editingText: String?

    private var problem: Bool { row.phase == .failed || row.phase == .unsure }

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 4) {
                Menu {
                    actions
                } label: {
                    bubble
                }
                .foregroundStyle(YardletPalette.onSurface)
                .accessibilityHint(Text("Queued message actions"))
                status
                if row.phase == .failed, let failure = row.message.failure {
                    Text(failureLine(failure))
                        .font(.caption)
                        .foregroundStyle(YardletPalette.onSurfaceVariant)
                        .multilineTextAlignment(.trailing)
                }
                if row.phase == .stale {
                    HStack(spacing: 16) {
                        Button("Cancel") { outbox.cancel(row.id) }
                        Button("Send Now") { outbox.sendNow(row.id) }
                            .fontWeight(.semibold)
                    }
                    .font(.footnote)
                    .padding(.top, 2)
                }
            }
        }
        .alert("Edit Message", isPresented: Binding(get: { editingText != nil }, set: { if !$0 { editingText = nil } })) {
            TextField("Message", text: Binding(get: { editingText ?? "" }, set: { editingText = $0 }), axis: .vertical)
            Button("Save") {
                let text = editingText ?? ""
                editingText = nil
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                if !outbox.edit(row.id, text: text) {
                    session.commandError = String(localized: "It's already on its way and can't be changed.")
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch row.phase {
        case .stale:
            Button {
                outbox.sendNow(row.id)
            } label: {
                Label("Send Now", systemImage: "arrow.up")
            }
        case .unsure, .failed:
            Button {
                outbox.sendNow(row.id)
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
        case .waiting, .sending:
            EmptyView()
        }
        if row.editable {
            Button {
                editingText = row.message.text
            } label: {
                Label("Edit Message", systemImage: "pencil")
            }
        }
        Button {
            UIPasteboard.general.string = row.message.text
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
        }
        Button(role: .destructive) {
            outbox.cancel(row.id)
        } label: {
            Label("Remove", systemImage: "trash")
        }
    }

    private var bubble: some View {
        ConversationText(row.message.text)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(YardletPalette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(problem ? YardletPalette.error : YardletPalette.outline,
                                  style: StrokeStyle(lineWidth: 1, dash: row.phase == .waiting || row.phase == .stale ? [4, 3] : []))
            )
            .opacity(problem ? 1 : 0.8)
    }

    private var status: some View {
        HStack(spacing: 4) {
            switch row.phase {
            case .sending:
                ProgressView().controlSize(.mini)
            case .unsure, .failed:
                Image(systemName: "exclamationmark.circle")
            case .waiting, .stale:
                Image(systemName: "clock")
            }
            Text(statusLine)
        }
        .font(.caption)
        .foregroundStyle(problem ? YardletPalette.error : YardletPalette.onSurfaceVariant)
        .padding(.trailing, 4)
    }

    private var statusLine: String {
        switch row.phase {
        case .waiting: String(localized: "Waiting to send · goes when \(session.name) is reached")
        case .sending: String(localized: "Sending")
        case .stale: String(localized: "Written over 12 hours ago. Send it now?")
        case .unsure: String(localized: "Couldn't confirm \(session.name) got it. Check before sending it again.")
        case .failed: String(localized: "Not sent")
        }
    }

    private func failureLine(_ error: RemoteError) -> String {
        if error.code == .notFound { return String(localized: "The task was archived or deleted.") }
        return HostSession.message(for: error, host: session.name)
    }
}
