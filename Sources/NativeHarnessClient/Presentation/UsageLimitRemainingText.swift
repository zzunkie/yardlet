import Foundation
import YardletRemote

extension UsageLimitRemaining {
    var text: String {
        isUnderOnePercent ? L10n.string("< 1% remaining") : L10n.format("%.0f%% remaining", Double(percent))
    }

    func warning(limit name: String) -> String {
        isUnderOnePercent ? L10n.format("%@ has less than 1%% remaining", name)
            : L10n.format("%1$@ has %2$lld%% remaining", name, Int64(percent))
    }
}

extension AccountUsageMetric {
    var remaining: UsageLimitRemaining? { usedFraction.map(UsageLimitRemaining.init(usedFraction:)) }

    var shownDetail: String { remaining?.text ?? detail }
}
