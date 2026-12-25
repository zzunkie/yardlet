import Foundation
import FoundationNetworking
import XCTest
@testable import NativeHarnessClient

final class WindowsHTTPTransportTests: XCTestCase {
    private func call(_ address: String = "https://tools.example/mcp", method: String = "POST") throws -> URLRequest {
        var request = URLRequest(url: try XCTUnwrap(URL(string: address)))
        request.httpMethod = method
        request.setValue("Bearer made-up", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if method == "POST" { request.httpBody = Data("{}".utf8) }
        return request
    }

    func testACallThatMovedKeepsItsContent() throws {
        for status in [307, 308] {
            let next = try XCTUnwrap(WindowsHTTPTransport.redirected(call(), status: status, to: "/mcp/"))
            XCTAssertEqual(next.url?.absoluteString, "https://tools.example/mcp/")
            XCTAssertEqual(next.httpMethod, "POST")
            XCTAssertEqual(next.httpBody, Data("{}".utf8))
            XCTAssertEqual(next.value(forHTTPHeaderField: "Authorization"), "Bearer made-up")
        }
        for status in [301, 302, 303] {
            let next = try XCTUnwrap(WindowsHTTPTransport.redirected(call(), status: status, to: "/done"))
            XCTAssertEqual(next.httpMethod, "GET")
            XCTAssertNil(next.httpBody)
            XCTAssertNil(next.value(forHTTPHeaderField: "Content-Type"))
        }
    }

    func testAnotherServerNeverGetsTheSignIn() throws {
        for place in ["https://other.example/mcp", "https://tools.example:8443/mcp", "//other.example/mcp"] {
            let next = try XCTUnwrap(WindowsHTTPTransport.redirected(call(), status: 307, to: place))
            XCTAssertNil(next.value(forHTTPHeaderField: "Authorization"), place)
        }
        let same = try XCTUnwrap(WindowsHTTPTransport.redirected(call(), status: 307, to: "https://TOOLS.example:443/x"))
        XCTAssertNotNil(same.value(forHTTPHeaderField: "Authorization"))
    }

    func testOnlyARealMoveIsFollowed() throws {
        XCTAssertNil(WindowsHTTPTransport.redirected(try call(), status: 200, to: "/x"))
        XCTAssertNil(WindowsHTTPTransport.redirected(try call(), status: 307, to: nil))
        XCTAssertNil(WindowsHTTPTransport.redirected(try call(), status: 307, to: "http://tools.example/mcp"))
        XCTAssertNil(WindowsHTTPTransport.redirected(try call(), status: 307, to: "file:///C:/x"))
        XCTAssertNotNil(WindowsHTTPTransport.redirected(try call("http://localhost:3845/mcp"), status: 307, to: "/mcp/"))
    }

    func testRepeatedFieldsAreJoined() {
        let fields = WindowsHTTPTransport.fields(
            in: "HTTP/1.1 200 OK\r\nLink: <a>; rel=next\r\nlink: <b>; rel=last\r\nMcp-Session-Id: s:1\r\nEmpty:\r\n\r\n")
        XCTAssertEqual(fields, ["Link": "<a>; rel=next, <b>; rel=last", "Mcp-Session-Id": "s:1", "Empty": ""])
    }

    func testAProxyOfTheEnvironmentIsUsed() {
        XCTAssertEqual(WindowsHTTPTransport.proxy(in: [:]), .system)
        XCTAssertEqual(WindowsHTTPTransport.proxy(in: ["HTTPS_PROXY": "http://10.0.0.2:7890", "NO_PROXY": ".corp.example"]),
                       .named("10.0.0.2:7890", exceptions: "<local>;*.corp.example"))
        XCTAssertNil(WindowsHTTPTransport.proxy(in: ["HTTPS_PROXY": "http://name:word@10.0.0.2:7890"]))
        XCTAssertNil(WindowsHTTPTransport.proxy(in: ["ALL_PROXY": "socks5://10.0.0.2:1080"]))
    }

    func testAServerOnThisPCIsAskedDirectly() throws {
        for address in ["http://localhost:3845/mcp", "http://127.0.0.1:1/", "http://[::1]:8080/"] {
            XCTAssertTrue(WindowsHTTPTransport.goesDirect(try XCTUnwrap(URL(string: address))), address)
        }
        XCTAssertFalse(WindowsHTTPTransport.goesDirect(try XCTUnwrap(URL(string: "https://tools.example/"))))
    }

    func testACallIsAnsweredAtItsReplyWhileTheStreamStaysOpen() throws {
        let url = try XCTUnwrap(URL(string: "https://tools.example/mcp"))
        func answer(_ status: Int, _ type: String) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type]))
        }
        let stream = try answer(200, "text/event-stream; charset=utf-8")
        for end in ["\n", "\r\n"] {
            let watch = MCPReplyWatch(id: 3)
            var data = Data()
            func isAnswered(after text: String) -> Bool {
                data.append(Data(text.utf8))
                return watch.isAnswered(stream, data)
            }
            XCTAssertFalse(isAnswered(after: ""))
            XCTAssertFalse(isAnswered(after: "data: {\"method\":\"notifications/progress\"}\(end)\(end)"))
            XCTAssertFalse(isAnswered(after: "data: {\"id\":2,\"result\":{}}\(end)\(end)"))
            XCTAssertFalse(isAnswered(after: "data: {\"id\":3,\"res"))
            XCTAssertFalse(isAnswered(after: "ult\":{\"ok\":true}}\(end)"))
            XCTAssertTrue(isAnswered(after: end))
            XCTAssertEqual(try MCPHTTPClient.reply(to: 3, in: data, contentType: "text/event-stream")["result"]?["ok"], .bool(true))
        }
        let reply = Data("data: {\"id\":3,\"result\":{}}\n\n".utf8)
        XCTAssertFalse(MCPReplyWatch(id: 3).isAnswered(try answer(200, "application/json"), reply))
        XCTAssertFalse(MCPReplyWatch(id: 3).isAnswered(try answer(500, "text/event-stream"), reply))
        XCTAssertTrue(MCPReplyWatch(id: nil).isAnswered(stream, Data()), "A notification has no reply to wait for")
        XCTAssertFalse(MCPReplyWatch(id: nil).isAnswered(try answer(202, "application/json"), Data()))
    }

    func testAnUnreachableServerSaysSo() {
        XCTAssertEqual(WindowsHTTPTransport.failure(12029).code, .cannotConnectToHost)
        XCTAssertEqual(WindowsSystemErrorWords.of(WindowsHTTPTransport.failure(12029) as NSError), L10n.string("Couldn't connect to the server."))
        let expired = WindowsHTTPTransport.failure(12175, certificateFaults: 0x28)
        XCTAssertEqual(WindowsSystemErrorWords.of(expired as NSError),
                       L10n.string("The server's certificate has expired, or the date and time of this PC are wrong."))
        XCTAssertEqual(WindowsHTTPTransport.failure(12175, certificateFaults: 0x8).code, .secureConnectionFailed)
        XCTAssertEqual(WindowsHTTPTransport.failure(12030).code, .networkConnectionLost)
        XCTAssertEqual(WindowsHTTPTransport.failure(12002).code, .timedOut)
        XCTAssertEqual(WindowsHTTPTransport.failure(12017).code, .cancelled)
    }
}
