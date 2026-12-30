import SwiftUI

struct SessionRailInfoPlace: View {
    let environment: SessionRailContent.Environment
    let actions: SessionRailActions

    private var title: String { environment.branch ?? environment.folderName }

    var body: some View {
        SessionRailInfoMenuRow(title: title, help: environment.folderURL?.path(percentEncoded: false) ?? title) {
            SessionRailInfoSymbol(systemName: environment.branch == nil ? "folder" : "arrow.triangle.branch")
        } items: {
            items
        } trailing: {
            if environment.worktreeName != nil, environment.branch != nil {
                SessionRailInfoValue(text: L10n.string("Worktree"))
            }
        }
        .accessibilityLabel(title)
    }

    @ViewBuilder private var items: some View {
        if let branch = environment.branch {
            if let url = environment.branchURL {
                Button(L10n.string("Open branch on GitHub")) { actions.openURL(url) }
            }
            Button(L10n.string("Copy branch name")) { SessionRailEnvironmentCard.copy(branch) }
            Divider()
        }
        if let url = environment.folderURL {
            let path = url.path(percentEncoded: false)
            Section(ProjectSidebarPresentation.abbreviatedPath(for: url)) {
                Button(L10n.string("Show in Finder")) { actions.revealInFinder(url) }
                Button(L10n.string("Copy path")) { SessionRailEnvironmentCard.copy(path) }
            }
        } else {
            Text(environment.folderName)
        }
        if let worktree = environment.worktreeName {
            Section(L10n.string("Worktree")) { Text(worktree) }
        }
        if !environment.additionalRoots.isEmpty {
            Section(L10n.string("Additional folders")) {
                ForEach(environment.additionalRoots, id: \.self, content: pathItem)
            }
        }
        let sources = environment.instructionSources
        if !sources.isEmpty {
            Section(L10n.string(sources.origin == .provider ? "Applied instruction files" : "Found instruction files")) {
                ForEach(sources.paths, id: \.self, content: pathItem)
            }
        }
    }

    @ViewBuilder private func pathItem(_ path: String) -> some View {
        let url = URL(filePath: path)
        if environment.folderURL == nil {
            Text(ProjectSidebarPresentation.abbreviatedPath(for: url))
        } else {
            Button(ProjectSidebarPresentation.abbreviatedPath(for: url)) { actions.revealInFinder(url) }
        }
    }
}
