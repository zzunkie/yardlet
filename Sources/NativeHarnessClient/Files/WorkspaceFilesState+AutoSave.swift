import Foundation

extension WorkspaceFilesState {
    enum DiskChangeOutcome {
        case retryMerged
        case completed
        case paused
    }

    func flushAutoSaveIfEnabled(in workspace: URL) async {
        cancelAutoSave()
        guard isAutoSaveEnabled(), conflict == nil else { return }
        guard let path = document?.path ?? preferences.selectedPath else { return }
        guard preferences.drafts?[path] != nil || isSavingPath(path) else { return }
        await save(at: path, in: workspace)
    }

    func saveIfDirty(in workspace: URL) async {
        cancelAutoSave()
        guard conflict == nil else { return }
        guard let path = document?.path ?? preferences.selectedPath else { return }
        guard preferences.drafts?[path] != nil || isSavingPath(path) else { return }
        await save(at: path, in: workspace)
    }

    func flushOnReconnect(in workspace: URL) async {
        guard isAutoSaveEnabled(), conflict == nil else { return }
        guard let path = document?.path ?? preferences.selectedPath else { return }
        guard preferences.drafts?[path] != nil || isSavingPath(path) else { return }
        await save(at: path, in: workspace)
    }

    func setConflictChoice(_ choice: FileMergeChoice, for conflictID: Int) {
        guard var current = conflict else { return }
        current.choices[conflictID] = choice
        setConflict(current)
    }

    func resolveConflict(in workspace: URL) async {
        guard let current = conflict else { return }
        cancelAutoSave()
        if current.isMissingOnDisk {
            do {
                let saved = try await provider.saveNew(path: current.path, text: current.mineText,
                                                       encoding: current.encoding, in: workspace)
                keep(nil, at: current.path)
                setSaveState(status: .saved, error: nil, conflict: nil)
                if let shown = document, shown.path == current.path {
                    show(saved.text, of: saved, in: shown, externalChange: !saved.text.isSameText(as: shown.text))
                }
            } catch WorkspaceFileError.changedOnDisk {
                await save(in: workspace)
            } catch {
                setSaveState(status: .paused, error: error.localizedDescription, conflict: current)
            }
            return
        }

        let resolved = current.resolvedText()
        if let diskText = current.diskText, resolved.isSameText(as: diskText), let diskDigest = current.diskDigest {
            keep(nil, at: current.path)
            setSaveState(status: .saved, error: nil, conflict: nil)
            if let shown = document, shown.path == current.path {
                let refreshed = WorkspaceFileDocument(id: shown.id, path: current.path, text: resolved,
                                                      sourceDigest: diskDigest, encoding: current.encoding,
                                                      highlight: .later(keeping: shown.highlightID))
                show(resolved, of: refreshed, in: shown, externalChange: !resolved.isSameText(as: shown.text))
            }
            return
        }

        let updatedDraft = WorkspaceFileDraft(
            text: resolved,
            originalText: current.diskText ?? current.baseText,
            digest: current.diskDigest ?? "",
            encoding: current.encoding
        )
        keep(updatedDraft, at: current.path)
        if let shown = document, shown.path == current.path {
            show(resolved, of: shown, in: shown, externalChange: !resolved.isSameText(as: shown.text))
        }
        setConflict(nil)
        await save(in: workspace)
    }

    func discardConflictEdits(in workspace: URL) {
        guard let current = conflict else { return }
        cancelAutoSave()
        keep(nil, at: current.path)
        setSaveState(status: .idle, error: nil, conflict: nil)
        if current.isMissingOnDisk {
            showPicker()
        } else {
            open(.init(relativePath: current.path), in: workspace, refresh: true)
        }
    }

    func refreshConflictForEdit(_ mineText: String, in existing: WorkspaceFileConflict) {
        if let diskText = existing.diskText, let diskDigest = existing.diskDigest {
            let merge = FileThreeWayMerge.merge(base: existing.baseText, mine: mineText, disk: diskText)
            setConflict(WorkspaceFileConflict.overlapping(
                path: existing.path,
                baseText: existing.baseText,
                mineText: mineText,
                diskText: diskText,
                diskDigest: diskDigest,
                encoding: existing.encoding,
                merge: merge,
                existingChoices: existing.choices,
                authorName: existing.authorName,
                authorHarness: existing.authorHarness
            ))
        } else {
            setConflict(WorkspaceFileConflict.missing(
                path: existing.path,
                baseText: existing.baseText,
                mineText: mineText,
                encoding: existing.encoding,
                authorName: existing.authorName,
                authorHarness: existing.authorHarness
            ))
        }
    }

