import SwiftUI

struct SessionRailInfoView: View {
    let content: SessionRailContent
    let preferences: SessionRailPreferenceStore
    var actions = SessionRailActions()
    var isRaised = false

    @Environment(\.workSurfaceHeaderRow) private var row
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.sessionRail)
#endif
        let groups = content.infoGroups(preferences.preferences)
        DesignFloatingCard(headerHeight: isRaised ? nil : (row?.height ?? ParityTheme.titleBarHeight)) {
            strip
        } content: {
            ForEach(Array(groups.enumerated()), id: \.element) { index, group in
                if index > 0 { SessionRailInfoSplit() }
                VStack(alignment: .leading, spacing: 0) {
                    SessionRailInfoGroupBody(group: group, content: content, actions: actions)
                }
                .foregroundStyle(ParityTheme.text)
                .contentShape(Rectangle())
                .contextMenu { menu(for: group, among: groups) }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(group.title)
                .accessibilityActions {
                    if index > 0 { Button(L10n.format("Move %@ up", group.title)) { move(group, by: -1, among: groups) } }
                    if index < groups.count - 1 {
                        Button(L10n.format("Move %@ down", group.title)) { move(group, by: 1, among: groups) }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background { if !isRaised { ParityTheme.canvas } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Session details"))
    }

    private var strip: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
                .overlay { if row?.isTitleBar == true { WindowDragRegion() } }
            if let toggle = actions.toggleInfo {
                DesignGlassBar(standsAlone: true) {
                    DesignGlassTool(systemName: "info.circle", help: L10n.string("Hide session rail"), isOn: true,
                                    shortcut: MacShortcut.toggleSessionRail.binding, action: toggle)
                }
            }
        }
        .padding(.trailing, 11)
    }

    private func move(_ group: SessionRailInfoGroup, by offset: Int, among shown: [SessionRailInfoGroup]) {
        withAnimation(ParityMotion.settle(reduceMotion: reduceMotion)) {
            preferences.update { $0.move(group, by: offset, among: shown) }
        }
    }

    @ViewBuilder
    private func menu(for group: SessionRailInfoGroup, among shown: [SessionRailInfoGroup]) -> some View {
        Button(L10n.string("Move up")) { move(group, by: -1, among: shown) }
            .disabled(shown.first == group)
        Button(L10n.string("Move down")) { move(group, by: 1, among: shown) }
            .disabled(shown.last == group)
        if group.canHide {
            Button(L10n.string("Hide")) { preferences.update { $0.setHidden(group, true) } }
        }
        Divider()
        Menu(L10n.string("Show")) {
            ForEach(SessionRailInfoGroup.allCases.filter(\.canHide)) { group in
                Toggle(group.title, isOn: Binding(
                    get: { !preferences.preferences.isHidden(group) },
                    set: { shown in preferences.update { $0.setHidden(group, !shown) } }))
            }
        }
        Button(L10n.string("Reset to defaults")) { preferences.update { $0.reset() } }
    }
}
