import Foundation

extension RemotePageDetail {
    @concurrent nonisolated static func read(_ picture: Data, as grid: RemotePageGrid) async -> RemotePageDetail? {
        guard let pixels = try? await WindowsPixels.upright(picture, size: (grid.columns, grid.rows)) else { return nil }
        return RemotePageDetail(bytes: pixels.bytes, width: pixels.width, height: pixels.height)
    }
}

@MainActor
final class RemoteSharpPage {
    enum Change: Equatable {
        case none, whole, parts([RemotePagePart])

        var parts: [RemotePagePart] {
            if case let .parts(parts) = self { parts } else { [] }
        }

        var isLarge: Bool { self == .whole || parts.share >= RemoteSharpPage.leastLarge }
    }

    static let most = 0.6
    nonisolated static let leastLarge = 0.1
    static let patience: Duration = .milliseconds(700)
    static let calm: Duration = .milliseconds(500)
    static let longest: Duration = .milliseconds(1_500)
    private var page: (frame: RemoteBrowserModel.Frame, steps: Int?, details: [RemotePageGrid: RemotePageDetail])?
    private var places: [RemotePagePart] = []
    private var wholeChanges = 0
    private var held: (number: Int, since: ContinuousClock.Instant)?
    private var movement: (began: ContinuousClock.Instant, last: ContinuousClock.Instant)?

    var frame: RemoteBrowserModel.Frame? { page?.frame }

    func shown(_ frame: RemoteBrowserModel.Frame) {
        page = (frame, RemotePictureGrade.steps(in: frame.image), [:])
        places = []
        settle()
    }

    func forget() {
        page = nil
        places = []
        movement = nil
        settle()
    }

    func settle() {
        wholeChanges = 0
        held = nil
    }

    func rest(before frame: RemoteBrowserModel.Frame, now: ContinuousClock.Instant = .now) -> Duration? {
        let began = movement.flatMap { now - $0.last < Self.calm ? $0.began : nil } ?? now, first = held ?? (frame.number, now)
        movement = (began, now)
        held = first
        let waited = now - first.since
        guard waited < Self.patience, first.number == frame.number || now - began < Self.longest else { return nil }
        return Self.patience - waited
    }

    func places(changedBy change: Change) -> [RemotePagePart] {
        places = change.parts.isEmpty ? [] : places.grown(by: change.parts)
        return places
    }

    func isShown(_ frame: RemoteBrowserModel.Frame) -> Bool {
        page.map {
            Self.areOfOnePage($0.frame, frame) && $0.frame.viewportWidth == frame.viewportWidth
                && $0.frame.viewportHeight == frame.viewportHeight && $0.frame.image == frame.image
        } ?? false
    }

    func isCoarser(_ frame: RemoteBrowserModel.Frame) -> Bool {
        guard let page, Self.areOfOnePage(page.frame, frame), let shown = page.steps,
              let steps = RemotePictureGrade.steps(in: frame.image) else { return false }
        return RemotePictureGrade.isCoarser(steps, than: shown)
    }

    func change(in frame: RemoteBrowserModel.Frame, hasBars: Bool) async -> Change {
        guard let page, wholeChanges < 2, Self.differOnlyInBars(page.frame, frame),
              hasBars || frame.viewportWidth <= page.frame.viewportWidth && frame.viewportHeight <= page.frame.viewportHeight
        else { return .whole }
        let (grid, newGrid) = RemotePageGrid.pair((page.frame.width, page.frame.height), (frame.width, frame.height))
        var known = page.details[grid]
        if known == nil { known = await RemotePageDetail.read(page.frame.image, as: grid) }
        guard let new = await RemotePageDetail.read(frame.image, as: newGrid), self.page?.frame == page.frame, let known
        else { return .whole }
        self.page?.details[grid] = known
        let parts = await Self.parts(of: new, changedSince: known)
        guard parts.share < Self.most else {
            wholeChanges += 1
            return .whole
        }
        let change: Change = parts.isEmpty ? .none : .parts(parts)
        wholeChanges = 0
        if !change.isLarge { settle() }
        return change
    }

    @concurrent private nonisolated static func parts(
        of new: RemotePageDetail, changedSince page: RemotePageDetail
    ) async -> [RemotePagePart] {
        new.parts(changedSince: page)
    }

    private static func areOfOnePage(_ one: RemoteBrowserModel.Frame, _ other: RemoteBrowserModel.Frame) -> Bool {
        one.tabID == other.tabID && one.isLive == other.isLive
    }

    private static func differOnlyInBars(_ one: RemoteBrowserModel.Frame, _ other: RemoteBrowserModel.Frame) -> Bool {
        let wider = one.viewportWidth - other.viewportWidth, higher = one.viewportHeight - other.viewportHeight
        guard areOfOnePage(one, other), wider * higher >= 0, one.viewportWidth > 0, other.viewportWidth > 0,
              max(abs(wider), abs(higher)) <= RemoteTabBridge.widestScrollBar else { return false }
        let scale = Double(one.width) / one.viewportWidth, otherScale = Double(other.width) / other.viewportWidth
        return abs(scale - otherScale) <= scale * 0.003
    }
}
