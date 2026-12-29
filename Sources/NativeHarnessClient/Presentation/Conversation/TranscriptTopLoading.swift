import Foundation

struct TranscriptTopLoading: Equatable {
    static let reach: CGFloat = 160

    private(set) var inFlight: String?
    private var isArmed = true
    private var isReaderScrolling = false

    static func reach(ahead viewport: CGFloat) -> CGFloat { max(reach, viewport * 2) }

    mutating func loadEnded(at key: String?) {
        guard let inFlight, inFlight == key else { return }
        self.inFlight = nil
        isArmed = false
    }

    mutating func readerBeganScrolling() {
        isArmed = true
    }

    mutating func scrolled(byReader: Bool, goesOn: Bool) {
        if byReader, !isReaderScrolling { readerBeganScrolling() }
        isReaderScrolling = goesOn && (isReaderScrolling || byReader)
    }

    mutating func shouldLoad(offset: CGFloat, reach: CGFloat = TranscriptTopLoading.reach, userDriven: Bool, key: String?) -> Bool {
        if let inFlight, inFlight != key {
            self.inFlight = nil
            isArmed = false
        }
        if offset > reach { isArmed = true }
        if offset > reach + Self.reach * 3 { inFlight = nil }
        guard userDriven, let key, offset <= reach, isArmed, inFlight == nil else { return false }
        inFlight = key
        isArmed = false
        return true
    }
}
