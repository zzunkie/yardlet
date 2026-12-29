import AppKit
import SwiftUI

struct SettingsWindowServices {
    var relaunch: YardletRelaunchAction?
    var sparkle: YardletSparkle?
    var sendFeedback: YardletSendFeedbackAction?
    var reportProblem: YardletReportProblemAction?
}

extension View {
    func settingsWindowServices(_ services: SettingsWindowServices) -> some View {
        environment(\.yardletRelaunch, services.relaunch)
            .environment(\.yardletSparkle, services.sparkle)
            .environment(\.yardletSendFeedback, services.sendFeedback)
            .environment(\.yardletReportProblem, services.reportProblem)
    }
}

@MainActor
enum LocalSettingsWindow {
    static func show(_ request: SettingsWindowRequest?, model: AppModel, services: SettingsWindowServices,
                     chosenHarness: HarnessKind? = nil) {
        SettingsWindowPresenter.show(.local, request: request, usesVisualFixture: model.usesVisualFixture) { route in
            model.localSettings(initialSection: request?.destination.section.rawValue,
                                destination: request?.destination, harness: request?.harness,
                                startsAddingAccount: request?.startsAddingAccount ?? false,
                                chosenHarness: chosenHarness, windowRoute: route)
                .settingsWindowServices(services)
        }
    }

    static func request(forInitialSection rawValue: String?) -> SettingsWindowRequest? {
        rawValue.flatMap(SettingsSection.init(rawValue:)).map { SettingsWindowRequest(SettingsDestination($0)) }
    }
}

extension AppModel {
    func localSettings(size: CGSize = SettingsCenterView.preferredSize, initialSection: String?,
                       destination: SettingsDestination?, harness: HarnessKind?, startsAddingAccount: Bool,
                       chosenHarness: HarnessKind?, windowRoute: SettingsWindowRoute? = nil) -> SettingsCenterView {
        let model = self
        return SettingsCenterView(
            size: size,
            initialSection: initialSection,
            destination: destination,
            notificationCenter: systemNotificationCenter,
            connectors: connectorCenter ?? MacAgentToolService.shared.connectors,
            vault: MacAgentToolService.shared.vault,
            accounts: SettingsAccountsContext(
                runtimeSelections: runtimeSelections, connections: connections,
                initialHarness: harness,
                startsAddingAccount: startsAddingAccount,
                harnessUsage: settingsHarnessUsage(chosenForNewTask: chosenHarness),
                codexEnvironmentManager: codexEnvironmentManager,
                localSessionUsage: selectedLocalSessionUsage,
                tasksUsingAccount: { model.accountTasks(on: $0) },
                moveTasks: { source, target in Task { await model.moveTasks(from: source, to: target) } },
                fixtureSnapshots: accountFixtureSnapshots, fixtureLogin: accountFixtureLogin),
            remote: remoteControl,
            cliUpdates: cliUpdates,
            instructions: yardletInstructions,
            evaluation: routingEvaluation,
            usage: settingsUsage,
            lidHelper: lidSleepHelper,
            launchAtLogin: launchAtLogin,
            externalAgents: usesVisualFixture ? nil : MacAgentToolService.shared.externalAgents,
            windowRoute: windowRoute
        )
    }

    func settingsHarnessUsage(chosenForNewTask harness: HarnessKind?) -> AccountHarnessScope.Usage {
        AccountHarnessScope.Usage(withTasks: Set(store.sessions.map(\.harness)), chosenForNewTask: harness,
                                  withSubagents: AccountHarnessScope.SubagentUse.harnesses(in: preferences))
    }

    var selectedLocalSessionUsage: LocalSessionUsageOverview? {
        guard let session = store.selectedSession else { return nil }
        return LocalSessionUsageProjection.overview(session: session, state: codexPresentationBySessionID[session.id])
    }

    var settingsUsage: SettingsUsageContext? {
        guard !usesVisualFixture else { return nil }
        let model = self
        return SettingsUsageContext(
            overview: { model.tokenUsageOverview() }, isCounting: { model.tokenUsage.isEnabled },
            limitsCheckedAt: { model.tokenUsageLimitsCheckedAt })
    }

    var accountFixtureSnapshots: [HarnessAccountSnapshot]? {
#if DEBUG
        if usesVisualFixture { return VisualFixtureScenario.harnessCenterSnapshots }
        guard CommandLine.arguments.contains("--ui-fixture=account")
                || CommandLine.arguments.contains("--ui-fixture=account-login") else { return nil }
        return VisualFixtureScenario.accountSnapshots
#else
        return nil
#endif
    }

    var accountFixtureLogin: (HarnessKind, AccountInteractiveCommand)? {
#if DEBUG
        guard CommandLine.arguments.contains("--ui-fixture=account-login") else { return nil }
        return (
            .grokBuild,
            AccountInteractiveCommand(
                executableURL: URL(filePath: "/bin/sh"),
                arguments: [
                    "-c",
                    "printf 'Open https://example.com/device\\n'; "
                        + "printf 'Verification code: ABCD-EFGH\\n'; /bin/sleep 120"
                ],
                initialInput: nil
            )
        )
#else
        return nil
#endif
    }
}
