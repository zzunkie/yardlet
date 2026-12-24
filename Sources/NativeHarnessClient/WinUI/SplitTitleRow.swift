import Foundation

struct SplitTitleRow: Equatable {
    struct Edge: Equatable {
        var leading = 0.0
        var trailing = 0.0
    }

    static let minimumHeader: Double = 220

    var width: Double
    var leading: Double
    var trailing: Double

    func edges(of split: SplitGroup, maximized: UUID?) -> [UUID: Edge]? {
        let frames = maximized.map { [$0: SplitRect.unit] } ?? split.root.frames()
        var edges: [UUID: Edge] = [:]
        for (id, frame) in frames where frame.y < 0.001 {
            let edge = Edge(leading: frame.x < 0.001 ? leading : 0, trailing: frame.maxX > 0.999 ? trailing : 0)
            guard width * frame.width >= edge.leading + edge.trailing + Self.minimumHeader else { return nil }
            edges[id] = edge
        }
        return edges.isEmpty ? nil : edges
    }
}
