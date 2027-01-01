import WinUI

struct DialogPlaces {
    enum Kind { case picture, markup }

    struct Place {
        let kind: Kind
        let window: UInt64
        fileprivate let number: Int
    }

    private var taken: [Place] = []
    private var count = 0

    mutating func take(_ kind: Kind, in window: UInt64) -> Place? {
        guard !taken.contains(where: { $0.kind == kind && $0.window == window }) else { return nil }
        count += 1
        let place = Place(kind: kind, window: window, number: count)
        taken.append(place)
        return place
    }

    mutating func leave(_ place: Place) {
        taken.removeAll { $0.number == place.number }
    }

    mutating func forget(_ window: UInt64) {
        taken.removeAll { $0.window == window }
    }
}

struct AskedOnce<Request: Equatable> {
    private var last: Request?

    init(after last: Request? = nil) {
        self.last = last
    }

    mutating func takes(_ request: Request) -> Bool {
        guard request != last else { return false }
        last = request
        return true
    }
}

@MainActor
enum WindowDialogs {
    private static var places = DialogPlaces()

    static func take(_ kind: DialogPlaces.Kind, over root: XamlRoot) -> DialogPlaces.Place? {
        places.take(kind, in: root.contentIslandEnvironment?.appWindowId.value ?? 0)
    }

    static func leave(_ place: DialogPlaces.Place) { places.leave(place) }

    static func open(over root: XamlRoot?) -> [ContentDialog] {
        guard let root, let popups = try? VisualTreeHelper.getOpenPopupsForXamlRoot(root) else { return [] }
        return popups.compactMap { $0?.child as? ContentDialog }
    }

    static func isQuestion(_ content: Any?) -> Bool {
        if let lines = content as? StackPanel {
            return lines.children.allSatisfy { $0 is TextBlock || ($0 as? CheckBox)?.name == TaskDeleteQuestion.choiceName }
        }
        return content == nil || content is String || content is TextBlock
    }

    static func cancelQuestion(over root: XamlRoot) {
        guard !DialogLeaving.holdsTyping else { return }
        for dialog in open(over: root) where isQuestion(dialog.content) { try? dialog.hide() }
    }

    static func end(in window: UInt64, over root: XamlRoot?) {
        for dialog in open(over: root) { try? dialog.hide() }
        places.forget(window)
        FeedbackDialog.windowEnds(window)
    }
}
