import Foundation

extension WorkspaceFilesState {
    enum DiskChangeOutcome {
        case retryMerged
        case completed
        case paused
    }

    func flushAutoSaveIfEnabled(in workspace: URL) async {
        cancelAutoSave()
        guard isAutoSaveEnabled(), isDirty, conflict == nil else { return }
        await save(in: workspace)
    }

    func saveIfDirty(in workspace: URL) async {
        cancelAutoSave()
        guard isDirty, conflict == nil else { return }
        await save(in: workspace)
    }

    func flushOnReconnect(in workspace: URL) async {
        guard isDirty, conflict == nil, isAutoSaveEnabled() else { return }
        await save(in: workspace)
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

    func handleChangedOnDisk(path: String, draft: WorkspaceFileDraft, in workspace: URL) async -> DiskChangeOutcome {
        do {
            let content = try await provider.read(.init(relativePath: path), in: workspace)
            guard case let .document(diskDoc) = content, let diskDigest = diskDoc.sourceDigest else {
                let next = WorkspaceFileConflict.missing(
                    path: path,
                    baseText: draft.originalText,
                    mineText: draft.text,
                    encoding: draft.encoding,
                    authorName: conflict?.authorName,
                    authorHarness: conflict?.authorHarness
                )
                setSaveState(status: .paused, error: WorkspaceFileError.changedOnDisk.localizedDescription, conflict: next)
                return .paused
            }

            if diskDoc.text.isSameText(as: draft.text) {
                keep(nil, at: path)
                setSaveState(status: .saved, error: nil, conflict: nil)
                if let shown = document, shown.path == path {
                    show(diskDoc.text, of: diskDoc, in: shown, externalChange: !diskDoc.text.isSameText(as: shown.text))
                }
                return .completed
            }

            let merge = FileThreeWayMerge.merge(base: draft.originalText, mine: draft.text, disk: diskDoc.text)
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

            let existing = conflict?.path == path ? conflict : nil
            let next = WorkspaceFileConflict.overlapping(
                path: path,
                baseText: draft.originalText,
                mineText: draft.text,
                diskText: diskDoc.text,
                diskDigest: diskDigest,
                encoding: draft.encoding,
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
            if Self.isMissingFileError(error) {
                let existing = conflict?.path == path ? conflict : nil
                let next = WorkspaceFileConflict.missing(
                    path: path,
                    baseText: draft.originalText,
                    mineText: draft.text,
                    encoding: draft.encoding,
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
