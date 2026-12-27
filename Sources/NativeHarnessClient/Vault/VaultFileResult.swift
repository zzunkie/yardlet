import Foundation

struct VaultFileResult: Equatable {
    var title: String
    var count = 0
    var files: [URL] = []
    var detail: String?

    var offersTrash: Bool { count > 0 && !files.isEmpty }

    static func imported(_ count: Int, from file: URL) -> VaultFileResult {
        VaultFileResult(title: L10n.format("Imported %lld sign-ins.", Int64(count)), count: count, files: [file])
    }

    static func exported(_ export: VaultCenter.SignInExport) -> VaultFileResult {
        VaultFileResult(title: export.unreadable > 0
            ? L10n.counted(export.count, "Exported %lld sign-in. %lld could not be read and were left out.",
                           "Exported %lld sign-ins. %lld could not be read and were left out.", Int64(export.unreadable))
            : L10n.counted(export.count, "Exported %lld sign-in.", "Exported %lld sign-ins."))
    }

    static func restored(_ restored: VaultCenter.BackupRestore) -> VaultFileResult {
        var title = L10n.counted(restored.count, "Imported %lld item from the backup.", "Imported %lld items from the backup.")
        if restored.walletCount > 0 {
            title += " " + L10n.counted(
                restored.walletCount, "%lld address or card was added.", "%lld addresses and cards were added.")
        }
        let detail = restored.passkeys.isEmpty ? nil
            : HostWords.passkeysStayed + "\n" + restored.passkeys.joined(separator: "\n")
        return VaultFileResult(title: title, count: restored.count, detail: detail)
    }

    static func codes(_ found: (setups: [OneTimeCodeSetup], unsupported: Int), saved: Int, from files: [URL])
        -> VaultFileResult {
        let title = if found.unsupported > 0 {
            L10n.format("Imported %lld two-factor codes. %lld counter-based codes were left out.",
                        Int64(saved), Int64(found.unsupported))
        } else if found.setups.isEmpty {
            L10n.string("No two-factor QR code is in the picture.")
        } else {
            L10n.format("Imported %lld two-factor codes.", Int64(saved))
        }
        return VaultFileResult(title: title, count: saved, files: files)
    }
}

extension VaultCenter.BackupExport {
    var summary: String {
        let words = HostWords.backedUp(count)
        guard unreadable > 0 else { return words }
        return words + " " + L10n.format("%lld could not be read and were left out.", Int64(unreadable))
    }
}
