import Foundation

struct TranscriptPicturePlacement {
    struct Item {
        let natural: CGSize
        let scales: Bool
        var aspect: CGFloat { natural.width / max(natural.height, 1) }
    }

    static let spacing: CGFloat = 8
    static let maximumHeight: CGFloat = 480
    static let maximumHeightOfSeveral: CGFloat = 240
    static let minimumRowHeight: CGFloat = 140

    var spacing = Self.spacing
    var maximumHeight: CGFloat
    var minimumHeight = Self.minimumRowHeight

    static func maximumHeight(isOneOfSeveral: Bool) -> CGFloat { isOneOfSeveral ? maximumHeightOfSeveral : maximumHeight }

    func frames(_ items: [Item], width: CGFloat) -> [CGRect] {
        var rows: [[Int]] = []
        var row: [Int] = []
        for index in items.indices {
            if row.isEmpty || height(of: row + [index], items: items, width: width) >= minimumHeight {
                row.append(index)
            } else {
                rows.append(row)
                row = [index]
            }
        }
        if !row.isEmpty { rows.append(row) }
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for row in rows {
            let shared = height(of: row, items: items, width: width)
            var x: CGFloat = 0
            var rowHeight: CGFloat = 0
            for index in row {
                let item = items[index]
                let size: CGSize
                if item.scales {
                    let height = min(shared, item.natural.height)
                    size = CGSize(width: (height * item.aspect).rounded(), height: height.rounded())
                } else {
                    size = CGSize(width: min(item.natural.width, width), height: item.natural.height)
                }
                frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            y += rowHeight + spacing
        }
        return frames
    }

    private func height(of row: [Int], items: [Item], width: CGFloat) -> CGFloat {
        let fixed = row.filter { !items[$0].scales }.reduce(0) { $0 + items[$1].natural.width }
        let aspects = row.filter { items[$0].scales }.reduce(0) { $0 + items[$1].aspect }
        let gaps = spacing * CGFloat(max(row.count - 1, 0))
        guard fixed + gaps <= width else { return 0 }
        guard aspects > 0 else { return maximumHeight }
        return min(maximumHeight, max(0, width - fixed - gaps) / aspects)
    }
}
