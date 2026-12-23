struct ActivityViewToggle {
    var isOn: Bool
    var needsAttention: Bool
    var toggle: () -> Void

    var accessibilityLabel: String {
        if isOn { return L10n.string("Turn off activity view") }
        return L10n.string(needsAttention ? "View activity, needs attention" : "View activity")
    }

    var help: String { Self.title(isShown: isOn) }

    static func title(isShown: Bool) -> String {
        L10n.string(isShown ? "Turn off activity view" : "View activity")
    }
}
