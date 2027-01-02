import Foundation

extension MailboxCenter {
    func signature(for accountID: UUID) -> String? {
        signatures[accountID].flatMap(MailSignaturesStore.normalized)
    }

    func setSignature(_ text: String, for accountID: UUID) {
        let normalized = MailSignaturesStore.normalized(text)
        signatures[accountID] = normalized
        signatureStore.save(signatures)
    }

    func reloadSignatures() {
        signatures = signatureStore.load()
    }

    func forgetSignature(of accountID: UUID) {
        guard signatures.removeValue(forKey: accountID) != nil else { return }
        signatureStore.save(signatures)
    }

    func forgetSignatures(except known: Set<UUID>) {
        let kept = signatures.filter { known.contains($0.key) }
        guard kept.count != signatures.count else { return }
        signatures = kept
        signatureStore.save(kept)
    }
}
