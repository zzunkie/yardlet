import Foundation

extension MailboxCenter {
    var keepsPictureSenders: Bool { pictureStore.defaults != nil }

    func keepPictureSenders(in store: MailPictureSendersStore) {
        pictureStore = store
        pictureSenders = store.load()
    }

    func loadsPictures(from sender: MailAddress, in accountID: UUID) -> Bool {
        guard let address = MailPictureSendersStore.address(sender.address) else { return false }
        return pictureSenders[accountID]?.contains(address) == true
    }

    func pictureSenders(of thread: MailThread) -> [MailAddress] {
        var seen: Set<String> = []
        return thread.messages.map(\.from).filter {
            loadsPictures(from: $0, in: thread.summary.id.accountID) && seen.insert($0.address.lowercased()).inserted
        }
    }

    func setLoadsPictures(_ loads: Bool, from sender: MailAddress, in accountID: UUID) {
        guard keepsPictureSenders, let address = MailPictureSendersStore.address(sender.address),
              loads != loadsPictures(from: sender, in: accountID) else { return }
        var list = (pictureSenders[accountID] ?? []).filter { $0 != address }
        if loads { list.append(address) }
        setPictureSenders(list, of: accountID)
    }

    func forgetPictureSenders(of accountID: UUID) {
        guard pictureSenders[accountID] != nil else { return }
        setPictureSenders([], of: accountID)
    }

    func forgetPictureSenders(except known: Set<UUID>) {
        let kept = pictureSenders.filter { known.contains($0.key) }
        guard kept.count != pictureSenders.count else { return }
        pictureSenders = kept
        pictureStore.save(kept)
    }

    private func setPictureSenders(_ list: [String], of accountID: UUID) {
        let kept = MailPictureSendersStore.checked(list)
        pictureSenders[accountID] = kept.isEmpty ? nil : kept
        pictureStore.save(pictureSenders)
    }
}
