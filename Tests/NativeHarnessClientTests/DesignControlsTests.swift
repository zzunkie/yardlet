import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor final class DesignControlsTests: XCTestCase {
    private var systemAccent = MacSystemAccent.chosen
    private static let germanTitles = ["Änderungen verwerfen", "Einstellungen wiederherstellen",
                                       "Immer für diesen Ordner erlauben", "Zugriff für diese Unterhaltung erlauben"]

    override func setUp() async throws {
        systemAccent = MacSystemAccent.chosen
        MacSystemAccent.chosen = { _ in nil }
        ThemeResolution.invalidate()
        NewDesign.isOn = true
    }

    override func tearDown() async throws {
        NewDesign.isOn = false
        MacSystemAccent.chosen = systemAccent
        ThemeResolution.invalidate()
    }

    func testButtonTitlesKeepTheirWholeWidthInANarrowSpace() {
        for kind in DesignButtonStyle.Kind.allCases {
            for height in [DesignMetrics.button, DesignMetrics.small, 24] {
                for title in Self.germanTitles + ["모두 읽음으로 표시"] {
                    let font = NSFont.systemFont(ofSize: 13, weight: kind == .quiet ? .medium : .semibold)
                    let needed = (title as NSString).size(withAttributes: [.font: font]).width
                    for fills in [false, true] {
                        let drawn = width(of: Button(title) {}.designButton(kind, height: height, fillsWidth: fills), in: 60)
                        XCTAssertGreaterThanOrEqual(drawn, needed + 17, "\(title) \(kind) \(height)")
                    }
                }
            }
        }
        let widest = Self.germanTitles.map { ($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width }.max()!
        XCTAssertGreaterThanOrEqual(width(of: DesignChoice(label: "Zugriff", options: Self.germanTitles,
            selection: .constant(Self.germanTitles[3])) { $0 }, in: 60), widest)
    }

    func testSegmentsBecomeAPopUpWhenTheyDoNotFit() {
        let segments = DesignSegments(label: "Zugriff", options: Self.germanTitles, selection: .constant(Self.germanTitles[0])) { $0 }
        XCTAssertGreaterThan(width(of: segments, in: 1200), 700)
        XCTAssertLessThan(width(of: segments, in: 400), 240)
    }

    func testControlsKeepTheirNamesRolesAndStatesForVoiceOver() throws {
        let choice = DesignValue("Auto")
        let pressed = DesignValue(0)
        let host = WindowlessRender.Host(VStack {
            Button("Save") { pressed.value += 1 }.designButton(.primary)
            Button {} label: { DesignKeyLabel("Deny", key: "esc") }.designButton()
            Button("Send") { pressed.value += 100 }.designButton(.primary).disabled(true)
            DesignIconButton(systemName: "ellipsis", help: "More", isOn: true) {}
            DesignGlassBar { DesignGlassTool(systemName: "terminal", help: "Terminal", isOn: true) {} }
            DesignSegments(label: "Appearance", options: ["Light", "Dark", "Auto"], selection: choice.binding) { $0 }
            DesignChoice(label: "Range", options: ["Task", "Project"], selection: .constant("Task")) { $0 }
            Toggle("Notify", isOn: .constant(true)).toggleStyle(.designSwitch)
            Toggle("Documents", isOn: .constant(false)).toggleStyle(.designCheckbox)
            DesignField(label: "Address", text: .constant("example"), error: "Enter the whole address")
            DesignMeter(label: "Weekly limit", value: 0.41)
            DesignRing(label: "Context", value: .nan)
            DesignSpinner()
            DesignMenuPanel(items: [DesignMenuItem(id: "a", title: "Pin", isChecked: true) {}], takesFocus: false)
        }, size: NSSize(width: 500, height: 640))
        defer { host.close() }
        host.settle()
        let elements = host.accessibilityElements()
        func element(_ label: String) -> WindowlessRender.AccessibilityElement? { elements.first { $0.label == label } }
        for name in ["Save", "Deny", "Send", "More", "Terminal", "Pin"] {
            XCTAssertEqual(element(name)?.role, "AXButton", "\(name): \(elements)")
        }
        for name in ["Light", "Dark", "Auto"] { XCTAssertEqual(element(name)?.role, "AXRadioButton", "\(name): \(elements)") }
        XCTAssertEqual(["Light", "Dark", "Auto"].map { element($0)?.value }, ["0", "0", "1"], elements.description)
        XCTAssertEqual(elements.filter { $0.label == "Range" }.map(\.value), ["Task"], elements.description)
        XCTAssertTrue(elements.contains { $0.role == "AXCheckBox" && $0.label.isEmpty && $0.value == "1" }, "The Mac's own switch")
        XCTAssertEqual(element("Documents")?.role, "AXCheckBox", elements.description)
        XCTAssertEqual(element("Address")?.role, "AXTextField", elements.description)
        XCTAssertNotNil(elements.first { $0.value == "Enter the whole address" || $0.label == "Enter the whole address" })
        XCTAssertEqual(element("Weekly limit")?.value, "0.41")
        XCTAssertEqual(element("Context")?.value, "0")
        XCTAssertNotNil(element(L10n.string("In progress")))

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: "Save"))
        _ = host.hosting.pressAccessibilityElement(labelled: "Send")
        XCTAssertEqual(pressed.value, 1, "A disabled button does nothing")
        XCTAssertTrue(WindowlessRender.pressSegment("Dark", in: host.hosting))
        host.settle(until: { choice.value == "Dark" })
    }

    func testTheKeyboardMovesAMenuAndSkipsWhatIsOff() throws {
        let chosen = DesignValue<[String]>([])
        func item(_ id: String, isEnabled: Bool = true) -> DesignMenuItem {
            DesignMenuItem(id: id, title: id, isEnabled: isEnabled) { chosen.value.append(id) }
        }
        let host = WindowlessRender.Host(DesignMenuPanel(items: [item("a"), item("b", isEnabled: false), item("c")]) {
            chosen.value.append("dismiss")
        }, size: NSSize(width: 300, height: 200), isKey: true)
        defer { host.close() }
        host.settle()
        for (characters, code) in [("\u{F701}", 125), ("\u{F701}", 125), ("\r", 36), ("\u{F700}", 126), ("\r", 36), ("\u{1B}", 53)] {
            try press(characters, UInt16(code), in: host.window)
            host.settle(passes: 2)
        }
        XCTAssertEqual(chosen.value, ["c", "a", "dismiss"])
    }

    func testTheKeyboardShowsWhereItIsAndMovesSegments() throws {
        try XCTSkipUnless(NSApplication.shared.isFullKeyboardAccessEnabled, "keyboard navigation is off")
        let choice = DesignValue("Dark")
        let controls: [(String, AnyView)] = [
            ("button", AnyView(Button("Save") {}.designButton())),
            ("icon", AnyView(DesignIconButton(systemName: "plus", help: "Add") {})),
            ("tool", AnyView(DesignGlassTool(systemName: "globe", help: "Browser") {})),
            ("choice", AnyView(DesignChoice(label: "Range", options: ["Task"], selection: .constant("Task")) { $0 })),
            ("segments", AnyView(DesignSegments(label: "Look", options: ["Light", "Dark", "Auto"], selection: choice.binding) { $0 })),
        ]
        for (name, control) in controls {
            let given = WindowlessRender.Host(control.padding(20), size: NSSize(width: 300, height: 80), isKey: true)
            given.settle()
            let resting = try given.capture().bitmap.tiffRepresentation
            try deliver(try XCTUnwrap(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: given.window.windowNumber, context: nil, subtype: 0, data1: 0, data2: 0)))
            given.window.makeFirstResponder(given.hosting)
            given.window.selectNextKeyView(nil)
            given.settle()
            XCTAssertEqual(try given.capture().bitmap.tiffRepresentation, resting, "\(name) draws no ring for a focus the app gave")
            given.close()

            let host = WindowlessRender.Host(control.padding(20), size: NSSize(width: 300, height: 80), isKey: true)
            defer { host.close() }
            host.settle()
            try deliver(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, characters: "\u{F710}", charactersIgnoringModifiers: "\u{F710}",
                isARepeat: false, keyCode: 105)))
            host.window.makeFirstResponder(host.hosting)
            host.window.selectNextKeyView(nil)
            host.settle()
            XCTAssertNotEqual(try host.capture().bitmap.tiffRepresentation, resting, "\(name) shows its focus ring")
            guard name == "segments" else { continue }
            for (key, code, expected) in [("\u{F703}", 124, "Auto"), ("\u{F703}", 124, "Auto"), ("\u{F702}", 123, "Dark")] {
                try press(key, UInt16(code), in: host.window)
                host.settle(passes: 4)
                XCTAssertEqual(choice.value, expected)
            }
        }
    }

    func testTheSpinnerStandsStillWithReducedMotion() throws {
        for reduceMotion in [false, true] {
            let host = WindowlessRender.Host(DesignSpinner().environment(\._accessibilityReduceMotion, reduceMotion),
                                             size: NSSize(width: 40, height: 40))
            defer { host.close() }
            host.settle()
            func spinner(in view: NSView) -> DesignSpinnerView? {
                view as? DesignSpinnerView ?? view.subviews.lazy.compactMap(spinner).first
            }
            XCTAssertEqual(try XCTUnwrap(spinner(in: host.hosting)).isTurning, !reduceMotion)
        }
    }

    func testReducedTransparencyDrawsTheRaisedSurface() throws {
        XCTAssertFalse(DesignGlass.isDrawn(reduceTransparency: true))
        if #available(macOS 26.0, *) { XCTAssertTrue(DesignGlass.isDrawn(reduceTransparency: false)) }
        for appearance in WindowlessRender.Appearance.allCases {
            let capture = try WindowlessRender.hosted(
                HStack(spacing: 0) {
                    Color.clear.frame(width: 80, height: 80).designFloating(12).padding(20)
                    ParityTheme.raised.frame(width: 120, height: 120)
                }
                .background(Color.red)
                .environment(\._accessibilityReduceTransparency, true)
                .environment(\.colorScheme, appearance.colorScheme),
                size: NSSize(width: 240, height: 120), appearance: appearance)
            let bitmap = capture.bitmap, middle = bitmap.pixelsHigh / 2
            XCTAssertEqual(bitmap.colorAt(x: bitmap.pixelsWide / 4, y: middle), bitmap.colorAt(x: bitmap.pixelsWide * 3 / 4, y: middle))
        }
    }

    func testTheControlSheetDraws() throws {
        let chosen = ProcessInfo.processInfo.environment["YARDLET_DESIGN_SHOTS"].map { URL(filePath: $0) }
        let folder = try chosen ?? WindowlessRender.directory("design-controls")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for words in chosen == nil ? [.german] : DesignSheetWords.all {
            for (part, size) in DesignSheet.sizes {
                for solid in chosen == nil ? [true] : [false, true] {
                    for appearance in WindowlessRender.Appearance.allCases {
                        let host = WindowlessRender.Host(
                            DesignSheet(words: words, part: part)
                                .environment(\._accessibilityReduceTransparency, solid)
                                .environment(\._accessibilityReduceMotion, true)
                                .environment(\.colorScheme, appearance.colorScheme)
                                .environment(\.locale, Locale(identifier: words.language)),
                            size: size, appearance: appearance, isKey: true)
                        defer { host.close() }
                        host.settle()
                        let bitmap = try host.capture().bitmap
                        XCTAssertTrue(WindowlessRender.drawsContent(bitmap, step: 9))
                        let name = "sheet-\(words.language)-\(part.rawValue)\(solid ? "-solid" : "")-\(appearance.suffix).png"
                        try WindowlessRender.writePNG(bitmap, to: folder.appending(path: name))
                    }
                }
            }
        }
    }

    private func width<Content: View>(of content: Content, in space: CGFloat) -> CGFloat {
        let drawn = DesignValue(CGFloat(0))
        let host = WindowlessRender.Host(
            content.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { drawn.value = $0 }.frame(width: space),
            size: NSSize(width: max(space, 400), height: 60))
        defer { host.close() }
        host.settle(until: { drawn.value > 0 })
        return drawn.value
    }

    private func deliver(_ event: NSEvent) throws {
        NSApp.postEvent(event, atStart: true)
        NSApp.sendEvent(try XCTUnwrap(NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true)))
    }

    private func press(_ characters: String, _ code: UInt16, in window: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
    }
}

