import Foundation

struct WorkspaceFileTreeRow: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let path: String
    let level: Int
    let isFolder: Bool
    let isExpanded: Bool
    let isChanged: Bool
}

enum WorkspaceFileTree {
    private final class Node {
        let name: String
        let path: String
        var folders: [String: Node] = [:]
        var files: [(name: String, path: String)] = []

        init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    static func rows(
        paths: [String],
        expandedFolders: Set<String>,
        changedPaths: Set<String> = []
    ) -> [WorkspaceFileTreeRow] {
        let root = Node(name: "", path: "")
        for path in paths {
            let parts = path.split(separator: "/").map(String.init)
            guard let fileName = parts.last else { continue }
            var current = root
            var prefix = ""
            for folderName in parts.dropLast() {
                prefix = prefix.isEmpty ? folderName : prefix + "/" + folderName
                if let next = current.folders[folderName] {
                    current = next
                } else {
                    let next = Node(name: folderName, path: prefix)
                    current.folders[folderName] = next
                    current = next
                }
            }
            current.files.append((name: fileName, path: path))
        }

        var rows: [WorkspaceFileTreeRow] = []
        func emit(_ node: Node, level: Int) {
            let sortedFolders = node.folders.values.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            for folder in sortedFolders {
                let expanded = expandedFolders.contains(folder.path)
                rows.append(WorkspaceFileTreeRow(
                    id: "dir:" + folder.path,
                    name: folder.name,
                    path: folder.path,
                    level: level,
                    isFolder: true,
                    isExpanded: expanded,
                    isChanged: false
                ))
                if expanded {
                    emit(folder, level: level + 1)
                }
            }
            let sortedFiles = node.files.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            for file in sortedFiles {
                rows.append(WorkspaceFileTreeRow(
                    id: "file:" + file.path,
                    name: file.name,
                    path: file.path,
                    level: level,
                    isFolder: false,
                    isExpanded: false,
                    isChanged: changedPaths.contains(file.path)
                ))
            }
        }
        emit(root, level: 0)
        return rows
    }

    static func defaultExpandedFolders(for paths: [String], changedPaths: Set<String>) -> Set<String> {
        var expanded = Set<String>()
        for path in changedPaths {
            let parts = path.split(separator: "/").map(String.init)
            var prefix = ""
            for folder in parts.dropLast() {
                prefix = prefix.isEmpty ? folder : prefix + "/" + folder
                expanded.insert(prefix)
            }
        }
        if expanded.isEmpty {
            let topLevel = Set(paths.compactMap { path -> String? in
                let parts = path.split(separator: "/")
                return parts.count > 1 ? String(parts[0]) : nil
            })
            if topLevel.count == 1, let only = topLevel.first {
                expanded.insert(only)
            }
        }
        return expanded
    }
}
