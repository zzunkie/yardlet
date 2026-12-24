import UWP
import WinUI

@MainActor
final class DiffLinesHead {
    let view = Border()
    private let gutters = [ColumnDefinition(), ColumnDefinition()]

    init() {
        let columns = Grid()
        for column in gutters { columns.columnDefinitions.append(column) }
        SidebarStyle.columns(columns, [SidebarStyle.star])
        for (index, name) in ["Old", "New", "Changes"].enumerated() {
            let word = ComposerParts.label(L10n.string(name), size: ConversationStyle.captionSize, weight: 400)
            word.horizontalAlignment = index == 2 ? .left : .center
            if index == 2 { word.margin = Thickness(left: 10, top: 0, right: 8, bottom: 0) }
            try? Grid.setColumn(word, Int32(index))
            columns.children.append(word)
        }
        view.padding = Thickness(left: 0, top: 5, right: 0, bottom: 5)
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        view.child = columns
    }

    func fit(_ gutter: Double) {
        for column in gutters { column.width = SidebarStyle.pixels(gutter) }
    }
}
