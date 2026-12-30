import AppKit
import SwiftUI

struct ConversationLiveWorkLine<Cell: View>: View {
    let live: ConversationLiveWork
    let startedAt: Date?
    let onToggle: (Bool) -> Void
    let cell: (ConversationItem) -> Cell

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var firstObservedAt = Date()
    @State private var isOpen: Bool

    init(live: ConversationLiveWork, startsOpen: Bool, startedAt: Date?,
         onToggle: @escaping (Bool) -> Void, @ViewBuilder cell: @escaping (ConversationItem) -> Cell) {
        self.live = live
        self.startedAt = startedAt
        self.onToggle = onToggle
        self.cell = cell
        _isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !isOpen, let completedSummary = live.completedSummary, !live.items.isEmpty {
                Button(action: open) {
                    Text(completedSummary)
                        .font(.system(size: ConversationStatusLineFont.size * interfaceScale))
                        .foregroundStyle(ConversationDesign.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, minHeight: 24 * interfaceScale, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityLabel(completedSummary)
                .accessibilityValue(L10n.string("Collapsed"))
            }
            if live.items.isEmpty {
                label(isOpen: false)
            } else {
                HStack(alignment: .center, spacing: 2) {
                    Button {
                        isOpen.toggle()
                        onToggle(isOpen)
                    } label: {
                        label(isOpen: isOpen)
                    }
                    .buttonStyle(.plain)
                    .parityPointer()
                    .accessibilityValue(L10n.string(isOpen ? "Expanded" : "Collapsed"))
                    if !isOpen {
                        ConversationToolImageThumbnails(images: live.items.flatMap(\.toolPreviewImages))
                    }
                }
            }
            if !isOpen, let preview = live.thinkingPreview {
                if live.items.isEmpty {
                    LiveThinkingPreview(preview: preview)
                } else {
                    Button(action: open) {
                        LiveThinkingPreview(preview: preview)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .parityPointer()
                    .accessibilityValue(L10n.string("Collapsed"))
                }
            }
            if isOpen, !live.items.isEmpty {
                ConversationDesign.WorkList(isOutlined: true) {
                    ForEach(Array(live.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0, !ConversationDesign.opensWorkOnRule {
                            Rectangle().fill(ParityTheme.separator).frame(height: 1)
                        }
                        cell(item)
                            .padding(.horizontal, ConversationDesign.opensWorkOnRule ? 0 : 8)
                            .padding(.vertical, 2)
                    }
                }
            }
        }
        .onChange(of: ConversationWorkDisclosure.failures(in: live.items)) { seen, failed in
            if !failed.isSubset(of: seen) { isOpen = true }
        }
    }

    private func open() {
        isOpen = true
        onToggle(true)
    }

    private func label(isOpen: Bool) -> some View {
        EverySecond { now in
            let elapsed = BackgroundTasksProjection.elapsedText(since: startedAt ?? firstObservedAt, now: now)
            let detail = ConversationLiveWork.detail(steps: live.steps, elapsed: elapsed)
            HStack(alignment: .center, spacing: 6) {
                mark
                    .frame(width: 14 * interfaceScale, height: 14 * interfaceScale)
                ShimmeringText(text: live.activity.text, isShimmering: live.activity.isProviderWorking)
                    .foregroundStyle(live.activity.isWaitingOnPerson ? ConversationDesign.primary : ConversationDesign.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if !detail.isEmpty {
                    Text(verbatim: "· " + detail)
                        .foregroundStyle(ConversationDesign.tertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                if !live.items.isEmpty {
                    DisclosureCaret(isOpen: isOpen, size: 8 * interfaceScale)
                        .foregroundStyle(ConversationDesign.tertiary)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: ConversationStatusLineFont.size * interfaceScale))
            .frame(minHeight: 24 * interfaceScale)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel([live.activity.text, detail].filter { !$0.isEmpty }.joined(separator: ", "))
        }
    }

    @ViewBuilder
    private var mark: some View {
        switch live.activity.mark {
        case .thinking:
            Image(systemName: "brain")
                .font(.system(size: 11 * interfaceScale))
                .foregroundStyle(ConversationDesign.secondary)
                .accessibilityHidden(true)
        case .working:
            ConversationDesign.Spinner()
        case .waitingOnPerson:
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 11 * interfaceScale))
                .foregroundStyle(NewDesign.isOn ? AnyShapeStyle(ParityTheme.accent)
                                 : AnyShapeStyle(ConversationDesign.noticeInk(.orange)))
                .accessibilityHidden(true)
        case .reconnecting:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 11 * interfaceScale))
                .foregroundStyle(ConversationDesign.secondary)
                .accessibilityHidden(true)
        }
    }
}

private struct LiveThinkingPreview: View {
    let preview: ConversationLiveWork.ThinkingPreview

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.conversationStreamedText) private var streamedText

    private var excerpt: String? {
        let text = streamedText?.message(for: preview.itemID)?.text ?? preview.text
        return ConversationLiveWork.thinkingExcerpt(from: text)
    }

    var body: some View {
        if let excerpt {
            HStack(alignment: .top, spacing: ParitySpace.s8) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(ParityTheme.separator)
                    .frame(width: 2)
                Text(verbatim: excerpt)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ConversationDesign.secondary)
                    .lineSpacing(ParityTheme.proseLineSpacing * interfaceScale)
                    .lineLimit(3)
                    .truncationMode(.head)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 6 * interfaceScale)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct EverySecond<Content: View>: View {
    @ViewBuilder let content: (Date) -> Content
    @State private var now = Date()

    var body: some View {
        content(now)
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    now = Date()
                }
            }
    }
}

struct ShimmeringText: View {
    let text: String
    let isShimmering: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text)
            .overlay {
                if isShimmering, !reduceMotion {
                    ShimmerBand(color: .primary.opacity(0.85))
                        .mask(Text(text))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct ShimmerBand: NSViewRepresentable {
    let color: Color

    func makeNSView(context: Context) -> ShimmerBandView {
        ShimmerBandView()
    }

    func updateNSView(_ view: ShimmerBandView, context: Context) {
        view.color = color.resolve(in: context.environment).cgColor
    }
}

private final class ShimmerBandView: NSView {
    private static let sweepKey = "Yardlet.sweep"
    private let band = CAGradientLayer()
    private var sweepStart: CFTimeInterval?
    private var sweptWidth: CGFloat?

    var color: CGColor? {
        didSet { if color != oldValue { needsLayout = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
    }

    required init?(coder: NSCoder) { nil }

    override func makeBackingLayer() -> CALayer {
        let layer = CALayer()
        layer.addSublayer(band)
        return layer
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        band.colors = color.map { [$0.copy(alpha: 0) ?? $0, $0, $0.copy(alpha: 0) ?? $0] }
        band.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.45, height: bounds.height)
        CATransaction.commit()
        sweep()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sweep()
    }

    private func sweep() {
        let width = bounds.width
        guard window != nil, width > 0,
              width != sweptWidth || band.animation(forKey: Self.sweepKey) == nil else { return }
        let start = sweepStart ?? band.convertTime(CACurrentMediaTime(), from: nil)
        sweepStart = start
        sweptWidth = width
        let sweep = CABasicAnimation(keyPath: "transform.translation.x")
        sweep.fromValue = -width
        sweep.toValue = width * 1.2
        sweep.duration = 2
        sweep.repeatCount = .infinity
        sweep.beginTime = start
        band.add(sweep, forKey: Self.sweepKey)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
