import YardletRemote

extension RemoteItem {
    var mayMissPictures: Bool { (images?.count ?? 0) < (imageCount ?? 0) || body?.mcp != nil }

    func keepingPictures(of held: RemoteItem) -> RemoteItem {
        var item = self
        let arrived = images ?? [], kept = held.images ?? []
        if imageCount == held.imageCount, arrived.count < kept.count, arrived.allSatisfy(kept.contains) { item.images = kept }
        if let blocks = body?.mcp, let kept = held.body?.mcp, Self.lacksOnlyPictures(blocks, of: kept) { item.body?.mcp = kept }
        return item
    }

    private static func lacksOnlyPictures(_ blocks: [RemoteConversationBody.Block], of held: [RemoteConversationBody.Block]) -> Bool {
        guard blocks.count < held.count else { return false }
        var rest = blocks[...]
        for block in held {
            if block == rest.first { rest.removeFirst() } else if block.image == nil { return false }
        }
        return rest.isEmpty
    }
}
