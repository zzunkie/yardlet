import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailComposeRenderingTests: XCTestCase {
    private let size = NSSize(width: 1180, height: 760)

    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    func testInlineReplyNewMailAIDraftAndSignatureRendering() async throws {
        let shotsDir = ProcessInfo.processInfo.environment["YARDLET_DESIGN_SHOTS_DIR"]
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
        if let shotsDir {
            try FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
        }

        NewDesign.isOn = true
        ThemeResolution.invalidate()

        let suite = testDefaultsSuite("Mail5Render-\(UUID().uuidString)")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let center = MailboxCenter(defaults: defaults)
        let transports = MailFixture().transports()
        center.setEnabled(true)
        center.setAccounts(transports.map { ($0.account, $0) })
        await center.refresh()
        center.setSignature("Dana Park\nProduct Engineering", for: MailFixture.work.id)
        center.draftAgents = {
            [MailAIDraftAgentChoice(id: HarnessKind.claudeCode.rawValue, name: "Claude Code"),
             MailAIDraftAgentChoice(id: HarnessKind.codex.rawValue, name: "Codex"),
             MailAIDraftAgentChoice(id: HarnessKind.antigravityCLI.rawValue, name: "Antigravity CLI")]
        }
        center.recipientDirectory.record([
            MailAddress(name: "민도윤", address: "doyun@example.net"),
            MailAddress(name: "민서현", address: "seohyun@example.com"),
        ], in: MailFixture.work.id, at: .now)

        let quoteKey = MailThreadKey(accountID: MailFixture.work.id, threadID: MailFixture.quoteThread)
        let thread = try await center.open(quoteKey)
        let last = try XCTUnwrap(thread.messages.last { !$0.isDraft })

        for appearance in WindowlessRender.Appearance.allCases {
            let window = MailWindowState()
            window.selection = quoteKey
            window.thread = thread
            window.write(.reply, account: MailFixture.work, message: last, in: thread, center: center)
            window.composition?.body = "안녕하세요, 김하늘 님.\n수정본 확인했습니다. 모니터링 범위 포함해 내일 오전까지 최종 회신드리겠습니다.\n\n-- \nDana Park\nProduct Engineering"
            window.composition?.htmlBody = "<p>안녕하세요, 김하늘 님.</p><p>수정본 <b>확인했습니다</b>. 모니터링 범위 포함해 <i>내일 오전</i>까지 최종 회신드리겠습니다.</p><ul><li>견적 금액 확인</li><li>일정 확정</li></ul>"

            let inlineHost = WindowlessRender.Host(
                AnyView(MailWorkspace(center: center, window: window, actions: MailActions(), panel: nil)
                    .frame(width: size.width, height: size.height)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)),
                size: size, appearance: appearance, alpha: 0
            )
            defer { inlineHost.close() }
            inlineHost.settle(passes: 10)
            let inlineLabels = Set(inlineHost.accessibilityElements().map(\.label))
            XCTAssertTrue(inlineLabels.contains(L10n.string("Mail field to")))
            XCTAssertTrue(inlineLabels.contains(L10n.string("Send")))
            XCTAssertTrue(inlineLabels.contains(L10n.string("Formatting")))
            if let shotsDir {
                try Self.writePNG(inlineHost.capture(), to: shotsDir.appending(path: "inline-reply-\(appearance.suffix).png"))
            }

            XCTAssertTrue(inlineHost.hosting.pressAccessibilityElement(labelled: L10n.string("Formatting")))
            inlineHost.settle(passes: 8)
            let fmtLabels = Set(inlineHost.accessibilityElements().map(\.label))
            XCTAssertTrue(fmtLabels.contains(L10n.string("Bold")))
            XCTAssertTrue(fmtLabels.contains(L10n.string("Add link…")))
            if let shotsDir {
                try Self.writePNG(inlineHost.capture(), to: shotsDir.appending(path: "rich-toolbar-\(appearance.suffix).png"))
            }

            window.openAIDraftPrompt(in: center)
            window.aiDraft.promptText = "모니터링 범위 고맙다고 하고 목요일까지 회신한다고 짧게 써 줘"
            inlineHost.settle(passes: 8)
            XCTAssertTrue(inlineHost.accessibilityElements().contains { $0.label == L10n.string("Drafting instructions") })
            if let shotsDir {
                try Self.writePNG(inlineHost.capture(), to: shotsDir.appending(path: "ai-draft-prompt-\(appearance.suffix).png"))
            }

            if var active = window.composition {
                window.aiDraft.applyDraft(
                    "김하늘 님, 수정본 감사합니다.\n모니터링 범위를 추가해 주셔서 큰 도움이 됩니다. 내부 검토를 마치는 대로 목요일 오전까지 회신드리겠습니다.",
                    attribution: MailAIDraftAttribution(harnessID: HarnessKind.claudeCode.rawValue, name: "Claude Code"),
                    into: &active,
                    signature: center.signature(for: MailFixture.work.id)
                )
                window.composition = active
            }
            inlineHost.settle(passes: 8)
            let afterAI = Set(inlineHost.accessibilityElements().map(\.label))
            XCTAssertTrue(afterAI.contains(L10n.string("Undo")))
            XCTAssertTrue(afterAI.contains(L10n.string("Mail field cc")),
                          "Cc button must remain visible alongside AI draft attribution")
            if let shotsDir {
                try Self.writePNG(inlineHost.capture(), to: shotsDir.appending(path: "ai-draft-applied-undo-\(appearance.suffix).png"))
            }

            let newWindow = MailWindowState()
            newWindow.write(.new, account: MailFixture.work, center: center)
            newWindow.composition?.to = "민도윤 <doyun@example.net>"
            newWindow.composition?.subject = "4분기 릴리스 일정 공유"
            newWindow.composition?.body = "안녕하세요.\n4분기 릴리스 일정을 정리해 공유드립니다.\n\n-- \nDana Park\nProduct Engineering"
            let composeHost = WindowlessRender.Host(
                AnyView(MailWorkspace(center: center, window: newWindow, actions: MailActions(), panel: nil)
                    .frame(width: size.width, height: size.height)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)),
                size: size, appearance: appearance, alpha: 0
            )
            defer { composeHost.close() }
            composeHost.settle(passes: 10)
            XCTAssertTrue(composeHost.accessibilityElements().contains { $0.label == L10n.string("Mail field subject") })
            if let shotsDir {
                try Self.writePNG(composeHost.capture(), to: shotsDir.appending(path: "new-mail-\(appearance.suffix).png"))
            }

            let forwardWindow = MailWindowState()
            forwardWindow.write(.forward, account: MailFixture.work, message: last, in: thread, center: center)
            let forwardHost = WindowlessRender.Host(
                AnyView(MailWorkspace(center: center, window: forwardWindow, actions: MailActions(), panel: nil)
                    .frame(width: size.width, height: size.height)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)),
                size: size, appearance: appearance, alpha: 0
            )
            defer { forwardHost.close() }
            forwardHost.settle(passes: 10)
            if let shotsDir {
                try Self.writePNG(forwardHost.capture(), to: shotsDir.appending(path: "forward-\(appearance.suffix).png"))
            }

            let suggestSize = NSSize(width: 460, height: 220)
            let suggestHost = WindowlessRender.Host(
                AnyView(VStack(alignment: .leading, spacing: 0) {
                    MailRecipientField(
                        label: L10n.string("Mail field to"),
                        text: .constant("김하늘 <haneul@vendor.example>"),
                        center: center,
                        initialInput: "민",
                        usesPopover: false
                    )
                    Spacer()
                }
                .padding(16)
                .frame(width: suggestSize.width, height: suggestSize.height, alignment: .topLeading)
                .background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)),
                size: suggestSize, appearance: appearance, alpha: 0
            )
            defer { suggestHost.close() }
            await suggestHost.settle(until: {
                suggestHost.accessibilityElements().contains { $0.label.contains("민도윤") }
            })
            suggestHost.settle(passes: 6)
            if let shotsDir {
                try Self.writePNG(suggestHost.capture(), to: shotsDir.appending(path: "recipient-suggestions-\(appearance.suffix).png"))
            }

            let sigSize = NSSize(width: 480, height: 320)
            let sigHost = WindowlessRender.Host(
                AnyView(MailSignatureSheet(accountID: MailFixture.work.id, address: MailFixture.work.address, defaults: defaults)
                    .frame(width: sigSize.width, height: sigSize.height)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)),
                size: sigSize, appearance: appearance, alpha: 0
            )
            defer { sigHost.close() }
            sigHost.settle(passes: 8)
            if let shotsDir {
                try Self.writePNG(sigHost.capture(), to: shotsDir.appending(path: "signature-setting-\(appearance.suffix).png"))
            }
        }
    }

    private static func writePNG(_ capture: WindowlessRender.Capture, to url: URL) throws {
        guard let png = capture.bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: url)
    }
}
