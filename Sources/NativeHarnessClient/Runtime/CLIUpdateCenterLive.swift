import Foundation

extension CLIUpdateCenter {
    static func live(model: AppModel,
                     isInUse: @escaping @Sendable (CLIUpdatePlan) async -> Bool = { _ in false }) -> CLIUpdateCenter {
        CLIUpdateCenter(dependencies: Dependencies(
            runtimes: { [weak model] in
                guard let model else { return [:] }
                var runtimes: [HarnessKind: URL] = [:]
                for descriptor in model.runtimeSelections.connectedDescriptors {
                    runtimes[descriptor.id] = model.runtimeSelections.selectedURL(for: descriptor.id)
                }
                return runtimes
            },
            busyHarnesses: { [weak model] in Set(model?.activeLocalSessions.map(\.harness) ?? []) },
            runner: LiveCLICommandRunner(),
            verifier: CLIVerificationProbe(codexEnvironment: model.codexEnvironmentManager),
            overrides: .shared,
            defaults: .yardlet,
            previousVersionsDirectory: FileManager.default.homeDirectoryForCurrentUser
                .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
                .appending(path: CLIRuntimeOverrides.copiesFolderName, directoryHint: .isDirectory),
            isInUse: isInUse,
            runtimeChanged: { [weak model] harness, _ in
                if let selections = model?.runtimeSelections, selections.selectedURL(for: harness) == nil {
                    await selections.findNewest()
                }
                await model?.harnessRuntimeChanged(harness)
            }
        ))
    }
}
