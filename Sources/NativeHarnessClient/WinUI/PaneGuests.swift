import Foundation
import UWP
import WinUI

enum PaneGuestID: Hashable {
    case agent(PersonalAgentIdentity)
    case remote(RemoteTaskRef)
}

extension SplitPane {
    var guest: PaneGuestID? { agent.map(PaneGuestID.agent) ?? remote.map(PaneGuestID.remote) }
}

@MainActor
protocol PaneGuest: AnyObject {
    var view: UIElement { get }
    func enter(_ frame: SplitPaneFrame)
    func leave()
    func chosen()
    func emphasize(_ emphasis: ComposerCard.Emphasis)
    func focus()
    func end()
}

@MainActor
final class AgentPaneGuest: PaneGuest {
    var view: UIElement { screen.view }
    private let identity: PersonalAgentIdentity
    private let screen: AgentScreen
    private var frame: SplitPaneFrame?

    init(_ identity: PersonalAgentIdentity, on screen: AgentScreen) {
        self.identity = identity
        self.screen = screen
    }

    func enter(_ frame: SplitPaneFrame) {
        guard self.frame !== frame else { return }
        leave()
        self.frame = frame
        frame.guest = self
        frame.showHeading(screen.heading) { [weak screen] in screen?.headingButtons ?? [] }
        screen.show(identity)
    }

    func leave() {
        guard let frame else { return }
        self.frame = nil
        frame.guest = nil
        frame.showHeading(nil)
        screen.emphasize(.alone)
        screen.hide()
    }

    func chosen() {}

    func emphasize(_ emphasis: ComposerCard.Emphasis) { screen.emphasize(emphasis) }

    func focus() { screen.focus() }

    func end() { leave() }
}

@MainActor
final class RemotePaneGuest: PaneGuest {
    let detail: RemoteHostDetail
    var view: UIElement { detail.view }
    private let ref: RemoteTaskRef
    private let actions: @MainActor () -> TaskActions?
    private let waiting = ComposerParts.label("", size: 12, color: WindowsTheme.text, weight: 500)
    private var frame: SplitPaneFrame?

    init(_ ref: RemoteTaskRef, in detail: RemoteHostDetail, actions: @escaping @MainActor () -> TaskActions?) {
        self.ref = ref
        self.detail = detail
        self.actions = actions
        waiting.margin = Thickness(left: 8, top: 0, right: 0, bottom: 0)
        detail.onUpdate = { [weak self] in self?.updated($0) }
    }

    func enter(_ frame: SplitPaneFrame) {
        guard self.frame !== frame else { return }
        leave()
        self.frame = frame
        frame.guest = self
        detail.choose(session: ref.taskID)
        detail.show()
    }

    func leave() {
        guard let frame else { return }
        self.frame = nil
        frame.guest = nil
        frame.header.show(nil)
        frame.showHeading(nil)
        detail.hide()
    }

    func chosen() { detail.followsBrowser() }

    func emphasize(_ emphasis: ComposerCard.Emphasis) { detail.emphasize(emphasis) }

    func focus() { detail.focus() }

    func end() {
        leave()
        detail.forget()
    }

    private func updated(_ shown: RemoteHostDetail.Shown) {
        guard let frame else { return }
        frame.header.show(shown.session, actions: actions(),
                          host: TaskHeader.Host(name: detail.model.name, connection: shown.connection),
                          panel: detail.panel, rail: detail.railFrame, find: detail.findDoor)
        waiting.text = shown.place?.title ?? detail.model.name
        frame.showHeading(shown.session == nil ? waiting : nil)
    }
}

@MainActor
final class MissingPaneGuest: PaneGuest {
    let view: UIElement

    init(_ words: String) {
        let text = ConversationStyle.text(words, size: ConversationStyle.calloutSize, tone: .secondary)
        text.textAlignment = .center
        text.horizontalAlignment = .center
        text.verticalAlignment = .center
        text.margin = Thickness(left: 24, top: 24, right: 24, bottom: 24)
        view = text
    }

    func enter(_ frame: SplitPaneFrame) {}
    func leave() {}
    func chosen() {}
    func emphasize(_ emphasis: ComposerCard.Emphasis) {}
    func focus() {}
    func end() {}
}
