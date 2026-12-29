struct StartingWindows<ID: Hashable> {
    let atOnce: [ID]
    private(set) var later: [ID]

    init(_ windows: [ID] = [], opensMaximized: (ID) -> Bool = { _ in false }) {
        let first = Set(windows.prefix(1) + windows.filter(opensMaximized))
        atOnce = windows.reversed().filter(first.contains)
        later = windows.filter { !first.contains($0) }
    }

    mutating func take(_ window: ID) -> Bool {
        guard let index = later.firstIndex(of: window) else { return false }
        later.remove(at: index)
        return true
    }

    mutating func stop() { later = [] }

    static func place(of number: Int, among open: [Int]) -> Int { open.firstIndex { $0 < number } ?? open.count }

    static func above(_ number: Int, among open: [Int]) -> Int? { open.filter { $0 < number }.max() ?? open.min() }
}
