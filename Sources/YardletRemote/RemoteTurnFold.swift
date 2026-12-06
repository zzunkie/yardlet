public enum RemoteTurnFold {
    public enum Row: Equatable, Sendable {
        case item(RemoteItem)
        case fold(after: String)

        public var id: String {
            switch self {
            case let .item(item): item.id
            case let .fold(message): "fold:" + message
            }
        }
    }

    public static func rows(_ items: [RemoteItem], folds: Bool, opened: Set<String> = []) -> [Row] {
        guard folds else { return items.map(Row.item) }
        var hidesWork: Set<String> = []
        var message: String?
        var pastHeader = false
        for item in items {
            if item.kind == .turn { pastHeader = true }
            if pastHeader, partsFold(item) { message = item.id }
            if item.inWork == true, let message { hidesWork.insert(message) }
        }
        var rows: [Row] = []
        message = nil
        pastHeader = false
        for item in items {
            if item.kind == .turn { pastHeader = true }
            if pastHeader, partsFold(item) {
                message = item.id
                rows.append(.item(item))
                if hidesWork.contains(item.id) { rows.append(.fold(after: item.id)) }
            } else if item.inWork != true || message.map(opened.contains) == true {
                rows.append(.item(item))
            }
        }
        return rows
    }

    private static func partsFold(_ item: RemoteItem) -> Bool {
        (item.kind == .user || item.kind == .assistant) && item.inWork != true
    }
}
