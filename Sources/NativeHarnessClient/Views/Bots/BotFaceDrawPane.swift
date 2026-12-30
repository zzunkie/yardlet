import SwiftUI

struct BotFaceDrawPane: View {
    @Binding var style: BotCreatureStyle
    @Binding var drawing: BotFaceDrawing
    @Binding var agent: BotFaceDrawingAgent?
    @Binding var image: CGImage?
    @Binding var crop: BotFaceCrop
    let agents: [BotFaceDrawingAgent]
    let connect: (() -> Void)?
    let start: () -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        if agents.isEmpty { unavailable } else { pane }
    }

    private var chosen: BotFaceDrawingAgent? { agent ?? agents.first }

    private var pane: some View {
        VStack(alignment: .leading, spacing: 12) {
            DesignSegments(label: L10n.string("Style"), options: BotCreatureStyle.allCases, selection: $style) { $0.title }
            HStack(alignment: .top, spacing: 14) {
                canvas
                VStack(alignment: .leading, spacing: 9) {
                    TextField(L10n.string("What should it look like?"), text: $drawing.description, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.parity(.control, scale: interfaceScale))
                        .lineLimit(3...4)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, minHeight: 64 * interfaceScale, alignment: .topLeading)
                        .background(ParityTheme.well, in: .rect(cornerRadius: 10, style: .continuous))
                        .accessibilityLabel(L10n.string("Description of the picture"))
                    agentLine
                    HStack(spacing: 8) {
                        Button(image == nil ? L10n.string("Draw") : L10n.string("Draw again"), action: start)
                            .designButton(.secondary, height: 28)
                            .disabled(!drawing.canStart)
                        if drawing.phase == .drawing {
                            ProgressView().controlSize(.small).accessibilityLabel(L10n.string("Drawing"))
                        }
                    }
                    if case let .failed(reason) = drawing.phase {
                        Text(reason)
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(ParityTheme.statusBad)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder private var canvas: some View {
        if let image {
            BotFaceCropFrame(image: image, crop: $crop, side: 132 * interfaceScale)
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ParityTheme.well)
                .frame(width: 132 * interfaceScale, height: 132 * interfaceScale)
                .overlay {
                    Image(systemName: "paintbrush.pointed")
                        .font(.system(size: 22 * interfaceScale, weight: .regular))
                        .foregroundStyle(ParityTheme.text2)
                }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var agentLine: some View {
        if let chosen {
            let label = HStack(spacing: 6) {
                HarnessIdentityIcon(harness: HarnessKind(rawValue: chosen.harnessID), size: 14 * interfaceScale)
                Text(BotFaceDrawing.agentLabel(chosen, among: agents)).lineLimit(1).truncationMode(.tail)
                if agents.count > 1 {
                    Image(systemName: "chevron.down").font(.system(size: 8 * interfaceScale, weight: .bold))
                }
            }
            .font(.parity(.caption, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text2)
            if agents.count > 1 {
                Menu {
                    ForEach(agents, id: \.self) { item in
                        Button(BotFaceDrawing.agentLabel(item, among: agents)) { agent = item }
                    }
                } label: { label }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(L10n.string("Agent that draws"))
            } else {
                label
            }
        }
    }

    static var drawingHarnesses: String {
        let names = HarnessCatalog.builtIns.filter(\.bot.drawsImages).map(\.shortName)
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return L10n.format("%1$@ or %2$@", names.dropLast().joined(separator: ", "), last)
    }

    private var unavailable: some View {
        VStack(spacing: 8) {
            Text(L10n.string("No connected agent can draw pictures"))
                .font(.parity(.control, weight: .medium, scale: interfaceScale))
                .multilineTextAlignment(.center)
            Text(L10n.format("Connect %@ to draw a look. Drawing uses that account’s limits.", Self.drawingHarnesses))
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .multilineTextAlignment(.center)
            if let connect {
                Button(L10n.string("Connect…"), action: connect).designButton(.secondary, height: 28).padding(.top, 4)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ParityTheme.well, in: .rect(cornerRadius: 12, style: .continuous))
    }
}
