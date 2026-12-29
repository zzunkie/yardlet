import AppKit
import SwiftUI

struct SessionRailInfoView: View {
    let content: SessionRailContent
    let preferences: SessionRailPreferenceStore
    var actions = SessionRailActions()
    var isRaised = false

    @State private var folds = SessionRailInfoFolds()
    @Environment(\.workSurfaceHeaderRow) private var row
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.sessionRail)
#endif
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(content.infoGroups(preferences.preferences)) { group in
                    SessionRailInfoGroupView(group: group, trailing: content.infoTrailing(group),
                                             isFolded: folds.isFolded(group), onToggle: { toggle(group) },
                                             menu: { headerMenu }) {
                        SessionRailInfoGroupBody(group: group, content: content, actions: actions)
                    }
                }
            }
            .padding(.horizontal, ParitySpace.s12)
            .padding(.top, isRaised ? ParitySpace.s12 : 2)
            .padding(.bottom, ParitySpace.s16)
        }
        .scrollIndicators(.automatic)
        .safeAreaInset(edge: .top, spacing: 0) { if !isRaised { strip } }
        .frame(width: SessionRailPlacement.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(ParityTheme.sidebar)
        .overlay(alignment: .leading) { if !isRaised { DesignRule(isVertical: true) } }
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
        .frame(height: row?.height ?? ParityTheme.titleBarHeight)
        .background(ParityTheme.sidebar)
    }

    private func toggle(_ group: SessionRailInfoGroup) {
        withAnimation(ParityMotion.settle(reduceMotion: reduceMotion)) {
            if NSEvent.modifierFlags.contains(.option) {
                folds.setAll(folded: !folds.isFolded(group))
            } else {
                folds.toggle(group)
            }
        }
    }

    @ViewBuilder private var headerMenu: some View {
        Menu(L10n.string("Show")) {
            ForEach(SessionRailInfoGroup.allCases.filter { $0.kinds.allSatisfy(\.canHide) }) { group in
                Toggle(group.title, isOn: Binding(
                    get: { !group.kinds.allSatisfy(preferences.preferences.isHidden) },
                    set: { shown in preferences.update { prefs in group.kinds.forEach { prefs.setHidden($0, !shown) } } }))
            }
        }
        Divider()
        Button(L10n.string("Reset to defaults")) {
            preferences.update { $0.reset() }
            folds = SessionRailInfoFolds()
        }
    }
}
