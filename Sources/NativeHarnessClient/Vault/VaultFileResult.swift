import Foundation

struct VaultFileResult: Equatable {
    var title: String
    var count = 0
    var files: [URL] = []
    var detail: String?

    var offersTrash: Bool { count > 0 && !files.isEmpty }

    static func imported(_ result: VaultCenter.SignInImport, of table: VaultCSVImport.Table, from file: URL) -> VaultFileResult {
        guard table.hasColumns else {
            return VaultFileResult(title: L10n.string("No columns for the address and the password were found in this file."))
        }
        let leftOut = table.leftOut + result.failed
        var words = [VaultCSVImport.LeftOut.Reason.insecure, .noAddress, .code, .notSaved].compactMap { reason in
            Self.words(for: reason, leftOut.filter { $0.reason == reason })
        }
        if table.hasNotes { words.append(L10n.string("Notes in the file were not imported.")) }
        let holdsMore = !words.isEmpty
        if holdsMore {
            words.append(L10n.string(
                "The file still holds what was left out. Anyone who can open it can read its passwords, so delete it when you are done with it."))
        }
        if result.replaced > 0 {
            words.append(L10n.counted(
                result.replaced, "%lld saved password was replaced. The earlier one is under “Previous passwords”.",
                "%lld saved passwords were replaced. The earlier ones are under “Previous passwords”."))
        }
        return VaultFileResult(title: L10n.counted(result.saved, "Imported %lld sign-in.", "Imported %lld sign-ins."),
                               count: result.saved, files: holdsMore ? [] : [file],
                               detail: words.isEmpty ? nil : words.joined(separator: "\n\n"))
    }

    private static let namedAtMost = 5
    private static let longestName = 60

    private static func words(for reason: VaultCSVImport.LeftOut.Reason, _ rows: [VaultCSVImport.LeftOut]) -> String? {
        guard !rows.isEmpty else { return nil }
        let title = switch reason {
        case .insecure:
            L10n.format("Left out, because Yardlet saves passwords only for https:// addresses (%lld):", Int64(rows.count))
        case .noAddress:
            L10n.format("Left out, because the file has no web address that Yardlet can use (%lld):", Int64(rows.count))
        case .code: L10n.format("Two-factor codes of a kind that Yardlet can’t read (%lld):", Int64(rows.count))
        case .notSaved: L10n.format("Could not be saved (%lld):", Int64(rows.count))
        }
        var lines = [title]
        for row in rows.prefix(namedAtMost) {
            let name = row.name.isEmpty ? row.username : row.username.isEmpty ? row.name : "\(row.name) (\(row.username))"
            lines.append("• " + (name.isEmpty ? L10n.string("No name") : short(name)))
        }
        if rows.count > namedAtMost { lines.append(L10n.format("and %lld more", Int64(rows.count - namedAtMost))) }
        return lines.joined(separator: "\n")
    }

    private static func short(_ name: String) -> String {
        let line = name.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > longestName ? line.prefix(longestName - 1) + "…" : line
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
