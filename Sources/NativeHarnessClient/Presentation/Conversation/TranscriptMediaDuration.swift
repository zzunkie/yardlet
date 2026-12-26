import Foundation

enum TranscriptMediaDuration {
    static func text(_ seconds: Double) -> String {
        let total = Int(saturating: seconds.rounded())
        let hours = total / 3_600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
