/// The row ↑ or ↓ moves a list's selection to, over the rows as listed (a row a provider repeated
/// across pages counts once). A stale selection starts before the first row for Down and after the
/// last row for Up, and the selection wraps.
enum ListKeyboardNavigation {
    static func target<ID: Hashable>(in listedIDs: [ID], from selectedID: ID?, by offset: Int) -> ID? {
        var seen = Set<ID>()
        let ids = listedIDs.filter { seen.insert($0).inserted }
        guard !ids.isEmpty, offset != 0 else { return nil }
        let startingIndex = selectedID.flatMap { ids.firstIndex(of: $0) } ?? (offset > 0 ? -1 : ids.count)
        let index = (startingIndex + offset) % ids.count
        return ids[index >= 0 ? index : index + ids.count]
    }
}
