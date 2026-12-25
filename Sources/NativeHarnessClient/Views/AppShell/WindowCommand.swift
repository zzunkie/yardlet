struct WindowCommand: Equatable {
    let owner: AnyHashable
    let perform: () -> Void

    func callAsFunction() { perform() }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.owner == rhs.owner }
}

@propertyWrapper
struct CommandAction<Action>: Equatable {
    var wrappedValue: Action

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

@propertyWrapper
struct OfferedCommandAction<Action>: Equatable {
    var wrappedValue: Action?

    static func == (lhs: Self, rhs: Self) -> Bool { (lhs.wrappedValue == nil) == (rhs.wrappedValue == nil) }
}

extension SessionRailWindowState: Equatable {
    nonisolated static func == (lhs: SessionRailWindowState, rhs: SessionRailWindowState) -> Bool { lhs === rhs }
}
