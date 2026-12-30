import YardletRemote

struct RemoteLinkOffers: Equatable {
    let files: Bool
    let changes: Bool
    let pages: Bool
}

extension RemoteLinkOffers {
    init(_ host: RemoteSavedHost) {
        self.init(files: host.taskFiles == true, changes: host.reviewReading == true, pages: host.tabControls == true)
    }
}

extension RemoteHostModel {
    var linkOffers: RemoteLinkOffers {
        hasSnapshot ? RemoteLinkOffers(files: offersTaskFiles, changes: offersReview, pages: offersPages) : RemoteLinkOffers(host)
    }
}
