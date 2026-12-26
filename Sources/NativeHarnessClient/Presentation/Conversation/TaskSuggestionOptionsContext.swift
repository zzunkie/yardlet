import Foundation

struct TaskSuggestionOptionsContext {
    var choice: () -> TaskSuggestionStartChoice
    var parentLabel: String?
    var projects: [Project]
    var harnesses: [HarnessDescriptor]
    var models: NewTaskModelSource?
    var accounts: (HarnessKind) -> [AccountChoice] = { _ in [] }
    var checkAccounts: (HarnessKind) async -> Void = { _ in }
    var runtimeURL: (HarnessKind) -> URL?
    var defaults: (HarnessKind) -> [String: String]
    var connection: (HarnessKind) -> ProviderConnection?
    var isRepository: (URL) -> Bool
    var asksForWorktree = false
    var askForFolder: (@escaping (URL?) -> Void) -> Void = { $0(nil) }
    var save: (TaskSuggestionStartChoice) -> Void
    var start: (TaskSuggestionStartChoice) -> Void
}

extension TaskSuggestionOptionsContext: TaskSuggestionOptionsSource {
    private struct ModelListKey: Hashable {
        var harness: HarnessKind
        var connectionID: String?
        var folder: URL?
    }

    func menus() -> TaskSuggestionOptionsMenus {
        let context = self
        let choice = choice()
        let options = TaskSuggestionStartOptions.sessionOptions(for: choice, catalogs: models?.catalogs)
        let accounts = accounts(choice.harness)
        let currentAccount = accounts.first { $0.connection?.id == choice.connection?.id }
        let folder = choice.place.folder
        let project = choice.place.project ?? folder.flatMap { ProjectProjection.project(containingRoot: $0, in: projects) }
        var run: TaskSuggestionOptionsMenus.Run?
        if let folder {
            if isRepository(folder) {
                run = .choosable(inWorktree: choice.place.startsInNewWorktree)
            } else if asksForWorktree {
                run = .localOnly
            }
        }
        return TaskSuggestionOptionsMenus(
            parentLabel: parentLabel,
            harness: choice.harness,
            harnesses: harnesses.map(\.id),
            chooseHarness: { harness in
                guard let next = TaskSuggestionStartOptions.choosing(
                    harness: harness, in: choice, options: context.defaults(harness),
                    connection: context.connection(harness)) else { return }
                context.save(next)
            },
            account: accounts.isEmpty ? nil : .init(
                title: currentAccount?.composerTitle ?? choice.connection?.name ?? L10n.string("Account unavailable"),
                items: accounts.map { .init(id: $0.id, title: $0.composerTitle, isChosen: $0.id == currentAccount?.id,
                                            isEnabled: $0.canSelect) }),
            chooseAccount: { id in
                guard let account = accounts.first(where: { $0.id == id }) else { return }
                var next = choice
                next.connection = account.connection
                context.save(next)
            },
            place: .init(title: project?.name ?? folder?.lastPathComponent ?? L10n.string("Chat (no project)"),
                         startsAsChat: folder == nil,
                         projects: projects.map { .init(id: $0.id.uuidString, title: $0.name,
                                                        isChosen: folder != nil && $0.id == project?.id) }),
            choosePlace: { id in
                guard let id else {
                    context.save(choice.moving(to: nil, project: nil, isRepository: context.isRepository))
                    return
                }
                guard let chosen = context.projects.first(where: { $0.id.uuidString == id }) else { return }
                context.save(choice.moving(to: chosen.primaryRoot, project: chosen, isRepository: context.isRepository))
            },
            chooseFolder: { done in
                context.askForFolder { chosen in
                    if let chosen {
                        let project = context.projects.first { $0.contains(root: chosen) }
                        context.save(context.choice().moving(to: chosen, project: project, isRepository: context.isRepository,
                                                             registersProject: true))
                    }
                    done()
                }
            },
            run: run,
            chooseWorktree: { context.save(choice.startingInNewWorktree($0, isRepository: context.isRepository)) },
            options: options,
            pick: { picked in
                guard let next = TaskSuggestionStartOptions.choosing(picked, in: choice, catalogs: context.models?.catalogs) else { return }
                context.save(next)
            },
            canStart: runtimeURL(choice.harness) != nil,
            start: { _ in context.start(context.choice()) },
            loadModels: .init(id: ModelListKey(harness: choice.harness, connectionID: choice.connection?.id, folder: folder)) {
                guard options.model != nil,
                      let models = context.models, let runtime = context.runtimeURL(choice.harness) else { return }
                await models.load(choice.harness, runtime, choice.connection, choice.place.folder)
            },
            checkAccounts: .init(id: choice.harness) { await context.checkAccounts(choice.harness) })
    }
}
