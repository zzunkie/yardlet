import Foundation
import YardletRemote

extension UsageLimitRemaining {
    var text: String {
        isUnderOnePercent ? String(localized: "< 1% remaining") : String(localized: "\(percent)% remaining")
    }

    func warning(limit name: String) -> String {
        isUnderOnePercent ? String(localized: "\(name) has less than 1% remaining")
            : String(localized: "\(name) has \(percent)% remaining")
    }
}
