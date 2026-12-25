import SwiftUI
import Observation

enum TranscriptRestoreRequest: Equatable {
    case anchor(String)
    case offset(CGFloat)
    case latest
}

struct TranscriptReadingAnchors {
    let start: () -> TranscriptReadingBookmark
    let resolve: (TranscriptReadingBookmark) -> TranscriptReadingBookmark?
}

@MainActor @Observable
final class TranscriptReadingTracker {
    private static let reach: CGFloat = 1_600
    private(set) var request: TranscriptRestoreRequest?
    private(set) var anchorRevision = 0
    private(set) var visibleAnchorID: String?
    @ObservationIgnored var rowFrame: ((String) -> CGRect?)?
    @ObservationIgnored private var visibleItemIDs: Set<String>?
    @ObservationIgnored private var itemIDs: [String] = []
    @ObservationIgnored private var record: TranscriptReadingPosition?
    @ObservationIgnored private var pending: TranscriptReadingBookmark?
    @ObservationIgnored private var deferred: TranscriptReadingBookmark?
    @ObservationIgnored private var viewport = CGSize.zero
    @ObservationIgnored private var contentHeight: CGFloat = 0
    @ObservationIgnored private var offset: CGFloat = 0
    @ObservationIgnored private var followsLatest = true
    @ObservationIgnored private var wasHidden = false
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var bookmarkWhenHidden: TranscriptReadingBookmark?
    @ObservationIgnored private var geometryTask: Task<Void, Never>?
    @ObservationIgnored private var anchorAttempts = 0
    @ObservationIgnored private var needsCapture = false
    @ObservationIgnored private var readerMovedAt: Date?

    var isRestoring: Bool { pending != nil }

    var isReaderScrolling: Bool {
        readerMovedAt.map { Date().timeIntervalSince($0) < 0.1 } ?? false
    }

    func start(record: TranscriptReadingPosition?, itemIDs: [String],
               startingAt bookmark: TranscriptReadingBookmark? = nil,
               resolve: ((TranscriptReadingBookmark) -> TranscriptReadingBookmark?)? = nil) {
        guard !hasStarted else { return }
        hasStarted = true
        self.record = record
        self.itemIDs = itemIDs
        let saved = bookmark ?? record?.bookmark ?? .init()
        followsLatest = saved.followsLatest
        let target: TranscriptReadingBookmark? = if saved.followsLatest { nil }
            else if let resolve { resolve(saved) } else { saved }
        if let target, let id = target.anchorID, itemIDs.contains(id) {
            pending = target
            request = .anchor(id)
        } else {
            if resolve != nil, !saved.followsLatest { deferred = saved }
            followsLatest = true
            request = .latest
        }
        scheduleGeometry()
    }

    func hide() {
        guard hasStarted else { return }
        bookmarkWhenHidden = record?.bookmark ?? .init()
    }

    func resumes(record: TranscriptReadingPosition?) -> Bool {
        guard hasStarted, let hidden = bookmarkWhenHidden else { return false }
        bookmarkWhenHidden = nil
        if record === self.record, (record?.bookmark ?? .init()) == hidden { return true }
        hasStarted = false
        pending = nil
        deferred = nil
        return false
    }

    func updateItems(_ ids: [String], resolve: ((TranscriptReadingBookmark) -> TranscriptReadingBookmark?)? = nil) {
        itemIDs = ids
        let retained = Set(ids)
        if let resolve {
            if let saved = deferred, let target = resolve(saved), let id = target.anchorID, retained.contains(id) {
                deferred = nil
                restore(target, at: id)
                return
            }
            if !followsLatest, let saved = pending ?? record?.bookmark, !saved.followsLatest,
               let anchor = saved.anchorID, !retained.contains(anchor),
               let target = resolve(saved), let id = target.anchorID, retained.contains(id) {
                restore(target, at: id)
                return
            }
        }
        if let id = pending?.anchorID, !retained.contains(id) { followLatest() }
    }

    func updateVisibleItems(_ ids: [String]) {
        visibleItemIDs = Set(ids)
        if !followsLatest, pending == nil { needsCapture = true }
        scheduleGeometry()
    }

