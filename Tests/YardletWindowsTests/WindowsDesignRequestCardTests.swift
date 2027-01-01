import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignRequestCardTests: XCTestCase {
    private let once = PermissionRequestAction(id: "allow-once", label: "Yes", decision: .allow, kind: "allow_once")
    private let always = PermissionRequestAction(id: "allow-always", label: "Always allow", decision: .allow,
                                                 kind: "allow_always")
    private let reject = PermissionRequestAction(id: "reject-once", label: "Reject", decision: .deny, kind: "reject_once")
    private let never = PermissionRequestAction(id: "reject-always", label: "Never", decision: .deny, kind: "reject_always")

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func order(_ actions: [PermissionRequestAction]) -> RequestAnswerOrder {
        RequestAnswerOrder(ConversationRequestResponses.plain(providerActions: actions))
    }

    private func request(_ actions: [PermissionRequestAction]) -> ConversationRequest {
        let permission = PermissionRequest(id: "ask", title: "Run", detail: nil, command: "swift test", actions: actions)
        return ConversationRequest(id: "ask", title: "Run", state: .pending,
                                   responses: ConversationRequestResponses.plain(providerActions: actions),
                                   source: .transcript(TranscriptEntry(content: .permission(permission, state: .pending))))
    }

    func testTodaysCardKeepsItsNumbers() {
        let look = RequestLook.current
        XCTAssertEqual(look, .plain)
        XCTAssertEqual([look.radius, look.answeredRadius, look.optionRadius, look.optionSpacing], [12, 12, 8, 4])
        XCTAssertEqual([look.leastOption(hasDetail: false), look.leastOption(hasDetail: true)], [0, 0])
        XCTAssertEqual([look.optionWeight(isPicked: false), look.optionWeight(isPicked: true)], [400, 500])
        XCTAssertEqual(look.edgesBehind, 2)
        XCTAssertEqual(look.shadow, .request)
    }

    func testTheDesignsCardHasItsNumbers() {
        NewDesign.isOn = true
        NewDesign.parts = [.requestCards]
        let look = RequestLook.current
        XCTAssertEqual(look, .design)
        XCTAssertEqual([look.radius, look.answeredRadius, look.padding, look.gap, look.icon], [24, 14, 16, 12, 14])
        XCTAssertEqual([look.optionRadius, look.optionSpacing], [12, 2])
        XCTAssertEqual([look.leastOption(hasDetail: false), look.leastOption(hasDetail: true)], [38, 50])
        XCTAssertEqual(look.edgesBehind, 0)
    }

    func testRefusingStandsFirstThenTheLastingAnswerThenAllowingOnce() {
        for actions in [[never, always, reject, once], [once, reject, always, never], [always, once, never, reject]] {
            let order = order(actions)
            XCTAssertEqual(order.parts.map { $0.responses.map(\.title) }, [["Reject", "Never"], ["Always allow"], ["Yes"]])
            guard case let .main(main, title)? = order.parts.last else { return XCTFail("no main answer") }
            XCTAssertEqual(main.route, .providerAction(once))
            XCTAssertEqual(title, L10n.string("Allow once"))
            XCTAssertTrue(order.hasMain)
        }
    }

    func testAnAnswerThatLastsIsNeverCalledAllowOnce() {
        guard case let .main(_, title)? = order([always, reject]).parts.last else { return XCTFail("no main answer") }
        XCTAssertEqual(title, "Always allow")
    }

    func testEnterTakesOnlyTheMainAnswerAndEscapeTheFirstRefusal() throws {
        let request = request([always, never, reject, once])
        let pending = try XCTUnwrap(NotificationApprovalProjection.pendingRequest(for: request))
        let parts = RequestAnswerOrder(request.responses).parts
        XCTAssertEqual(parts.last?.responses.count, 1)
        XCTAssertNotNil(pending.allowOnce)
        XCTAssertEqual(parts.last?.responses.first?.route, pending.allowOnce)
        XCTAssertEqual(parts.first?.responses.first?.route, pending.deny)
        let lasting = self.request([always, reject])
        XCTAssertNil(NotificationApprovalProjection.pendingRequest(for: lasting)?.allowOnce)
    }

    func testNoAnswerIsLost() {
        let all = ConversationRequestResponses.mcpForm(isEmpty: true) + ConversationRequestResponses.plain(providerActions: [])
        let shown = RequestAnswerOrder(all).parts.flatMap(\.responses)
        XCTAssertEqual(shown.count, all.count)
        for response in all {
            XCTAssertEqual(shown.filter { $0 == response }.count, all.filter { $0 == response }.count, response.title)
        }
        XCTAssertTrue(RequestAnswerOrder([]).parts.isEmpty)
    }

    func testARefusalCarriesItsReason() {
        XCTAssertEqual(RequestAnswerOrder.denial(saying: " \n").route, .decision(.deny))
        XCTAssertEqual(RequestAnswerOrder.denial(saying: " not now\n").route, .answer(.denial(reason: "not now")))
        XCTAssertEqual(RequestAnswerOrder.denial(saying: "no").role, .destructive)
    }

    func testAHalfTypedReasonComesBackWithItsCard() {
        var input = ConversationRequestFormInput()
        input.reason = "not on the main branch"
        let draft = OpenAnswers.Draft(input: input, index: 0, customChosen: [])
        let answers = OpenAnswers()
        answers.keep(["ask": draft], of: "task") { true }
        XCTAssertEqual(answers.take("ask", of: "task")?.input.reason, "not on the main branch")
    }

    func testTheRowFoldsInFourFormsAsTheRoomGetsNarrow() {
        let buttons = [80.0, 120, 110], keys = [20.0, 0, 30]
        func form(_ room: Double) -> RequestRowLayout {
            RequestRowLayout(leading: 100, buttons: buttons, keys: keys, room: room)
        }
        let whole = 80.0 + 120 + 110 + 16
        XCTAssertEqual(form(whole + 100 + RequestRowLayout.leadingGap).form, .beside)
        XCTAssertEqual(form(whole + 100 + RequestRowLayout.leadingGap - 1).form, .keys)
        XCTAssertEqual(form(whole).form, .keys)
        XCTAssertEqual(form(whole - 1).form, .bare)
        XCTAssertEqual(form(whole - 50).form, .bare)
        XCTAssertEqual(form(whole - 51).form, .stacked)
        XCTAssertEqual([form(600), form(whole), form(whole - 1), form(200)].map(\.showsKeys), [true, true, false, false])
        XCTAssertEqual([form(600), form(whole)].map(\.leadingIsAlone), [false, true])
        XCTAssertEqual(RequestRowLayout(buttons: buttons, room: 2000).form, .keys)
    }

    func testTheOrderNeverChangesWithTheWidth() {
        let buttons = [90.0, 70, 130, 120], keys = [0.0, 24, 0, 40]
        for leading in [nil, 140.0] {
            for room in stride(from: 40.0, through: 900, by: 7) {
                let layout = RequestRowLayout(leading: leading, buttons: buttons, keys: keys, room: room)
                XCTAssertEqual(layout.places.count, buttons.count)
                for (earlier, later) in zip(layout.places, layout.places.dropFirst()) {
                    XCTAssertTrue(earlier.line < later.line || (earlier.line == later.line && earlier.end > later.end), "\(room)")
                }
                let isStacked = layout.form == .stacked
                XCTAssertEqual(layout.places.last?.fills, isStacked, "\(room)")
                XCTAssertEqual(layout.places.last?.end, 0, "\(room)")
                XCTAssertEqual(layout.places.dropLast().contains(where: \.fills), false)
                if isStacked { XCTAssertEqual(layout.places.filter { $0.line == layout.places.last?.line }.count, 1) }
                XCTAssertEqual(layout.lineCount, (layout.places.last?.line ?? 0) + 1)
            }
        }
    }

    func testAnswersThatShareALineFitInIt() {
        let buttons = [90.0, 70, 130, 120]
        for room in stride(from: 130.0, through: 400, by: 9) {
            let layout = RequestRowLayout(buttons: buttons, room: room)
            for (place, width) in zip(layout.places, buttons) where !place.fills {
                XCTAssertLessThanOrEqual(place.end + width, room + 0.5)
            }
        }
    }

    func testWithoutAMainAnswerNothingIsStretched() {
        let layout = RequestRowLayout(buttons: [200, 200], lastIsMain: false, room: 150)
        XCTAssertEqual(layout.form, .stacked)
        XCTAssertEqual(layout.places.map(\.line), [0, 1])
        XCTAssertFalse(layout.places.contains(where: \.fills))
        XCTAssertEqual(RequestRowLayout(buttons: [], room: 100).lineCount, 0)
    }

    func testTheFootOfAQuestionSaysItsPlaceAndThatMoreCanBeChosen() {
        func step(_ id: String, many: Bool) -> ConversationQuestionStep {
            ConversationQuestionStep(id: id, header: nil, text: id, options: [PermissionQuestionOption(label: "A")],
                                     allowsMultipleSelections: many, allowsCustomAnswer: true, canSkip: true, isSecret: false)
        }
        let steps = [step("one", many: false), step("two", many: true)]
        let place = L10n.format("Question %lld of %lld", Int64(2), Int64(2))
        XCTAssertNil(RequestDesignParts.note(.init(steps: [steps[0]]), step: steps[0]))
        XCTAssertEqual(RequestDesignParts.note(.init(steps: [steps[1]]), step: steps[1]), L10n.string("Choose one or more"))
        XCTAssertEqual(RequestDesignParts.note(.init(steps: steps, index: 1), step: steps[1]),
                       place + " · " + L10n.string("Choose one or more"))
    }
}
