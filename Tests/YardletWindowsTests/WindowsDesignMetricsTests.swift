import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignMetricsTests: XCTestCase {
    private func pin(_ part: String, _ values: [CGFloat], _ expected: [CGFloat], line: UInt = #line) {
        XCTAssertEqual(values, expected, part, line: line)
    }

    private func pinShares(_ part: String, _ values: [Double], _ expected: [Double], line: UInt = #line) {
        XCTAssertEqual(values, expected, part, line: line)
    }

    func testTypeSpaceRadiusMotionAndBars() {
        typealias Words = DesignTypeMetrics
        typealias Space = DesignSpaceMetrics
        typealias Radius = DesignRadiusMetrics
        pin("type", [Words.caption, Words.control, Words.body, Words.section, Words.title, DesignMetrics.code],
            [12, 13, 14, 18, 24, 12.5])
        pin("writing", [Words.writingTitle, Words.writingSection, Words.writingMinor, Words.writingBody], [28, 20, 17, 15])
        pin("space", [Space.s4, Space.s8, Space.s12, Space.s16, Space.s20, Space.s24, Space.s32, Space.s48],
            [4, 8, 12, 16, 20, 24, 32, 48])
        pin("radius", [Radius.control, Radius.row, Radius.surface, Radius.composer], [7, 10, 14, 24])
        pin("floating radius", [DesignMetrics.sidebarRadius, DesignMetrics.floatingRadius], [20, 24])
        pinShares("motion", [DesignMotionMetrics.quick, DesignMotionMetrics.settle], [0.12, 0.22])
        pin("bars", [DesignBarMetrics.title, DesignBarMetrics.windowTabs, DesignBarMetrics.areaHeader], [54, 54, 46])
    }

    func testRowsAndWidths() {
        pin("rows", [DesignMetrics.button, DesignMetrics.small, DesignMetrics.line, DesignMetrics.twoLine,
                     DesignMetrics.infoLine, DesignMetrics.settingsRow], [32, 28, 32, 46, 32, 48])
        pin("widths", [DesignMetrics.column, DesignMetrics.sidebar, DesignMetrics.sidebarInset, DesignMetrics.info,
                       DesignMetrics.infoInset, DesignMetrics.panel], [704, 244, 8, 278, 12, 468])
    }

    func testButtonsAndTools() {
        typealias Button = DesignButtonMetrics
        typealias Tool = DesignToolGroupMetrics
        typealias Inside = DesignSidebarToolMetrics
        typealias Split = DesignSplitButtonMetrics
        pin("button", [Button.mini, Button.side, Button.smallSide, Button.miniSide], [24, 15, 12, 9])
        pinShares("button", [Button.pressedOpacity, Button.disabledOpacity], [0.72, 0.4])
        pin("icon button", [DesignIconButtonMetrics.size, DesignIconButtonMetrics.glyphShare], [28, 0.46])
        pin("tool group", [Tool.padding, Tool.gap, Tool.toolWidth, Tool.toolHeight, Tool.aloneSize, Tool.glyph],
            [3, 2, 30, 26, 32, 14])
        pinShares("tool group", [Tool.disabledOpacity], [0.32])
        pin("sidebar tool", [Inside.width, Inside.height, Inside.radius, Inside.glyph], [30, 28, 9, 14])
        pin("split button", [Split.leading, Split.trailing, Split.dividerWidth, Split.dividerHeight, Split.chevron,
                             Split.menuLeading, Split.menuTrailing], [15, 11, 1, 16, 9, 9, 13])
    }

    func testChoicesAndFields() {
        typealias Segment = DesignSegmentMetrics
        typealias Mark = DesignMarkMetrics
        typealias Field = DesignFieldMetrics
        pin("segments", [Segment.padding, Segment.height, Segment.side, Segment.radius], [3, 26, 13, 13])
        pin("check box and radio", [Mark.size, Mark.checkRadius, Mark.border, Mark.radioDot], [17, 5, 1.5, 6])
        pin("field", [Field.side, Field.border, Field.focusedBorder], [11, 0.75, 1])
    }

    func testSurfaces() {
        typealias Plate = DesignPlateMetrics
        typealias Ring = DesignFocusRingMetrics
        typealias Surface = DesignFloatingSurfaceMetrics
        typealias Large = DesignFloatingPlateMetrics
        typealias Card = DesignFloatingCardMetrics
        typealias Menu = DesignMenuPanelMetrics
        pin("plate", [Plate.shadowRadius, Plate.shadowY, Plate.border], [2.5, 1, 0.5])
        pinShares("plate", [Plate.shadowOpacity, Plate.borderOpacity], [0.1, 0.045])
        pin("focus ring", [Ring.outset, Ring.width], [3, 1.5])
        pinShares("focus ring", [Ring.opacity, Ring.strongOpacity], [0.6, 0.9])
        pin("floating surface", [Surface.border, Surface.shadowRadius, Surface.shadowY, Surface.controlShadowRadius,
                                 Surface.controlShadowY], [1, 14, 5, 3, 1])
        pinShares("floating surface", [Surface.shadowOpacity, Surface.darkShadowOpacity], [0.12, 0.32])
        pin("floating plate", [Large.border, Large.shadowRadius, Large.shadowY], [0.75, 11, 3])
        pinShares("floating plate", [Large.borderOpacity, Large.shadowOpacity, Large.darkShadowOpacity], [0.2, 0.14, 0.4])
        pin("floating card", [Card.paddingY, Card.paddingX, Card.before, Card.above], [13, 6, 4, 2])
        pin("menu panel", [Menu.width, Menu.radius, Menu.padding, Menu.row, Menu.detailRow, Menu.rowRadius],
            [240, 15, 6, 28, 44, 9])
    }

    func testProgress() {
        typealias Progress = DesignProgressMetrics
        pin("progress", [Progress.spinner, Progress.largeSpinner, Progress.spinnerLine, Progress.arcShare, Progress.meter,
                         Progress.ring, Progress.ringLine], [11, 13, 1.6, 0.28, 5, 13, 2])
        pinShares("progress", [Progress.turn, Progress.warningShare], [1.1, 0.8])
    }

    func testTheShell() {
        typealias Title = DesignTitleBarMetrics
        typealias Side = DesignSidebarMetrics
        typealias Info = DesignRailInfoMetrics
        typealias Panel = DesignSidePanelMetrics
        pin("title bar", [Title.historyLead, Title.insideToolGap, Title.titleGap], [12, 2, 1])
        pin("history", [1, 1.25].map { Title.historyWidth(scale: $0) }, [68, 83])
        pin("hidden sidebar's tools", [4, 83].map { Title.collapsedWidth(lead: $0, scale: 1) }, [92, 171])
        pin("window tabs", [DesignWindowTabMetrics.height, DesignWindowTabMetrics.trackInset], [28, 2])
        pin("sidebar tabs", [Side.stripPadding, Side.stripBelow, Side.tabHeight, Side.tabRadius, Side.tabIcon, Side.tabSide,
                             Side.tabDot], [3, 8, 30, 15, 13.5, 14, 6])
        pin("sidebar", [Side.replyDot, Side.deleteDialogWidth, Side.deleteDialogPadding], [7, 400, 24])
        pin("rail info", [Info.icon, Info.glyph, Info.iconGap, Info.splitSpace], [18, 13.5, 10, 10])
        pin("side panel", [Panel.header, Panel.headerInset, Panel.tabHeight, Panel.tabInset, Panel.tabIconGap,
                           Panel.trackPadding], [54, 12, 26, 7, 6, 3])
        pin("changes", [Panel.scopeSide, Panel.scopeAbove, Panel.scopeBelow, Panel.filesMargin], [14, 2, 10, 14])
        pin("rewind", [CGFloat(DesignRewindMetrics.visibleFiles), DesignRewindMetrics.sheetWidth], [4, 460])
    }

    func testTheConversation() {
        typealias Sent = DesignSentMessageMetrics
        typealias Task = DesignTaskMessageMetrics
        typealias Pinned = DesignPinnedMessageMetrics
        typealias Mark = DesignMessageMarkMetrics
        pin("sent message", [Sent.radius, Sent.maximumWidth, Sent.paddingX, Sent.paddingY], [18, 520, 15, 9])
        pin("opened work", [DesignWorkMetrics.textLeading, DesignWorkMetrics.ruleLeading], [13, 3])
        pin("message from a task", [Task.maximumWidth, Task.radius, Task.paddingX, Task.paddingY, Task.face,
                                    CGFloat(Task.lines)], [560, 18, 15, 11, 16, 3])
        pin("pinned message", [Pinned.height, Pinned.maximumWidth, Pinned.above, Pinned.fade], [32, 460, 4, 20])
        pin("message marks", [Mark.slot, Mark.thickness, Mark.activeThickness, Mark.listWidth, Mark.row], [22, 2, 3, 330, 30])
    }

    func testRequestsComposerAndPicker() {
        typealias Request = DesignRequestMetrics
        typealias Composer = DesignComposerMetrics
        typealias Picker = DesignPickerMetrics
        pin("request panel", [Request.padding, Request.gap, Request.icon], [16, 12, 14])
        pin("command", [Request.wellRadius, Request.wellPaddingX, Request.wellPaddingY, Request.wellMaximumHeight],
            [11, 13, 9, 220])
        pin("options and plan", [Request.option, Request.detailOption, Request.optionRadius, Request.planHeight,
                                 Request.planFadeStart], [38, 50, 12, 168, 0.75])
        pin("composer", [Composer.focusBorder, Composer.hintSide, Composer.hintAbove, Composer.chipSide, Composer.chipIcon],
            [1, 15, 9, 9, 16])
        pinShares("composer", [Composer.focusOpacity, Composer.strongFocusOpacity], [0.22, 0.7])
        pin("model picker", [Picker.width, Picker.harnessWidth, Picker.middleMaximumHeight, Picker.foot, Picker.recent,
                             Picker.row, Picker.detailRow], [640, 222, 320, 56, 48, 36, 48])
    }

    func testThePages() {
        typealias Home = DesignHomeMetrics
        typealias Palette = DesignCommandPaletteMetrics
        typealias Mail = DesignMailMetrics
        typealias Calendar = DesignCalendarMetrics
        pin("home", [Home.date, Home.side, Home.cardLeading, Home.cardTrailing, Home.cardPaddingY, Home.row],
            [32, 28, 16, 14, 13, 38])
        pin("command palette", [Palette.width, Palette.above, Palette.radius, Palette.search, Palette.searchText,
                                Palette.listMaximumHeight, Palette.row, Palette.rowRadius],
            [580, 110, 20, 54, 16, 420, 36, 12])
        pin("mail", [Mail.column, Mail.side, Mail.face, Mail.foldedFace, Mail.draftBar, Mail.attachmentRadius, Mail.replyBar],
            [640, 28, 34, 28, 3, 13, 52])
        pin("calendar", [Calendar.dayNames, Calendar.hour, Calendar.gutter, Calendar.eventRadius, Calendar.eventBar,
                         Calendar.detailWidth, Calendar.detailPadding], [44, 54, 66, 9, 3, 280, 12])
    }

    func testTheSettingsWindow() {
        typealias Window = DesignSettingsMetrics
        pin("window", [Window.width, Window.height, Window.minimumWidth, Window.minimumHeight], [820, 620, 680, 480])
        pin("list", [Window.list, Window.row, Window.header, Window.listInset, Window.rowInset], [212, 32, 54, 10, 9])
        pin("page", [Window.pageInset, Window.pageAbove, Window.groupGap, Window.rowPaddingY], [26, 10, 26, 11])
        pin("swatches", [Window.swatchMinimumWidth, Window.swatchMaximumWidth, Window.swatchHeight], [76, 96, 48])
    }

    func testAChosenPartIsRoundAtItsEnds() {
        XCTAssertEqual(DesignSegmentMetrics.radius, DesignSegmentMetrics.height / 2)
        XCTAssertEqual(DesignSidebarMetrics.tabRadius, DesignSidebarMetrics.tabHeight / 2)
    }

    func testAGroupOfToolsAndATrackAreAsHighAsAButton() {
        XCTAssertEqual(DesignToolGroupMetrics.toolHeight + 2 * DesignToolGroupMetrics.padding, DesignMetrics.button)
        XCTAssertEqual(DesignToolGroupMetrics.aloneSize, DesignMetrics.button)
        XCTAssertEqual(DesignSegmentMetrics.height + 2 * DesignSegmentMetrics.padding, DesignMetrics.button)
        XCTAssertEqual(DesignSidePanelMetrics.tabHeight + 2 * DesignSidePanelMetrics.trackPadding, DesignMetrics.button)
        XCTAssertEqual(DesignWindowTabMetrics.height + 2 * DesignWindowTabMetrics.trackInset, DesignMetrics.button)
    }

    func testBackAndForwardTakeSixtyEight() {
        typealias Tool = DesignToolGroupMetrics
        XCTAssertEqual(2 * Tool.padding + 2 * Tool.toolWidth + Tool.gap, 68)
    }

    func testTheRailAndTheConversationMakeTheAloneWidth() {
        let (wasOn, parts) = (NewDesign.isOn, NewDesign.parts)
        defer { (NewDesign.isOn, NewDesign.parts) = (wasOn, parts) }
        NewDesign.isOn = true
        NewDesign.parts = [.windowRoom]
        XCTAssertEqual(SessionRailPlacement.minimumAloneWidth, DesignMetrics.info + NarrowWindowLayout.conversationMinimum)
        XCTAssertEqual(SessionRailPlacement.minimumAloneWidth, 748)
    }

    func testPartsFitInsideWhatHoldsThem() {
        XCTAssertLessThan(DesignMetrics.button, DesignBarMetrics.title)
        XCTAssertLessThan(DesignPickerMetrics.harnessWidth, DesignPickerMetrics.width / 2)
        XCTAssertLessThan(DesignSentMessageMetrics.maximumWidth, DesignMetrics.column)
        XCTAssertLessThan(DesignTaskMessageMetrics.maximumWidth, DesignMetrics.column)
        XCTAssertLessThan(DesignSettingsMetrics.minimumWidth, DesignSettingsMetrics.width)
        XCTAssertLessThan(DesignSettingsMetrics.minimumHeight, DesignSettingsMetrics.height)
        XCTAssertLessThan(DesignSettingsMetrics.swatchMinimumWidth, DesignSettingsMetrics.swatchMaximumWidth)
    }
}
