import SwiftUI

struct SessionRailInfoPlace: View {
    let environment: SessionRailContent.Environment
    let actions: SessionRailActions
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    private static let visibleInstructionSourceLimit = 6

    var body: some View {
        SessionRailInfoRow(systemName: "laptopcomputer", title: environment.hostName ?? L10n.string("This Mac"))
        folder
        if !environment.additionalRoots.isEmpty {
            SessionRailInfoRow(systemName: "folder.badge.plus", title: L10n.string("Additional folders"),
                               help: environment.additionalRoots.joined(separator: "\n")) {
                SessionRailInfoValue(text: String(environment.additionalRoots.count))
            }
        }
        if let worktree = environment.worktreeName {
            SessionRailInfoRow(systemName: "square.stack.3d.up", title: worktree, help: worktree) {
                SessionRailInfoValue(text: L10n.string("Worktree"))
            }
        }
        if let branch = environment.branch { branchRow(branch) }
        instructionSources
    }

    @ViewBuilder private var folder: some View {
        if let url = environment.folderURL {
            SessionRailInfoRow(systemName: "folder", title: environment.folderName, action: { actions.revealInFinder(url) },
                               help: url.path(percentEncoded: false))
                .accessibilityHint(L10n.string("Show in Finder"))
                .contextMenu {
                    Button(L10n.string("Show in Finder")) { actions.revealInFinder(url) }
                    Button(L10n.string("Copy path")) { SessionRailEnvironmentCard.copy(url.path(percentEncoded: false)) }
                }
        } else {
            SessionRailInfoRow(systemName: "folder", title: environment.folderName)
        }
    }

    private func branchRow(_ branch: String) -> some View {
        let opens = environment.branchURL != nil
        return SessionRailInfoRow(
            systemName: "arrow.triangle.branch", title: branch,
            action: { if let url = environment.branchURL { actions.openURL(url) } else { SessionRailEnvironmentCard.copy(branch) } },
            help: L10n.string(opens ? "Open branch on GitHub" : "Copy branch name"))
            .contextMenu {
                if let url = environment.branchURL {
                    Button(L10n.string("Open branch on GitHub")) { actions.openURL(url) }
                }
                Button(L10n.string("Copy branch name")) { SessionRailEnvironmentCard.copy(branch) }
            }
    }

    @ViewBuilder private var instructionSources: some View {
        let sources = environment.instructionSources
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.string(sources.origin == .provider ? "Applied instruction files" : "Found instruction files"))
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                ForEach(sources.paths.prefix(Self.visibleInstructionSourceLimit), id: \.self) { path in
                    Text(ProjectSidebarPresentation.abbreviatedPath(for: URL(filePath: path)))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                }
                if sources.paths.count > Self.visibleInstructionSourceLimit {
                    Text(L10n.format("%lld more", sources.paths.count - Self.visibleInstructionSourceLimit))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                }
            }
            .padding(.horizontal, ParitySpace.s12)
            .padding(.top, 6)
            .padding(.bottom, ParitySpace.s8)
            .accessibilityElement(children: .combine)
        }
    }
}
