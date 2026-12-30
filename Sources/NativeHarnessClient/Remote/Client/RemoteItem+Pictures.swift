import YardletRemote

extension RemoteItem {
    var missesPictures: Bool { (images?.count ?? 0) < (imageCount ?? 0) }

    func keepingPictures(of held: RemoteItem) -> RemoteItem {
        let arrived = images ?? [], kept = held.images ?? []
        guard imageCount == held.imageCount, arrived.count < kept.count, arrived.allSatisfy(kept.contains) else { return self }
        var item = self
        item.images = kept
        return item
    }
}