    func observe(offset: CGFloat, height: CGFloat, viewport newViewport: CGSize,
                 followsLatest: Bool, userDriven: Bool) {
        guard newViewport.width >= 80, newViewport.height >= 60, height > 0 else {
            wasHidden = true
            return
        }
        let reflowed = viewport != .zero && (viewport != newViewport || wasHidden)
        viewport = newViewport
        contentHeight = height
        self.offset = offset
        self.followsLatest = followsLatest
        wasHidden = false
        if userDriven {
            readerMovedAt = Date()
            cancelRestoration()
            needsCapture = true
            deferred = nil
        }
        if pending == nil, reflowed, !followsLatest, !userDriven,
           let saved = record?.bookmark, !saved.followsLatest,
           let id = saved.anchorID, itemIDs.contains(id) {
            pending = saved
            anchorAttempts = 0
            if frameInViewport(id) == nil { request = .anchor(id) }
        }
        scheduleGeometry()
    }

    private func frameInViewport(_ id: String) -> CGRect? {
        guard let frame = rowFrame?(id)?.offsetBy(dx: 0, dy: -offset), frame.maxY >= 0,
              frame.minY <= Self.reach
        else { return nil }
        return frame
    }

    func settleGeometry() {
        guard hasStarted, !wasHidden, viewport.width >= 80, viewport.height >= 60 else { return }
        if let saved = pending, let id = saved.anchorID, let frame = frameInViewport(id) {
            let fraction = saved.fraction.isFinite ? min(max(-1, saved.fraction), 1) : 0
            let delta = frame.minY + frame.height * fraction
            let desired = offset + delta
            let maximum = max(0, contentHeight - viewport.height)
            let target = min(max(0, desired), maximum)
            let knownBoundary = (desired <= 0 && id == itemIDs.first && frame.minY >= 0)
                || (desired >= maximum && id == itemIDs.last && frame.maxY <= viewport.height)
            if abs(desired - target) >= 2, !knownBoundary {
                locateAnchor(id)
            } else if abs(target - offset) < 2 {
                pending = nil
                request = nil
                record?.bookmark = saved
                read(id)
            } else {
                request = .offset(target)
            }
            return
        }
        if let id = pending?.anchorID {
            locateAnchor(id)
            return
        }
        if followsLatest {
            if deferred == nil { record?.bookmark = .init() }
            read(itemIDs.last)
            needsCapture = false
        } else if needsCapture, let bookmark = Self.bookmark(
            offset: 0, itemIDs: itemIDs.lazy.filter { self.visibleItemIDs?.contains($0) ?? true },
            frame: frameInViewport) {
            record?.bookmark = bookmark
            read(bookmark.anchorID)
            needsCapture = false
        }
    }

    private func read(_ id: String?) {
        if visibleAnchorID != id { visibleAnchorID = id }
    }

    func cancelRestoration() {
        pending = nil
        request = nil
        anchorAttempts = 0
    }

    func followLatest() {
        pending = nil
        deferred = nil
        followsLatest = true
        record?.bookmark = .init()
        read(itemIDs.last)
        request = .latest
    }

    static func bookmark(offset: CGFloat, itemIDs: some Sequence<String>,
                         frame: (String) -> CGRect?) -> TranscriptReadingBookmark? {
        var place: (id: String, frame: CGRect)?
        for id in itemIDs {
            guard let frame = frame(id) else { continue }
            place = (id, frame)
            if frame.maxY > offset { break }
        }
        guard let (id, frame) = place, frame.height > 0 else { return nil }
        let fraction = min(max(-1, (offset - frame.minY) / frame.height), 1)
        return TranscriptReadingBookmark(anchorID: id,
            fraction: (fraction * 1_000_000).rounded() / 1_000_000, followsLatest: false)
    }

    private func restore(_ target: TranscriptReadingBookmark, at id: String) {
        pending = target
        followsLatest = false
        anchorAttempts = 0
        request = .anchor(id)
        anchorRevision += 1
    }

    private func locateAnchor(_ id: String) {
        guard anchorAttempts < 8 else {
            cancelRestoration()
            return
        }
        anchorAttempts += 1
        request = .anchor(id)
        anchorRevision += 1
    }

    private func scheduleGeometry() {
        geometryTask?.cancel()
        geometryTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            self?.settleGeometry()
        }
    }
}
