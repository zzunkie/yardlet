import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsConnectorDirectoryTests: XCTestCase {
    private struct Unreachable: ConnectorHTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.notConnectedToInternet) }
    }

    private func entry(_ address: String? = nil, key: MCPRegistryEntry.KeyHeader? = nil, program: MCPRegistryEntry.Package? = nil,
                       limitation: MCPRegistryEntry.Limitation? = nil) throws -> MCPRegistryEntry {
        let remote = try address.map { MCPRegistryEntry.Remote(url: try XCTUnwrap(URL(string: $0)), keyHeader: key) }
        return MCPRegistryEntry(name: "com.example/notes", title: "Notes", summary: "", version: "1", website: nil,
                                repository: nil, icons: [], remote: remote, package: program, limitation: limitation,
                                sources: [.official], stars: nil)
    }

    private func header(_ name: String, prefix: String = "") -> MCPRegistryEntry.KeyHeader {
        .init(name: name, prefix: prefix,
              input: .init(name: "key", summary: "", isRequired: true, isSecret: true, defaultValue: nil))
    }

    private func program(_ kind: MCPRegistryEntry.Package.Kind) -> MCPRegistryEntry.Package {
        .init(kind: kind, identifier: "notes", version: nil, runtimeArguments: [], packageArguments: [], argumentInputs: [],
              environment: [])
    }

    func testAnEntrySaysWhatItNeeds() throws {
        let address = "https://mcp.example.com/mcp"
        XCTAssertNil(try entry(address).need)
        XCTAssertEqual(try entry(address, key: header("authorization", prefix: "Bearer ")).need, L10n.string("API key"))
        XCTAssertEqual(try entry(address, key: header("X-Key")).need, L10n.format("API key in the %@ header", "X-Key"))
        for (kind, runtime) in [(MCPRegistryEntry.Package.Kind.npm, "npx"), (.pypi, "uvx"), (.oci, "Docker")] {
            let local = try entry(program: program(kind))
            XCTAssertEqual(local.need, ConnectorProgramWords.runs(with: runtime, package: "notes"))
            XCTAssertFalse(local.isOutOfReach)
        }
        let limits: [MCPRegistryEntry.Limitation] = [.oldTransport, .addressPerAccount, .headers, .packageKind, .dockerOptions,
                                                     .nothingToRun]
        let unusable = try limits.map { try entry(limitation: $0) }
        XCTAssertTrue(unusable.allSatisfy(\.isOutOfReach))
        XCTAssertEqual(Set(unusable.compactMap(\.need)).count, limits.count)
        XCTAssertEqual(try entry().need, unusable.last?.need)
    }

    func testAServerThatWasAddedIsKnownHoweverItsAddressIsWritten() throws {
        let added = Set([MCPServerAddress.canonical(try XCTUnwrap(URL(string: "https://mcp.example.com/mcp")))])
        XCTAssertTrue(try entry("https://MCP.example.com:443/mcp/").isAdded(at: added))
        XCTAssertFalse(try entry("https://mcp.example.com/other").isAdded(at: added))
        XCTAssertFalse(try entry(program: program(.npm)).isAdded(at: added))
    }

    func testAKeyGoesIntoTheHeaderTheServerAsksFor() async throws {
        let url = try XCTUnwrap(URL(string: "https://mcp.example.com/mcp"))
        let bearer = header("Authorization", prefix: "Bearer ")
        for (key, name, kept) in [(header("X-Key"), "X-Key", "abc"), (bearer, nil, "abc"), (nil, nil, nil)]
            as [(MCPRegistryEntry.KeyHeader?, String?, String?)] {
            let credentials = InMemoryConnectorCredentialStore()
            let center = ConnectorCenter(environment: ConnectorCenter.Environment(
                repository: InMemoryConnectorRepository(), credentials: credentials, http: Unreachable(), userAgent: nil,
                sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1"))
            try await center.add(try entry(url.absoluteString, key: key), at: url, header: key, key: " abc\n")
            let record = try XCTUnwrap(center.connectors.first)
            await center.waitForConnection(record.id)
            XCTAssertEqual(record.name, "Notes")
            XCTAssertEqual(record.tokenHeader, name)
            XCTAssertEqual(try credentials.load(record.credentialID)?.accessToken, kept)
            XCTAssertEqual(center.addedAddresses, [MCPServerAddress.canonical(url)])
        }
    }

    func testAGoogleAppNeedsBothValuesInTheirOwnFields() {
        let id = "123-abc.apps.googleusercontent.com", secret = "GOCSPX-abcdefghijklmnop"
        XCTAssertTrue(GoogleClientDraft(id: id, secret: secret).valid)
        for draft in [GoogleClientDraft(), GoogleClientDraft(id: id), GoogleClientDraft(secret: secret),
                      GoogleClientDraft(id: secret, secret: id)] {
            XCTAssertFalse(draft.valid)
        }
    }
}