@MainActor @Observable private final class DesignValue<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
    var binding: Binding<Value> { Binding { self.value } set: { self.value = $0 } }
}

struct DesignSheetWords {
    let language: String
    let send, reply, undo, delete, merge, manage, markRead, discard, restore, always: String
    let search, name, address, addressError: String
    let light, dark, auto, thisTask, uncommitted, withTests, documents: String
    let pin, rename, archive, deleteMenu, hard, easy, effort, high: String
    let question, explanation, cancel, archived: String

    static let all = [korean, english, german]

    static let korean = DesignSheetWords(
        language: "ko", send: "보내기", reply: "답하기", undo: "되돌리기", delete: "삭제", merge: "병합", manage: "관리…",
        markRead: "모두 읽음으로 표시", discard: "변경 버리기", restore: "설정 복원", always: "이 폴더에서 항상 허용",
        search: "검색", name: "로그인 지연 수정", address: "주소", addressError: "주소 전체를 적어 주세요. 예: https://example.com",
        light: "밝게", dark: "어둡게", auto: "자동", thisTask: "이번 작업", uncommitted: "커밋 안 한 것",
        withTests: "테스트도 함께", documents: "문서", pin: "고정", rename: "이름 바꾸기…", archive: "보관", deleteMenu: "삭제…",
        hard: "어려운 개발 작업", easy: "가벼운 확인과 정리", effort: "추론 강도", high: "높음",
        question: "이 프로젝트를 삭제할까요?", explanation: "대화 기록 24개도 함께 지워집니다. 작업 폴더의 파일은 남습니다.",
        cancel: "취소", archived: "작업을 보관했습니다")
    static let english = DesignSheetWords(
        language: "en", send: "Send", reply: "Reply", undo: "Undo", delete: "Delete", merge: "Merge", manage: "Manage…",
        markRead: "Mark all as read", discard: "Discard changes", restore: "Restore settings", always: "Always allow in this folder",
        search: "Search", name: "Fix the slow sign-in", address: "Address", addressError: "Enter the whole address, such as https://example.com",
        light: "Light", dark: "Dark", auto: "Auto", thisTask: "This task", uncommitted: "Uncommitted",
        withTests: "Include tests", documents: "Documents", pin: "Pin", rename: "Rename…", archive: "Archive", deleteMenu: "Delete…",
        hard: "Demanding development work", easy: "Light checks and cleanup", effort: "Reasoning effort", high: "High",
        question: "Delete this project?", explanation: "Its 24 conversations are deleted too. The files in the working folder stay.",
        cancel: "Cancel", archived: "Task archived")
    static let german = DesignSheetWords(
        language: "de", send: "Nachricht senden", reply: "Antworten", undo: "Rückgängig machen", delete: "Endgültig löschen",
        merge: "Zusammenführen", manage: "Konten verwalten…", markRead: "Alle als gelesen markieren",
        discard: "Änderungen verwerfen", restore: "Einstellungen wiederherstellen", always: "Immer für diesen Ordner erlauben",
        search: "Durchsuchen", name: "Verzögerung bei der Anmeldung beheben", address: "Adresse",
        addressError: "Geben Sie die vollständige Adresse ein, zum Beispiel https://example.com",
        light: "Hell", dark: "Dunkel", auto: "Automatisch", thisTask: "Diese Aufgabe", uncommitted: "Nicht übernommen",
        withTests: "Tests einschließen", documents: "Dokumentation", pin: "Anheften", rename: "Umbenennen…", archive: "Archivieren",
        deleteMenu: "Endgültig löschen…", hard: "Anspruchsvolle Entwicklungsaufgaben", easy: "Leichte Prüfungen und Aufräumen",
        effort: "Denkaufwand", high: "Hoch", question: "Dieses Projekt löschen?",
        explanation: "Die 24 Unterhaltungen werden ebenfalls gelöscht. Die Dateien im Arbeitsordner bleiben erhalten.",
        cancel: "Abbrechen", archived: "Aufgabe archiviert")
}