    func handleChangedOnDisk(path: String, sentDraft: WorkspaceFileDraft, in workspace: URL) async -> DiskChangeOutcome {
        do {
            let content = try await provider.read(.init(relativePath: path), in: workspace)
            guard let latest = preferences.drafts?[path] else {
                if self.document?.path == path {
                    setSaveState(status: .saved, error: nil, conflict: nil)
                }
                return .completed
            }
            guard case let .document(diskDoc) = content, let diskDigest = diskDoc.sourceDigest else {
                if var kept = preferences.drafts?[path] {
                    kept.unanswered = sentDraft.unanswered
                    keep(kept, at: path)
                }
                let next = WorkspaceFileConflict.missing(
                    path: path,
                    baseText: latest.originalText,
                    mineText: latest.text,
                    encoding: latest.encoding,
                    authorName: conflict?.authorName,
                    authorHarness: conflict?.authorHarness
                )
                setSaveState(status: .paused, error: WorkspaceFileError.changedOnDisk.localizedDescription, conflict: next)
                return .paused
            }

            if diskDoc.text.isSameText(as: latest.text) {
                keep(nil, at: path)
                setSaveState(status: .saved, error: nil, conflict: nil)
                if let shown = document, shown.path == path {
                    show(diskDoc.text, of: diskDoc, in: shown, externalChange: !diskDoc.text.isSameText(as: shown.text))
                }
                return .completed
            }

            let merge = FileThreeWayMerge.merge(base: latest.originalText, mine: latest.text, disk: diskDoc.text)
            if !merge.hasConflicts {
                let mergedText = merge.resolvedText()
                if mergedText.isSameText(as: diskDoc.text) {
                    keep(nil, at: path)
                    setSaveState(status: .saved, error: nil, conflict: nil)
                    if let shown = document, shown.path == path {
                        show(diskDoc.text, of: diskDoc, in: shown, externalChange: !diskDoc.text.isSameText(as: shown.text))
                    }
                    return .completed
                }
                let rebased = WorkspaceFileDraft(
                    text: mergedText,
                    originalText: diskDoc.text,
                    digest: diskDigest,
                    encoding: diskDoc.encoding
                )
                keep(rebased, at: path)
                return .retryMerged
            }

            if var kept = preferences.drafts?[path] {
                kept.unanswered = sentDraft.unanswered
                keep(kept, at: path)
            }
            let existing = conflict?.path == path ? conflict : nil
            let next = WorkspaceFileConflict.overlapping(
                path: path,
                baseText: latest.originalText,
                mineText: latest.text,
                diskText: diskDoc.text,
                diskDigest: diskDigest,
                encoding: latest.encoding,
                merge: merge,
                existingChoices: existing?.choices ?? [:],
                authorName: existing?.authorName,
                authorHarness: existing?.authorHarness
            )
            setSaveState(status: .paused, error: WorkspaceFileError.changedOnDisk.localizedDescription, conflict: next)
            if let resolver = resolveConflictAuthor {
                let author = await resolver(path)
                if let author, var live = conflict, live.path == path {
                    live.authorName = author.name
                    live.authorHarness = author.harness
                    setConflict(live)
                }
            }
            return .paused
        } catch {
            let latest = preferences.drafts?[path] ?? sentDraft
            if var kept = preferences.drafts?[path] {
                kept.unanswered = sentDraft.unanswered
                keep(kept, at: path)
            }
            if Self.isMissingFileError(error) {
                let existing = conflict?.path == path ? conflict : nil
                let next = WorkspaceFileConflict.missing(
                    path: path,
                    baseText: latest.originalText,
                    mineText: latest.text,
                    encoding: latest.encoding,
                    authorName: existing?.authorName,
                    authorHarness: existing?.authorHarness
                )
                setSaveState(status: .paused, error: WorkspaceFileError.words(for: error), conflict: next)
            } else {
                setSaveState(status: .paused, error: WorkspaceFileError.words(for: error), conflict: conflict)
            }
            return .paused
        }
    }

    private static func isMissingFileError(_ error: any Error) -> Bool {
        if case WorkspaceFileError.notAFile = error { return true }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == CocoaError.fileReadNoSuchFile.rawValue
                || nsError.code == CocoaError.fileNoSuchFile.rawValue
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == 2
        }
        return false
    }
}
