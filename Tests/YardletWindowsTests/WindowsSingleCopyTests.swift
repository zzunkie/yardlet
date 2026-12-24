import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsSingleCopyTests: XCTestCase {
    private let key = "check \(ProcessInfo.processInfo.processIdentifier) \(Foundation.UUID().uuidString)"

    func testCopiesWithTheSameDataFolderShareAKey() {
        XCTAssertEqual(WindowsSingleCopy.key(forFolder: "C:\\Users\\Dana\\AppData\\Local\\Yardlet\\"), "c:/users/dana/appdata/local/yardlet")
        XCTAssertEqual(WindowsSingleCopy.key(forFolder: "c:/users/dana/appdata/local/yardlet"),
                       WindowsSingleCopy.key(forFolder: "C:\\Users\\Dana\\AppData\\Local\\Yardlet"))
        XCTAssertNotEqual(WindowsSingleCopy.key(forFolder: "C:\\one\\Yardlet"), WindowsSingleCopy.key(forFolder: "C:\\two\\Yardlet"))
        XCTAssertEqual(WindowsSingleCopy.key(forFolder: String(repeating: "a", count: 900)).count, 200)
    }

    func testASecondStartHandsOverToTheCopyThatIsOpen() async throws {
        let claim = try WindowsSingleCopy.Claim(key: key)
        XCTAssertTrue(claim.take(within: 0))
        defer { claim.close() }
        let opened = expectation(description: "opened")
        let received = expectation(description: "link")
        let link = try XCTUnwrap(URL(string: "yardlet-remote://pair?code=1"))
        let receiver = WindowsLinkReceiver(key: key, open: { opened.fulfill() }, receive: {
            XCTAssertEqual($0, link)
            received.fulfill()
        })
        defer { receiver.remove() }

        XCTAssertTrue(WindowsLinkForwarding.forward(nil, key: key))
        XCTAssertTrue(WindowsLinkForwarding.forward(link, key: key))
        XCTAssertFalse(WindowsLinkForwarding.forward(nil, key: key + " other"))
        await fulfillment(of: [opened, received], timeout: 5)

        receiver.remove()
        XCTAssertFalse(WindowsLinkForwarding.isListening(key: key))
        XCTAssertFalse(WindowsLinkForwarding.forward(link, key: key), "a copy that is quitting takes no more links")
    }

    func testAStartWaitsForACopyThatIsClosingAndGivesUpOnOneThatNeverAnswers() async throws {
        let key = key
        let claim = try WindowsSingleCopy.Claim(key: key)
        XCTAssertTrue(claim.take(within: 0))
        let beside = await Self.start(key: key, quietLimit: 0.5)
        XCTAssertEqual(beside, .besideAnother)

        async let next = Self.start(key: key, quietLimit: 20)
        try await Task.sleep(for: .milliseconds(400))
        claim.close()
        let started = await next
        XCTAssertEqual(started, .only)
    }

    func testAStartOutlastsTheRuntimeOfAnotherCopyBeingInstalled() {
        XCTAssertGreaterThan(WindowsSingleCopy.quietLimit, TimeInterval(WindowsAppRuntimeDeployment.startLimit))
    }

    func testAStartDoesNotOpenBesideACopyItMayNotReach() async throws {
        let key = key
        let mutex = try XCTUnwrap(Self.unreachableMutex(named: WindowsSingleCopy.Claim.name(key: key)))
        let start = await Self.start(key: key, deafLimit: 0.5)
        XCTAssertEqual(start, .administratorsCopy)
        XCTAssertNotNil(start.note)

        async let next = Self.start(key: key, deafLimit: 20)
        try await Task.sleep(for: .milliseconds(400))
        CloseHandle(mutex)
        let started = await next
        XCTAssertEqual(started, .only, "the other copy has ended")
    }

    func testOnlyTheInstallersOwnStartsComeBeforeTheClaim() {
        XCTAssertTrue(VelopackStart.isHook(["Yardlet.exe", "--veloapp-install", "1.2.3"]))
        XCTAssertTrue(VelopackStart.isHook(["Yardlet.exe", "--veloapp-uninstall", "1.2.3"]))
        XCTAssertFalse(VelopackStart.isHook(["Yardlet.exe"]))
        XCTAssertFalse(VelopackStart.isHook(["Yardlet.exe", "yardlet-remote://pair?code=--veloapp-install"]))
    }

    private nonisolated static func start(key: String, quietLimit: TimeInterval = 20,
                                          deafLimit: TimeInterval = 10) async -> WindowsSingleCopy.Start {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: WindowsSingleCopy.start(link: nil, key: key, quietLimit: quietLimit,
                                                                       deafLimit: deafLimit))
            }
        }
    }

    private static func unreachableMutex(named name: String) -> HANDLE? {
        var nobody = ACL()
        var descriptor = SECURITY_DESCRIPTOR()
        return withUnsafeMutablePointer(to: &nobody) { nobody in
            withUnsafeMutablePointer(to: &descriptor) { descriptor in
                guard InitializeAcl(nobody, DWORD(MemoryLayout<ACL>.size), DWORD(ACL_REVISION)),
                      InitializeSecurityDescriptor(descriptor, DWORD(SECURITY_DESCRIPTOR_REVISION)),
                      SetSecurityDescriptorDacl(descriptor, true, nobody, false) else { return nil }
                var attributes = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                                     lpSecurityDescriptor: descriptor, bInheritHandle: false)
                return name.withCString(encodedAs: UTF16.self) { CreateMutexW(&attributes, false, $0) }
            }
        }
    }
}
