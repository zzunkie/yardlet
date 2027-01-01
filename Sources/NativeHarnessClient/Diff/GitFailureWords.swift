import Foundation

enum GitFailureWords {
    static var tooOld: String { L10n.string("This version of Git is too old for Yardlet. Update Git, then try again.") }

    static func of(_ text: String, shown: String? = nil) -> String? {
        if let words = GitLeftLock.words(in: text) { return words }
        let shown = shown ?? text
        if text.contains("No space left on device") { return L10n.string("There isn't enough space on the disk.") }
        if text.contains(/(?:clean|smudge) filter '?lfs'? failed/) {
            return L10n.format("This repository keeps large files with Git LFS, and that didn't work here. Install Git LFS, or run “git lfs pull” in a terminal, then try again: %@", shown)
        }
        if text.contains("from promisor remote") {
            return L10n.format("Git needs older files that only the server has, and couldn't get them. Check that “git fetch” works in a terminal, then try again: %@", shown)
        }
        if let path = text.firstMatch(of: /path '(.+?)' is unmerged/)?.1 {
            return L10n.format("“%@” still has conflicts from a merge or rebase. Resolve them, then try again.", String(path))
        }
        if text.contains("You have not concluded your merge") || text.contains("resolve your current index first") {
            return L10n.format("A merge or rebase is still under way in this repository. Finish or cancel it, then try again: %@", shown)
        }
        if text.contains("'restore' is not a git command") { return tooOld }
        if text.contains("not a git repository") { return L10n.string("This folder isn't in a Git repository.") }
        if text.contains(/: Permission denied(?! \()/) || text.contains(/unable to unlink old '.+': Invalid argument/) {
            return L10n.format("Git may not read or change a file here, or another program has it open: %@", shown)
        }
        if text.contains(/(?:hook declined|hook exited with|error in a hook)/) || text.contains("cannot exec '.git/hooks/") {
            return L10n.format("A Git hook of this repository stopped this: %@", shown)
        }
        return nil
    }
}
