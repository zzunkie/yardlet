extension SendShortcut {
    var sendSymbol: String { self == .return ? "↩" : "⌘↩" }
    var alternateSymbol: String { self == .return ? "⌘↩" : "⇧⌘↩" }
    var sendKeyName: String { self == .return ? "Return" : "Command-Return" }
    var alternateKeyName: String { self == .return ? "Command-Return" : "Shift-Command-Return" }
}
