import SwiftUI

struct FilesDesignTreeView<RowMenu: View>: View {
    let workspaceName: String
    @Binding var query: String
    let paths: [String]
    let matches: [String]
    let changedFiles: [TaskChangedFileRow]
    let isIndexing: Bool
    let isLimited: Bool
    let indexError: String?
    let onOpen: (String) -> Void
    @ViewBuilder let rowMenu: (String) -> RowMenu

    @State private var expandedFolders: Set<String> = []
    @State private var initializedExpansion = false
    @FocusState private var isSearchFocused: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    private var changedSet: Set<String> { Set(changedFiles.map(\.relativePath)) }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField
                .padding(.horizontal, 14)
                .padding(.bottom, 14)

            if let indexError {
                WorkSurfaceEmptyState(title: L10n.string("Files unavailable"), message: indexError, systemName: "folder")
            } else if isIndexing && paths.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isSearching {
                searchResultsList
            } else {
                treeList
            }

            if isLimited {
                Text(L10n.string("File list is limited"))
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .taskFocus(.files, isFocused: $isSearchFocused)
        .onChange(of: paths, initial: true) { _, nextPaths in
            guard !initializedExpansion, !nextPaths.isEmpty else { return }
            initializedExpansion = true
            expandedFolders = WorkspaceFileTree.defaultExpandedFolders(for: nextPaths, changedPaths: changedSet)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13 * scale, weight: .medium))
                .foregroundStyle(ParityTheme.text2)
            TextField(designPrompt: L10n.string("Find files"), text: $query)
                .textFieldStyle(.plain)
                .font(.parity(.body, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .focused($isSearchFocused)
                .onSubmit { if let first = matches.first { onOpen(first) } }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12 * scale))
                        .foregroundStyle(ParityTheme.text2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("Clear search"))
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 34 * scale)
        .background(ParityTheme.well, in: .capsule)
    }

    private var treeList: some View {
        let rows = WorkspaceFileTree.rows(paths: paths, expandedFolders: expandedFolders, changedPaths: changedSet)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !changedFiles.isEmpty {
                    sectionHeader(L10n.string("Changed in this task"))
                    ForEach(changedFiles) { item in
                        changedRow(item)
                    }
                    sectionHeader(workspaceName)
                        .padding(.top, 16)
                } else {
                    sectionHeader(workspaceName)
                }
                if rows.isEmpty {
                    WorkSurfaceEmptyState(title: L10n.string("No files found"), systemName: "folder")
                        .padding(.top, 24)
                } else {
                    ForEach(rows) { row in
                        treeRow(row)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder
    private var searchResultsList: some View {
        if matches.isEmpty {
            WorkSurfaceEmptyState(title: L10n.string("No files found"), systemName: "folder")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(matches, id: \.self) { path in
                        let split = TaskChangedFilesProjection.nameAndFolder(of: path)
                        Button { onOpen(path) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 12.5 * scale, weight: .medium))
                                    .foregroundStyle(ParityTheme.text2)
                                    .frame(width: 18)
                                Text(split.name)
                                    .font(.parity(.control, scale: scale))
                                    .foregroundStyle(ParityTheme.text)
                                    .layoutPriority(1)
                                if let folder = split.folder {
                                    Text(folder)
                                        .font(.parity(.caption, scale: scale))
                                        .foregroundStyle(ParityTheme.text2)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                            }
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(height: 30 * scale)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .parityPointer()
                        .help(path)
                        .contextMenu { rowMenu(path) }
                        .accessibilityLabel(path)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.parity(.caption, weight: .medium, scale: scale))
            .foregroundStyle(ParityTheme.text2)
            .padding(.leading, 10)
            .padding(.bottom, 5)
    }

    private func changedRow(_ item: TaskChangedFileRow) -> some View {
        Button { onOpen(item.relativePath) } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 12.5 * scale, weight: .medium))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 18)
                Text(item.fileName)
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .layoutPriority(1)
                if let folder = item.folder {
                    Text(folder)
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                if item.isNew {
                    Text(L10n.string("New file"))
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(.successTint)
                        .fixedSize()
                } else if item.additions > 0 || item.deletions > 0 {
                    HStack(spacing: 5) {
                        if item.additions > 0 {
                            Text("+\(item.additions)").foregroundStyle(.successTint)
                        }
                        if item.deletions > 0 {
                            Text("−\(item.deletions)").foregroundStyle(.badTint)
                        }
                    }
                    .font(.parity(.caption, scale: scale).monospacedDigit())
                    .fixedSize()
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 30 * scale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(item.relativePath)
        .contextMenu { rowMenu(item.relativePath) }
        .accessibilityLabel(item.relativePath)
    }

    private func treeRow(_ row: WorkspaceFileTreeRow) -> some View {
        Button {
            if row.isFolder {
                if expandedFolders.contains(row.path) { expandedFolders.remove(row.path) }
                else { expandedFolders.insert(row.path) }
            } else {
                onOpen(row.path)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5 * scale, weight: .bold))
                    .foregroundStyle(ParityTheme.text2)
                    .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                    .opacity(row.isFolder ? 1 : 0)
                    .frame(width: 10)
                Image(systemName: row.isFolder ? "folder" : "doc.text")
                    .font(.system(size: 12.5 * scale, weight: .medium))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 18)
                Text(row.name)
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                Spacer(minLength: 8)
                if row.isChanged {
                    Circle()
                        .fill(ParityTheme.text2)
                        .frame(width: 5, height: 5)
                }
            }
            .lineLimit(1)
            .padding(.leading, 10 + CGFloat(row.level) * 18)
            .padding(.trailing, 10)
            .frame(height: 30 * scale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(row.path)
        .contextMenu { if !row.isFolder { rowMenu(row.path) } }
        .accessibilityLabel(row.path)
    }
}
