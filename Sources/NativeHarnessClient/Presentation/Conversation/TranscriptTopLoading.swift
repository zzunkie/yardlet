import Foundation

struct TranscriptTopLoading: Equatable {
    static let reach: CGFloat = 160

    private(set) var inFlight: String?
    private var isArmed = true

    mutating func readerBeganScrolling() {
        isArmed = true
    }

    mutating func shouldLoad(offset: CGFloat, userDriven: Bool, key: String?) -> Bool {
        if let inFlight, inFlight != key {
            self.inFlight = nil
            isArmed = false
        }
        if offset > Self.reach { isArmed = true }
        if offset > Self.reach * 4 { inFlight = nil }
        guard userDriven, let key, offset <= Self.reach, isArmed, inFlight == nil else { return false }
        inFlight = key
        isArmed = false
        return true
    }
}
