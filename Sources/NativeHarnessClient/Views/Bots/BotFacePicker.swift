import AppKit
import SwiftUI

struct BotFacePicker: View {
    typealias Draw = @MainActor (String, BotCreatureStyle, BotFaceDrawingAgent) async throws -> Data

    let name: String
    var drawingAgents: [BotFaceDrawingAgent] = []
    var draw: Draw?
    var connect: (() -> Void)?
    var onCancel: () -> Void = {}
    var onUse: (BotFaceChoice) -> Void = { _ in }

    @State var tab: BotFacePickerTab
    @State var look: BotCreatureLook
    @State private var drawn: CGImage?
    @State private var drawnCrop = BotFaceCrop.face
    @State private var own: CGImage?
    @State private var ownCrop = BotFaceCrop.face
    @State private var drawing = BotFaceDrawing()
    @State private var agent: BotFaceDrawingAgent?
    @State private var drawTask: Task<Void, Never>?
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    static let width: CGFloat = 404
    static let paneHeight: CGFloat = 210

    init(name: String, start: BotFaceSource = .creature(.standard), tab: BotFacePickerTab = .pick,
         drawingAgents: [BotFaceDrawingAgent] = [], draw: Draw? = nil, connect: (() -> Void)? = nil,
         onCancel: @escaping () -> Void = {}, onUse: @escaping (BotFaceChoice) -> Void = { _ in }) {
        self.name = name
        self.drawingAgents = drawingAgents
        self.draw = draw
        self.connect = connect
        self.onCancel = onCancel
        self.onUse = onUse
        switch start {
        case let .creature(look):
            _tab = State(initialValue: tab)
            _look = State(initialValue: look)
        case let .image(files):
            _tab = State(initialValue: .own)
            _look = State(initialValue: .standard)
            _own = State(initialValue: BotFaceImages.image(at: files.full))
            _ownCrop = State(initialValue: files.crop)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            pane.frame(height: Self.paneHeight * interfaceScale, alignment: .top)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.string("Cancel")) {
                    drawTask?.cancel()
                    onCancel()
                }
                .designButton(.secondary)
                Button(L10n.string("Use this look")) { if let choice { onUse(choice) } }
                    .designButton(.primary)
                    .disabled(tab != .pick && pendingImage == nil)
            }
        }
        .foregroundStyle(ParityTheme.text)
        .padding(18)
        .frame(width: Self.width * interfaceScale)
        .designFloating(ParityRadius.surface + 4)
        .onDisappear { drawTask?.cancel() }
    }

    private var header: some View {
        HStack(spacing: 16) {
            preview(72, living: true)
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    preview(18, living: false)
                    Text(name)
                        .font(.parity(.control, weight: .semibold, scale: interfaceScale))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                DesignSegments(label: L10n.string("Look"), options: BotFacePickerTab.allCases, selection: $tab) { $0.title }
                    .fixedSize()
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var pane: some View {
        switch tab {
        case .pick:
            BotFacePickPane(look: $look)
        case .draw:
            BotFaceDrawPane(style: $look.style, drawing: $drawing, agent: $agent, image: $drawn, crop: $drawnCrop,
                            agents: drawingAgents, connect: connect, start: startDrawing)
        case .own:
            BotFaceOwnPane(image: $own, crop: $ownCrop)
        }
    }

    private var pendingImage: (image: CGImage, crop: BotFaceCrop)? {
        switch tab {
        case .pick: nil
        case .draw: drawn.map { ($0, drawnCrop) }
        case .own: own.map { ($0, ownCrop) }
        }
    }

    private var choice: BotFaceChoice? {
        if tab == .pick { return .creature(look) }
        guard let pending = pendingImage, let data = BotCreaturePaint.png(pending.image) else { return nil }
        return .image(data, crop: pending.crop)
    }

    @ViewBuilder private func preview(_ size: CGFloat, living: Bool) -> some View {
        let side = size * interfaceScale
        if let pending = pendingImage {
            let shown = BotFaceMedia.picksSmall(for: size)
                ? BotFaceImageScaler.cropped(pending.image, to: pending.crop, side: BotFaceMedia.smallSide) : pending.image
            Image(decorative: shown ?? pending.image, scale: 1).resizable().interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: side, height: side)
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else if living {
            BotLivingFaceView(source: .creature(look), size: side, animation: .continuous)
        } else {
            BotFaceView(source: .creature(look), size: side)
        }
    }

    private func startDrawing() {
        guard let draw, let agent = agent ?? drawingAgents.first, drawing.canStart else { return }
        let description = drawing.description, style = look.style
        drawing.phase = .drawing
        drawTask?.cancel()
        drawTask = Task { @MainActor in
            do {
                let data = try await draw(description, style, agent)
                guard !Task.isCancelled else { return }
                guard data.count <= BotFaceMedia.largestUpload,
                      let image = BotCreaturePaint.thumbnail(data, longestSide: BotFaceMedia.fullSide) else {
                    drawing.phase = .failed(BotFaceDrawing.failure(BotFaceDrawerError.noPicture))
                    return
                }
                drawn = image
                drawnCrop = .face
                drawing.phase = .idle
            } catch {
                if !Task.isCancelled { drawing.phase = .failed(BotFaceDrawing.failure(error)) }
            }
        }
    }
}
