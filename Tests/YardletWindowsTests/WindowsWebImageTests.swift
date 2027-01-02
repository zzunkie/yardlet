import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsWebImageTests: XCTestCase {
    func testAWebImageIsFetchedOnlyFromAPublicHTTPSAddress() throws {
        for address in ["93.184.215.14", "2606:2800:21f:cb07:6820:80da:af6b:8b2c", "8.8.8.8"] {
            XCTAssertTrue(TranscriptWebImageLoader.isPublic(address: address), address)
        }
        for address in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.169.254",
                        "100.64.0.1", "0.0.0.0", "224.0.0.1", "198.18.0.1", "::1", "::", "fe80::1", "fd00::1", "ff02::1",
                        "::ffff:127.0.0.1", "::ffff:10.0.0.1", "64:ff9b::a00:1", "fe80::1%12", "not an address"] {
            XCTAssertFalse(TranscriptWebImageLoader.isPublic(address: address), address)
        }
        for url in ["http://93.184.215.14/a.png", "https://127.0.0.1/a.png", "https://localhost/a.png",
                    "https://[::1]/a.png", "https://169.254.169.254/latest/meta-data", "https://10.0.0.1/a.png",
                    "file:///C:/Windows/win.ini", "data:image/png;base64,AAAA"] {
            XCTAssertFalse(TranscriptWebImageLoader.isAllowed(try XCTUnwrap(URL(string: url))), url)
        }
        XCTAssertTrue(TranscriptWebImageLoader.isAllowed(try XCTUnwrap(URL(string: "https://93.184.215.14/a.png"))))
    }

    func testAProxyOfWindowsIsReadForSecureAddresses() {
        for list in ["proxy.example:8080", "http=other.example:1;https=proxy.example:8080", "http://proxy.example:8080"] {
            XCTAssertEqual(WindowsWebImageFetch.secureProxy(in: list), "proxy.example:8080", list)
        }
        for list in ["", "http=other.example:1", "socks=other.example:1080"] {
            XCTAssertNil(WindowsWebImageFetch.secureProxy(in: list), list)
        }
    }

    func testOnlyAPictureIsTaken() {
        for type in ["image/png", "IMAGE/JPEG", "image/webp"] { XCTAssertTrue(TranscriptWebImageLoader.isImage(type: type), type) }
        for type in ["image/svg+xml", "text/html", "", nil] { XCTAssertFalse(TranscriptWebImageLoader.isImage(type: type), type ?? "none") }
    }

    @MainActor
    func testAWebImageLoadsOnlyWhenAskedAndStaysInMemory() async throws {
        let address = try XCTUnwrap(URL(string: "https://images.example.com/chart.png")), bytes = Data([1, 2, 3])
        var images: TranscriptWebImages? = TranscriptWebImages(fetch: { $0 == address ? bytes : nil })
        XCTAssertNil(images?.phase(address))
        images?.load(address)
        XCTAssertEqual(images?.phase(address), .loading)
        try await wait { images?.loaded(address) != nil }
        let memory = try XCTUnwrap(images?.loaded(address))
        XCTAssertEqual(ConversationPicture(key: "", name: "", source: .url(memory)).inlineData, bytes)

        let other = try XCTUnwrap(URL(string: "https://images.example.com/none.png"))
        images?.load(other)
        try await wait { images?.phase(other) == .failed }

        images = nil
        try await wait { TranscriptMemoryImages.shared.data(for: memory) == nil }
    }

    func testStoppingAnswersAtOnceWhileTheServerStillHangs() async throws {
        let address = try XCTUnwrap(URL(string: "https://hanging.example/a.png"))
        let started = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
        let load = Task {
            await WindowsWebImageFetch.load(address) { _, stop in
                started.signal()
                gate.wait()
                XCTAssertTrue(stop.isOver)
                defer { ended.signal() }
                return Data([1])
            }
        }
        await pass(started)
        load.cancel()
        let nothing = await load.value
        XCTAssertNil(nothing)
        gate.signal()
        await pass(ended)

        let late = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await WindowsWebImageFetch.load(address) { _, _ in Data([1]) }
        }.value
        XCTAssertNil(late)
        let data = await WindowsWebImageFetch.load(address) { _, _ in Data([1]) }
        XCTAssertEqual(data, Data([1]))
    }

    func testARealWebImageLoadsForReview() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let image = environment["YARDLET_WEB_IMAGE_QA_URL"].flatMap(URL.init(string:)),
              let page = environment["YARDLET_WEB_IMAGE_QA_PAGE"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Set YARDLET_WEB_IMAGE_QA_URL and YARDLET_WEB_IMAGE_QA_PAGE")
        }
        let data = await WindowsWebImageFetch.load(image)
        XCTAssertNotNil(data.flatMap { ImagePixelSize(head: $0) }, "An image, read as one")
        let refused = await WindowsWebImageFetch.load(page)
        XCTAssertNil(refused, "A page is not an image")
    }

    private func pass(_ semaphore: DispatchSemaphore) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                semaphore.wait()
                continuation.resume()
            }
        }
    }

    @MainActor
    private func wait(until isDone: () -> Bool) async throws {
        for _ in 0..<3_000 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone())
    }
}