struct DesignSheet: View {
    enum Part: String { case normal, narrowControls = "narrow-controls", narrowFloating = "narrow-floating" }

    static let sizes: [(Part, NSSize)] = [(.normal, NSSize(width: 980, height: 720)),
                                          (.narrowControls, NSSize(width: 360, height: 860)),
                                          (.narrowFloating, NSSize(width: 360, height: 620))]

    let words: DesignSheetWords
    let part: Part

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            if part != .narrowFloating { controls.frame(width: part == .normal ? 480 : 312, alignment: .leading) }
            if part != .narrowControls { floating.frame(width: part == .normal ? 370 : 312, alignment: .leading) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(ParityTheme.text)
        .background(ParityTheme.canvas)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            ControlRowLayout(spacing: 8, rowSpacing: 8) {
                Button(words.send) {}.designButton(.primary)
                Button(words.reply) {}.designButton()
                Button(words.undo) {}.designButton(.quiet)
                Button(words.delete) {}.designButton(.danger)
            }
            ControlRowLayout(spacing: 8, rowSpacing: 8) {
                Button(words.merge) {}.designButton(.primary, height: 28)
                Button(words.manage) {}.designButton(height: 28)
                Button(words.markRead) {}.designButton(.quiet, height: 28)
                Button(words.send) {}.designButton(.primary).disabled(true)
            }
            ControlRowLayout(spacing: 8, rowSpacing: 8) {
                Button(words.discard, role: .destructive) {}.designButton()
                Button(words.restore) {}.designButton()
                Button {} label: { DesignKeyLabel(words.always, key: "↩") }.designButton(.primary)
            }
            HStack(spacing: 10) {
                DesignGlassBar(standsAlone: true) { DesignGlassTool(systemName: "square.and.pencil", help: "New") {} }
                DesignGlassBar {
                    DesignGlassTool(systemName: "terminal", help: "Terminal") {}
                    DesignGlassTool(systemName: "globe", help: "Browser") {}.disabled(true)
                    DesignGlassTool(systemName: "plusminus", help: "Changes", isOn: true) {}
                }
                DesignIconButton(systemName: "plus", help: "Add") {}
                DesignIconButton(systemName: "ellipsis", help: "More", isOn: true) {}
                DesignIconButton(systemName: "arrow.up", help: "Send", isProminent: true) {}
                DesignIconButton(systemName: "arrow.up", help: "Send", isProminent: true) {}.disabled(true)
            }
            DesignField(label: words.search, text: .constant(""), kind: .search, key: "⌘K")
            DesignField(label: words.name, text: .constant(words.name))
            DesignField(label: words.address, text: .constant("example"), error: words.addressError)
            ControlRowLayout(spacing: 10, rowSpacing: 8) {
                DesignSegments(label: words.auto, options: [words.light, words.dark, words.auto], selection: .constant(words.auto)) { $0 }
                DesignChoice(label: words.thisTask, options: [words.thisTask, words.uncommitted], selection: .constant(words.thisTask)) { $0 }
            }
            ControlRowLayout(spacing: 18, rowSpacing: 8) {
                Toggle("", isOn: .constant(true)).toggleStyle(.designSwitch).labelsHidden()
                Toggle("", isOn: .constant(false)).toggleStyle(.designSwitch).labelsHidden()
                Toggle(words.withTests, isOn: .constant(true)).toggleStyle(.designCheckbox)
                Toggle(words.documents, isOn: .constant(false)).toggleStyle(.designCheckbox)
                DesignRadioMark(isOn: true)
                DesignRadioMark(isOn: false)
            }
            HStack(spacing: 14) {
                DesignSpinner()
                DesignRing(label: "", value: 0.23)
                DesignRing(label: "", value: 0.86)
                DesignMeter(label: "", value: 0.41).frame(width: 90)
                DesignMeter(label: "", value: 0.16, warns: true).frame(width: 90)
            }
            HStack(spacing: 8) {
                Text(words.thisTask).padding(10).designPlate()
                Text(words.documents).padding(10).designPlate(isLifted: true)
            }
            .fixedSize()
            DesignCard(padding: 10) { Text(words.archive) }
        }
    }

    private var floating: some View {
        VStack(alignment: .leading, spacing: 18) {
            DesignMenuPanel(items: [
                DesignMenuItem(id: "pin", title: words.pin, key: "⌥⌘P") {},
                DesignMenuItem(id: "rename", title: words.rename) {},
                DesignMenuItem(id: "archive", title: words.archive, key: "⌘⌫") {},
                DesignMenuItem(id: "delete", title: words.deleteMenu, isDanger: true, startsSection: true) {},
            ], highlighted: "pin", takesFocus: false)
            DesignMenuPanel(title: "Codex", items: [
                DesignMenuItem(id: "a", title: "GPT-6.3-Astra", detail: words.hard, isChecked: true) {},
                DesignMenuItem(id: "b", title: "GPT-6.1-Terra", detail: words.easy) {},
                DesignMenuItem(id: "c", title: words.effort, key: words.high, startsSection: true) {},
            ], width: 288, highlighted: "a", takesFocus: false)
            VStack(alignment: .leading, spacing: 5) {
                Text(words.question).font(.parity(.body, weight: .semibold, scale: 1))
                Text(words.explanation).font(.parity(.control, scale: 1)).foregroundStyle(ParityTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button(words.cancel) {}.designButton()
                    Button(words.delete) {}.designButton(.danger)
                }
                .padding(.top, 12)
            }
            .padding(20)
            .designFloating()
            HStack(spacing: 4) {
                Text(words.archived).font(.parity(.control, scale: 1))
                Button(words.undo) {}.designButton(.quiet, height: 28)
            }
            .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 6)
            .designFloating(in: Capsule())
        }
    }
}
