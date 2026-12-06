import Foundation
import PDFKit
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

/// Yardlet's own Microsoft 365 servers (docs/CONNECTORS.md, "Microsoft 365"): one sign-in per
/// Microsoft account as a public client with PKCE on the fixed loopback, the account named by its
/// Graph profile, refreshes that name the permissions and keep the rotated refresh token, and the
/// Graph requests behind Outlook mail and calendar, OneDrive, and Teams tools, with the harness
/// asking before every write. Microsoft is a local fake here: nothing leaves the machine and no
/// real account signs in.
@MainActor
final class MicrosoftConnectorTests: XCTestCase {
    private func makeCenter(
        microsoft: FakeMicrosoft = FakeMicrosoft(),
        agent: FakeUserAgent = FakeUserAgent(),
        credentials: InMemoryConnectorCredentialStore = InMemoryConnectorCredentialStore(),
        builtIn: Bool = true,
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> ConnectorCenter {
        var environment = ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(), credentials: credentials, http: microsoft, userAgent: agent,
            sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9", now: now)
        environment.microsoft = FakeMicrosoft.endpoints
        environment.microsoftBuiltInApp = builtIn ? MicrosoftOAuth.BuiltInApp(clientID: FakeMicrosoft.clientID) : nil
        environment.timeZone = { TimeZone(identifier: "Asia/Seoul")! }
        return ConnectorCenter(environment: environment)
    }

    private func signedIn(
        _ services: Set<LocalConnectorService> = Set(LocalConnectorService.microsoft),
        microsoft: FakeMicrosoft = FakeMicrosoft(),
        agent: FakeUserAgent = FakeUserAgent(),
        credentials: InMemoryConnectorCredentialStore = InMemoryConnectorCredentialStore(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) async throws -> (ConnectorCenter, ConnectorCenter.ServiceAccount) {
        let center = makeCenter(microsoft: microsoft, agent: agent, credentials: credentials, now: now)
        let account = try XCTUnwrap(center.addAccount(services: services))
        await center.waitForConnection(account.id)
        let settled = try XCTUnwrap(center.microsoftAccounts.first)
        XCTAssertEqual(settled.services.map(\.status), Array(repeating: .connected, count: services.count),
                       settled.services.compactMap { center.failures[$0.id] }.joined(separator: "; "))
        return (center, settled)
    }

    private func call(_ center: ConnectorCenter, _ name: String, _ arguments: [String: ToolJSON] = [:],
                      folders: [URL] = [], taskID: UUID? = nil) async throws -> AgentToolResult {
        try XCTUnwrapAsync(await center.callNamingTheOnlyAccount(name, arguments,
                                                                 for: ConnectorToolContext(taskID: taskID, workspaceRoots: folders)))
    }

    private func json(_ result: AgentToolResult, file: StaticString = #filePath, line: UInt = #line) throws -> ToolJSON {
        XCTAssertFalse(result.isError, result.text, file: file, line: line)
        return try JSONDecoder().decode(ToolJSON.self, from: Data(result.text.utf8))
    }

    // MARK: - Sign-in

    /// The browser goes to the common tenant's authorization page with the app's client ID, the
    /// services' Graph permissions with offline access and the profile, the account chooser,
    /// PKCE, and the fixed loopback; the code is exchanged with no secret; Graph's profile names
    /// the account and its four connectors.
    func testAnAccountSignsInAsAPublicClientAndIsNamedByItsProfile() async throws {
        let microsoft = FakeMicrosoft()
        let agent = FakeUserAgent()
        let credentials = InMemoryConnectorCredentialStore()
        let (center, account) = try await signedIn(microsoft: microsoft, agent: agent, credentials: credentials)

        XCTAssertEqual(account.address, "person@contoso.test")
        XCTAssertEqual(account.services.map(\.slug), ["outlook", "outlook_calendar", "onedrive", "teams"])
        XCTAssertEqual(agent.loopbackPorts, [ConnectorOAuth.registeredClientRedirectPort])
        let opened = try XCTUnwrap(agent.opened.first)
        XCTAssertEqual(opened.host(), "login.microsoft.test")
        XCTAssertEqual(opened.path(), "/common/oauth2/v2.0/authorize")
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["client_id"], FakeMicrosoft.clientID)
        XCTAssertEqual(query["prompt"], "select_account")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertNil(query["resource"])
        XCTAssertEqual(query["scope"], "offline_access User.Read Mail.ReadWrite Mail.Send Calendars.ReadWrite Files.ReadWrite "
            + "Chat.Read ChatMessage.Send Team.ReadBasic.All Channel.ReadBasic.All ChannelMessage.Send")

        let exchange = try XCTUnwrap(microsoft.tokenForms.first)
        XCTAssertEqual(exchange["grant_type"], "authorization_code")
        XCTAssertEqual(exchange["client_id"], FakeMicrosoft.clientID)
        XCTAssertNil(exchange["client_secret"], "A public client sends no secret")
        let stored = try XCTUnwrap(try credentials.load(account.id))
        XCTAssertEqual(stored.tokenEndpoint?.absoluteString, "https://login.microsoft.test/common/oauth2/v2.0/token")
        XCTAssertEqual(stored.refreshScope, query["scope"])
        XCTAssertEqual(center.record(account.services[0].id)?.displayName, "Outlook Mail · person@contoso.test")
    }

    func testWithoutAnAppNoBrowserOpens() async throws {
        let agent = FakeUserAgent()
        let center = makeCenter(agent: agent, builtIn: false)
        XCTAssertFalse(center.canSignInWithMicrosoft)
        let account = try XCTUnwrap(center.addAccount(services: [.outlookMail]))
        await center.waitForConnection(account.id)
        XCTAssertEqual(center.failures[account.id], MicrosoftSignInError.noApp.errorDescription)
        XCTAssertTrue(agent.opened.isEmpty)

        // An app of the person's own, in one directory, signs in there instead.
        center.saveMicrosoftApp(clientID: " \(FakeMicrosoft.clientID) ", tenant: "contoso.onmicrosoft.com")
        XCTAssertEqual(center.microsoftApp, MicrosoftOAuth.App(clientID: FakeMicrosoft.clientID, tenant: "contoso.onmicrosoft.com"))
        center.connect(account.id)
        await center.waitForConnection(account.id)
        XCTAssertEqual(agent.opened.first?.path(), "/contoso.onmicrosoft.com/oauth2/v2.0/authorize")
        XCTAssertEqual(center.record(account.id)?.status, .connected)
    }

    /// Microsoft rotates refresh tokens: a refresh names the permissions again and keeps the new
    /// one; a refresh Microsoft refuses leaves every service of the account needing sign-in.
    func testRefreshNamesThePermissionsKeepsTheRotatedTokenAndARefusalNeedsSignIn() async throws {
        let microsoft = FakeMicrosoft()
        let credentials = InMemoryConnectorCredentialStore()
        let (center, account) = try await signedIn([.outlookMail, .oneDrive], microsoft: microsoft, credentials: credentials)
        microsoft.forgetAccessTokens()
        _ = try json(try await call(center, "outlook_list_folders"))
        let refresh = try XCTUnwrap(microsoft.tokenForms.last)
        XCTAssertEqual(refresh["grant_type"], "refresh_token")
        XCTAssertEqual(refresh["scope"], "offline_access User.Read Mail.ReadWrite Mail.Send Files.ReadWrite")
        XCTAssertEqual(try credentials.load(account.id)?.refreshToken, "refresh-2")

        microsoft.revokeRefreshTokens()
        microsoft.forgetAccessTokens()
        let failed = try await call(center, "onedrive_list_folder")
        XCTAssertTrue(failed.isError)
        XCTAssertTrue(failed.text.contains("sign in again"), failed.text)
        XCTAssertEqual(center.microsoftAccounts.first?.services.map(\.status), [.signInRequired, .signInRequired])
    }

    // MARK: - Tools

    func testMailDownloadsTheListedAttachmentInTheCallingTask() async throws {
        let bytes = try mailAttachmentPDF("Outlook report")
        let microsoft = FakeMicrosoft(attachment: bytes)
        let (center, _) = try await signedIn([.outlookMail], microsoft: microsoft)
        let task = UUID()
        let read = "outlook_get_message"
        let message = try json(try await call(center, read, ["messageId": .string("report"), "attachmentId": .null], taskID: task))
        let file = try XCTUnwrap(message["attachments"]?.arrayValue?.first)
        let id = try XCTUnwrap(file["attachmentId"])
        XCTAssertEqual(file["filename"], .string("../../report.pdf"))
        XCTAssertEqual(file["size"], .integer(Int64(bytes.count)))
        XCTAssertEqual(file["mimeType"], .string("application/pdf"))

        let arguments: [String: ToolJSON] = ["messageId": .string("report"), "attachmentId": id]
        let download = try json(try await call(center, read, arguments, taskID: task))
        let url = try checkedMailDownload(download, taskID: task)
        XCTAssertEqual(url.lastPathComponent, "report.pdf")
        XCTAssertEqual(download["mimeType"], file["mimeType"])
        XCTAssertEqual(download["size"], file["size"])
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertTrue(PDFDocument(url: url)?.string?.contains("Outlook report") == true)
        XCTAssertEqual(microsoft.graphRequests.suffix(2).compactMap(\.url).map { $0.path(percentEncoded: true) }, [
            "/v1.0/me/messages/report/attachments/doc%3D", "/v1.0/me/messages/report/attachments/doc%3D/$value"
        ])

        let requests = microsoft.graphRequests.count
        for invalid in [["messageId": ToolJSON.string("report"), "attachmentId": .string("..")],
                        ["messageId": .string(".."), "attachmentId": id]] {
            let refused = try await call(center, read, invalid, taskID: task)
            XCTAssertTrue(refused.isError)
        }
        let noTask = try await call(center, read, arguments)
        XCTAssertTrue(noTask.isError)
        XCTAssertEqual(microsoft.graphRequests.count, requests)
        let large = try await call(center, read, ["messageId": .string("report"), "attachmentId": .string("large")], taskID: task)
        XCTAssertTrue(large.isError && large.text.contains(String(MailAttachmentDownload.maximumBytes)), large.text)
        XCTAssertEqual(microsoft.graphRequests.count, requests + 1)
    }

    func testAttachmentTransportRefusesDeclaredAndStreamedOversizeResponses() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AttachmentResponseProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let http: any ConnectorHTTPTransport = URLSessionConnectorTransport(session: session)
        for path in ["declared", "chunked"] {
            let request = URLRequest(url: URL(string: "https://graph.test/\(path)")!)
            do {
                _ = try await http.send(request, maximumBytes: 8)
                XCTFail("Oversized \(path) body was accepted")
            } catch let limit as ConnectorResponseLimit {
                XCTAssertEqual(limit.maximumBytes, 8)
            }
        }
        let exact = URLRequest(url: URL(string: "https://graph.test/exact")!)
        let (data, response) = try await http.send(exact, maximumBytes: 8)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(data, Data(repeating: 1, count: 8))
    }

    func testMailSearchesSendsRepliesAndAttachesFilesThroughGraph() async throws {
        let microsoft = FakeMicrosoft()
        let (center, _) = try await signedIn([.outlookMail], microsoft: microsoft)

        let found = try json(try await call(center, "outlook_search_messages", ["query": .string("from:ana invoice")]))
        let search = try XCTUnwrap(microsoft.graphRequests.last?.url)
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["$search"], "\"from:ana invoice\"")
        XCTAssertNil(items["$orderby"], "Graph takes no $orderby with $search")
        XCTAssertEqual(found["messages"]?.arrayValue?.first?["from"], .string("Ana <ana@contoso.test>"))
        XCTAssertEqual(found["nextPageToken"], .string("https://graph.microsoft.test/v1.0/me/messages?$skiptoken=2"))

        // A page link that points elsewhere is refused before any request carries the token.
        let before = microsoft.graphRequests.count
        let foreign = try await call(center, "outlook_search_messages", ["pageToken": .string("https://evil.test/v1.0/me/messages")])
        XCTAssertTrue(foreign.isError)
        XCTAssertEqual(microsoft.graphRequests.count, before)

        _ = try json(try await call(center, "outlook_send_message", [
            "to": .array([.string("bo@contoso.test")]), "subject": .string("Hi"), "body": .string("Hello")
        ]))
        let send = try XCTUnwrap(microsoft.posted.last)
        XCTAssertEqual(send.path, "/v1.0/me/sendMail")
        XCTAssertEqual(send.body["message"]?["toRecipients"]?.arrayValue?.first?["emailAddress"]?["address"], .string("bo@contoso.test"))
        XCTAssertEqual(send.body["message"]?["body"], .object(["contentType": .string("Text"), "content": .string("Hello")]))
        XCTAssertEqual(send.body["saveToSentItems"], .bool(true))

        _ = try json(try await call(center, "outlook_send_message", ["replyToMessageId": .string("m1"), "body": .string("Thanks")]))
        XCTAssertEqual(microsoft.posted.last?.path, "/v1.0/me/messages/m1/reply")
        XCTAssertEqual(microsoft.posted.last?.body, .object(["comment": .string("Thanks")]), "A comment keeps the quoted original")

        let refused = try await call(center, "outlook_send_message", ["to": .array([.string("a@b.test, c@d.test")])])
        XCTAssertTrue(refused.isError)

        // Files go on a saved draft, one request each, by Gmail's rules; a send with files is that draft, sent.
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-outlook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = folder.appending(path: "보고서.pdf".decomposedStringWithCanonicalMapping)
        let reportBytes = Data(repeating: 7, count: 2_048)
        try reportBytes.write(to: report)
        let drafted = try json(try await call(center, "outlook_create_draft", [
            "to": .array([.string("bo@contoso.test")]), "subject": .string("Report"), "body": .string("Attached."),
            "attachments": .array([.string(report.path(percentEncoded: false))])
        ], folders: [folder]))
        XCTAssertEqual(drafted["id"], .string("d1"))
        XCTAssertEqual(drafted["attachments"]?.arrayValue?.first?["filename"], .string("보고서.pdf"))
        let file = try XCTUnwrap(microsoft.posted.last)
        XCTAssertEqual(file.path, "/v1.0/me/messages/d1/attachments")
        XCTAssertEqual(file.body["@odata.type"], .string("#microsoft.graph.fileAttachment"))
        XCTAssertEqual(file.body["name"], .string("보고서.pdf"))
        XCTAssertEqual(file.body["contentBytes"], .string(reportBytes.base64EncodedString()))

        _ = try json(try await call(center, "outlook_send_message", [
            "to": .string("bo@contoso.test"), "subject": .string("Report"), "attachments": .string(report.path(percentEncoded: false))
        ], folders: [folder]))
        XCTAssertEqual(microsoft.posted.suffix(3).map(\.path),
                       ["/v1.0/me/messages", "/v1.0/me/messages/d1/attachments", "/v1.0/me/messages/d1/send"])

        // A file from 3 MB goes through an upload session: its ranges in order, each under 4 MB, to the
        // session's own address without the account's token; then the draft is sent.
        let large = folder.appending(path: "video.mov")
        let range = OutlookMailTransport.uploadRange
        let largeBytes = Data((0..<(range * 2 + 1_000)).map { UInt8(truncatingIfNeeded: $0 % 251) })
        try largeBytes.write(to: large)
        _ = try json(try await call(center, "outlook_send_message", [
            "to": .string("bo@contoso.test"), "attachments": .string(large.path(percentEncoded: false))
        ], folders: [folder]))
        XCTAssertEqual(microsoft.posted.suffix(3).map(\.path),
                       ["/v1.0/me/messages", "/v1.0/me/messages/d1/attachments/createUploadSession", "/v1.0/me/messages/d1/send"])
        let item = microsoft.posted.dropLast().last?.body["AttachmentItem"]
        XCTAssertEqual(item?["attachmentType"], .string("file"))
        XCTAssertEqual(item?["name"], .string("video.mov"))
        XCTAssertEqual(item?["size"], .integer(Int64(largeBytes.count)))
        let ranges = microsoft.requests.filter { $0.url?.host() == "outlook.microsoft.test" }
        let total = largeBytes.count
        XCTAssertEqual(ranges.map { $0.value(forHTTPHeaderField: "Content-Range") },
                       ["bytes 0-\(range - 1)/\(total)", "bytes \(range)-\(2 * range - 1)/\(total)", "bytes \(2 * range)-\(total - 1)/\(total)"])
        for request in ranges {
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.absoluteString, FakeMicrosoft.uploadURL, "The session's address is used as Graph gave it")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "The session's address carries its own authorization")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Length"), request.httpBody.map { String($0.count) })
            XCTAssertLessThan(request.httpBody?.count ?? .max, 4 * 1024 * 1024)
        }
        XCTAssertEqual(microsoft.uploaded, largeBytes)

        // An upload Graph refuses is cancelled and the draft made for it deleted, with Graph's own message.
        microsoft.uploadsFail = true
        let failed = try await call(center, "outlook_send_message", ["to": .string("bo@contoso.test"),
                                                                     "attachments": .string(large.path(percentEncoded: false))], folders: [folder])
        XCTAssertTrue(failed.isError && failed.text.hasSuffix("The upload session expired. (HTTP 404)"), failed.text)
        let ending = microsoft.requests.suffix(3)
        XCTAssertEqual(ending.map(\.httpMethod), ["PUT", "DELETE", "DELETE"])
        XCTAssertEqual(ending.map { $0.url?.absoluteString },
                       [FakeMicrosoft.uploadURL, FakeMicrosoft.uploadURL, "https://graph.microsoft.test/v1.0/me/messages/d1"])
        XCTAssertEqual(microsoft.posted.last?.path, "/v1.0/me/messages/d1/attachments/createUploadSession", "Nothing is sent")

        // A file from outside the folders is refused before anything is made.
        let posts = microsoft.posted.count
        let outside = try await call(center, "outlook_send_message", ["to": .string("bo@contoso.test"),
                                                                      "attachments": .string("/etc/hosts")], folders: [folder])
        XCTAssertTrue(outside.isError && outside.text.contains("files come from"), outside.text)
        XCTAssertEqual(microsoft.posted.count, posts)

        // The cards name the files: a send's from the disk, a draft's as Outlook keeps it.
        let size = ByteCountFormatter.string(fromByteCount: 2_048, countStyle: .file)
        let sending = try XCTUnwrap(LocalConnectorApproval.request(toolName: "mcp__yardlet__outlook_send_message", input: .object(["account": .string("person@contoso.test"),
            "to": .string("bo@contoso.test"), "attachments": .array([.string(report.path(percentEncoded: false))])
        ])))
        XCTAssertTrue(sending.detail.contains(L10n.format("Attachments: %@", size)), sending.detail)
        XCTAssertTrue(sending.detail.contains("• 보고서.pdf (\(size))"), sending.detail)
        XCTAssertTrue(MailDraftApproval.readsDraft(toolName: "mcp__yardlet__outlook_send_draft"))
        let preview = await center.mailDraftPreview(tool: "outlook_send_draft", arguments: ["account": .string("person@contoso.test"), "draftId": .string("d1")])
        let draftCard = try XCTUnwrap(LocalConnectorApproval.request(toolName: "mcp__yardlet__outlook_send_draft",
                                                                 input: .object(["account": .string("person@contoso.test"), "draftId": .string("d1")]), mailDraft: preview))
        XCTAssertEqual(draftCard.title, L10n.format("Allow Claude to send a draft from %@?", "person@contoso.test"))
        XCTAssertTrue(draftCard.detail.contains(L10n.format("To: %@", "Bo <bo@contoso.test>")), draftCard.detail)
        XCTAssertTrue(draftCard.detail.contains("• 보고서.pdf (\(size))"), draftCard.detail)
        XCTAssertFalse(draftCard.detail.contains("logo.png"), "An inline image is the body's, not a file")
        XCTAssertTrue(draftCard.detail.contains("Attached."), draftCard.detail)
    }

    /// Times go to Graph in UTC and come back with the offset of the call's zone; a personal
    /// account, which has no free and busy times, still gets suggestions from its own events.
    func testCalendarSendsUTCAndSuggestsTimesWithoutGetSchedule() async throws {
        let microsoft = FakeMicrosoft()
        let (center, _) = try await signedIn([.outlookCalendar], microsoft: microsoft)

        let created = try json(try await call(center, "outlook_calendar_create_event", [
            "summary": .string("Review"), "startTime": .string("2026-10-28T10:00:00"), "endTime": .string("2026-10-28T11:00:00"),
            "attendeeEmails": .array([.string("bo@contoso.test")]), "addTeamsMeeting": .bool(true)
        ]))
        let body = try XCTUnwrap(microsoft.posted.last?.body)
        XCTAssertEqual(body["start"], .object(["dateTime": .string("2026-10-28T01:00:00"), "timeZone": .string("UTC")]))
        XCTAssertEqual(body["subject"], .string("Review"))
        XCTAssertEqual(body["onlineMeetingProvider"], .string("teamsForBusiness"))
        XCTAssertEqual(created["start"], .string("2026-10-28T10:00:00+09:00"))

        microsoft.scheduleUnavailable = true
        let suggested = try json(try await call(center, "outlook_calendar_suggest_time", [
            "attendeeEmails": .array([.string("bo@contoso.test")]),
            "startTime": .string("2026-10-28T09:00:00"), "endTime": .string("2026-10-28T12:00:00"), "durationMinutes": .integer(60)
        ]))
        XCTAssertEqual(suggested["timeSlots"]?.arrayValue?[0]["startTime"], .string("2026-10-28T09:00:00+09:00"))
        XCTAssertEqual(suggested["timeSlots"]?.arrayValue?[1]["startTime"], .string("2026-10-28T11:00:00+09:00"), "10:00 to 11:00 is busy")
        XCTAssertEqual(suggested["unavailableCalendars"]?.arrayValue?.first?["calendar"], .string("bo@contoso.test"))

        // The calendar reads the account through the same sign-in: its calendars with the default first, the days
        // asked for, an all-day event on its dates in the Mac's zone, and no cancelled meeting. An invitation is
        // answered in Outlook, which tells the organizer.
        let (account, transport) = try XCTUnwrap(center.calendarAccounts().first)
        XCTAssertEqual(center.calendarAccounts().count, 1)
        XCTAssertEqual(account.provider, .outlook)
        XCTAssertEqual(account.address, "person@contoso.test")
        let calendars = try await transport.calendars()
        XCTAssertEqual(calendars.map(\.name), ["Calendar", "Birthdays"])
        XCTAssertEqual(calendars.first?.color, "#1F77B4")
        XCTAssertNil(calendars.last?.color)
        let seoul = TimeZone(identifier: "Asia/Seoul")!
        let from = try XCTUnwrap(CalendarTime.parse("2026-10-28", in: seoul)?.date)
        let events = try await transport.events(in: calendars[0], from: from, to: from.addingTimeInterval(3 * 86_400))
        let view = try XCTUnwrap(microsoft.graphRequests.last?.url)
        XCTAssertEqual(view.path(), "/v1.0/me/calendars/cal-1/calendarView")
        XCTAssertEqual(URLComponents(url: view, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "startDateTime" }?.value,
                       "2026-10-27T15:00:00Z")
        XCTAssertEqual(events.map(\.title), ["Planning", "Offsite"])
        XCTAssertEqual(events[0].start, CalendarTime.parse("2026-10-28T10:00:00", in: seoul)?.date)
        XCTAssertEqual(events[0].response, .needsAction)
        XCTAssertEqual(events[0].organizer?.displayName, "Bo")
        XCTAssertEqual(events[0].conferenceURL?.absoluteString, "https://teams.microsoft.test/join/1")
        XCTAssertEqual(events[1].start, CalendarTime.parse("2026-10-29", in: seoul)?.date)
        XCTAssertEqual(events[1].end, CalendarTime.parse("2026-10-30", in: seoul)?.date)
        XCTAssertTrue(events[1].isAllDay)
        XCTAssertNil(events[1].response, "The organizer answers no invitation")
        try await transport.respond(to: events[0], .accepted)
        XCTAssertEqual(microsoft.posted.last?.path, "/v1.0/me/events/ev-1/accept")
        XCTAssertEqual(microsoft.posted.last?.body["sendResponse"], .bool(true))
    }

    func testOneDriveNeverReplacesAFileAndDownloadsWithoutTheToken() async throws {
        let microsoft = FakeMicrosoft()
        let (center, _) = try await signedIn([.oneDrive], microsoft: microsoft)

        _ = try json(try await call(center, "onedrive_upload_file", ["name": .string("notes.md"), "content": .string("# Notes")]))
        let upload = try XCTUnwrap(microsoft.graphRequests.last)
        XCTAssertEqual(upload.httpMethod, "PUT")
        XCTAssertEqual(upload.url?.path(), "/v1.0/me/drive/root:/notes.md:/content")
        XCTAssertEqual(URLComponents(url: upload.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "fail")
        let replacing = try await call(center, "onedrive_upload_file", ["name": .string("a"), "conflictBehavior": .string("replace")])
        XCTAssertTrue(replacing.isError)
        let outside = try await call(center, "onedrive_upload_file", ["name": .string("../a")])
        XCTAssertTrue(outside.isError)

        let read = try json(try await call(center, "onedrive_read_file_content", ["itemId": .string("f1")]))
        XCTAssertEqual(read["content"], .string("hello"))
        let download = try XCTUnwrap(microsoft.requests.last { $0.url?.host() == "download.microsoft.test" })
        XCTAssertNil(download.value(forHTTPHeaderField: "Authorization"), "The download address carries its own authorization")
    }

    func testTeamsSendsAsTheAccountAndTheCardSaysWhere() async throws {
        let microsoft = FakeMicrosoft()
        let (center, _) = try await signedIn([.teams], microsoft: microsoft)
        _ = try json(try await call(center, "teams_send_chat_message", ["chatId": .string("19:abc@thread.v2"), "content": .string("On my way")]))
        XCTAssertEqual(microsoft.posted.last?.path, "/v1.0/chats/19%3Aabc%40thread.v2/messages")
        XCTAssertEqual(microsoft.posted.last?.body["body"], .object(["contentType": .string("text"), "content": .string("On my way")]))

        XCTAssertEqual(LocalConnectorService.teams.approvalRequiredTools, ["send_chat_message", "send_channel_message"])
        let card = try XCTUnwrap(LocalConnectorApproval.request(toolName: "mcp__yardlet__teams_send_chat_message",
                                                            input: .object(["account": .string("person@contoso.test"), "chatId": .string("19:abc"), "content": .string("On my way")])))
        XCTAssertEqual(card.title, L10n.format("Allow Claude to send a Teams message as %@?", "person@contoso.test"))
        XCTAssertEqual(card.detail, L10n.format("Chat %@", "19:abc") + "\n\nOn my way")
        XCTAssertNil(LocalConnectorApproval.request(toolName: "mcp__yardlet__teams_list_chats", input: .object(["account": .string("person@contoso.test")])))
    }
}

/// Microsoft's identity platform and Graph for one mailbox, calendar, drive, and chat, as the
/// documentation describes their requests and answers. Tokens map to the account that signed in;
/// refresh tokens rotate on every use.
final class FakeMicrosoft: ConnectorHTTPTransport, @unchecked Sendable {
    static let endpoints = MicrosoftOAuth.Endpoints(login: URL(string: "https://login.microsoft.test/")!,
                                                    graph: URL(string: "https://graph.microsoft.test/v1.0/")!)
    static let clientID = "11111111-2222-3333-4444-555555555555"
    /// An upload session's address, on another host, as Graph gives it.
    static let uploadURL = "https://outlook.microsoft.test/api/v2.0/Users('u1@t1')/Messages('d1')/AttachmentSessions('s1')?authtoken=session-1"

    struct Post: Equatable {
        var path: String
        var body: ToolJSON
    }

    private let attachment: Data

    init(attachment: Data = Data()) { self.attachment = attachment }

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var forms: [[String: String]] = []
    private var posts: [Post] = []
    private var accessTokens: Set<String> = []
    private var liveRefresh: String?
    private var issued = 0
    private var noSchedule = false
    private var sessionSize = 0
    private var received = Data()
    private var refuseUploads = false

    var requests: [URLRequest] { lock.withLock { recorded } }
    var graphRequests: [URLRequest] { requests.filter { $0.url?.host() == "graph.microsoft.test" } }
    var tokenForms: [[String: String]] { lock.withLock { forms } }
    var posted: [Post] { lock.withLock { posts } }
    /// getSchedule answers as for a personal account, which has none.
    var scheduleUnavailable: Bool {
        get { lock.withLock { noSchedule } }
        set { lock.withLock { noSchedule = newValue } }
    }

    /// The bytes the last upload session took, in the order of its ranges.
    var uploaded: Data { lock.withLock { received } }
    /// Upload sessions answer that they expired.
    var uploadsFail: Bool {
        get { lock.withLock { refuseUploads } }
        set { lock.withLock { refuseUploads = newValue } }
    }

    func forgetAccessTokens() { lock.withLock { accessTokens.removeAll() } }
    func revokeRefreshTokens() { lock.withLock { liveRefresh = nil } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        guard let url = request.url else { throw URLError(.badURL) }
        if url.host() == "login.microsoft.test", url.path().hasSuffix("/oauth2/v2.0/token") { return token(request) }
        if url.host() == "download.microsoft.test" { return (Data("hello".utf8), Self.ok(url)) }
        if url.host() == "outlook.microsoft.test" { return upload(request) }
        guard url.host() == "graph.microsoft.test" else { return Self.reply(url, 404, [:]) }
        let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
        guard let token, lock.withLock({ accessTokens.contains(token) }) else {
            return Self.reply(url, 401, ["error": .object(["code": .string("InvalidAuthenticationToken"),
                                                           "message": .string("Access token has expired or is not yet valid.")])])
        }
        let body = request.httpBody.flatMap { try? JSONDecoder().decode(ToolJSON.self, from: $0) } ?? .null
        if request.httpMethod == "POST" { lock.withLock { posts.append(Post(path: url.path(percentEncoded: true), body: body)) } }
        return graph(url, method: request.httpMethod ?? "GET", body: body)
    }

    private func token(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        let url = request.url!
        let form = FakeConnectorServer.form(request)
        lock.withLock { forms.append(form) }
        guard form["client_id"] == Self.clientID, form["client_secret"] == nil else {
            return Self.reply(url, 401, ["error": .string("invalid_client")])
        }
        return lock.withLock {
            switch form["grant_type"] {
            case "authorization_code":
                guard form["code"] == FakeConnectorServer.code, form["code_verifier"] != nil else {
                    return Self.reply(url, 400, ["error": .string("invalid_grant")])
                }
            case "refresh_token":
                guard let refresh = form["refresh_token"], refresh == liveRefresh else {
                    return Self.reply(url, 400, ["error": .string("invalid_grant"),
                                                 "error_description": .string("AADSTS700082: The refresh token has expired.")])
                }
            default:
                return Self.reply(url, 400, ["error": .string("unsupported_grant_type")])
            }
            issued += 1
            let access = "access-\(issued)"
            accessTokens.insert(access)
            liveRefresh = "refresh-\(issued)"
            // The identity platform lists Graph's permissions with its address, in its own case.
            return Self.reply(url, 200, ["access_token": .string(access), "refresh_token": .string("refresh-\(issued)"),
                                         "expires_in": .integer(3_600), "token_type": .string("Bearer"),
                                         "scope": .string("https://graph.microsoft.com/mail.readwrite https://graph.microsoft.com/Mail.Send "
                                             + "https://graph.microsoft.com/Calendars.ReadWrite https://graph.microsoft.com/Files.ReadWrite "
                                             + "Chat.Read ChatMessage.Send Team.ReadBasic.All Channel.ReadBasic.All ChannelMessage.Send "
                                             + "User.Read")])
        }
    }

    /// An upload session takes the file's ranges in order, each with its length and place, and makes the
    /// attachment with the last; `DELETE` cancels it.
    private func upload(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        let url = request.url!
        if request.httpMethod == "DELETE" { return (Data(), Self.ok(url, status: 204)) }
        let content = request.httpBody ?? Data()
        return lock.withLock {
            if refuseUploads {
                return Self.reply(url, 404, ["error": .object(["code": .string("ErrorItemNotFound"),
                                                               "message": .string("The upload session expired.")])])
            }
            guard request.httpMethod == "PUT", request.value(forHTTPHeaderField: "Content-Length") == String(content.count),
                  request.value(forHTTPHeaderField: "Content-Range")
                    == "bytes \(received.count)-\(received.count + content.count - 1)/\(sessionSize)" else {
                return Self.reply(url, 400, ["error": .object(["code": .string("ErrorInvalidRequest"), "message": .string("Bad range.")])])
            }
            received += content
            guard received.count == sessionSize else {
                return Self.reply(url, 200, ["nextExpectedRanges": .array([.string(String(received.count))])])
            }
            return (Data(), HTTPURLResponse(url: url, statusCode: 201, httpVersion: "HTTP/1.1", headerFields: [
                "Location": "https://outlook.microsoft.test/api/v2.0/Users('u1@t1')/Messages('d1')/Attachments('a3')"
            ])!)
        }
    }

    private func graph(_ url: URL, method: String, body: ToolJSON) -> (Data, HTTPURLResponse) {
        let path = url.path(percentEncoded: true).replacingOccurrences(of: "/v1.0/", with: "")
        switch (method, path) {
        case ("GET", "me"):
            return Self.reply(url, 200, ["mail": .string("person@contoso.test"), "userPrincipalName": .string("person@contoso.test")])
        case ("GET", "me/messages"):
            return Self.reply(url, 200, [
                "value": .array([.object(["id": .string("m1"), "subject": .string("Invoice"), "isRead": .bool(false),
                                          "from": .object(["emailAddress": .object(["name": .string("Ana"), "address": .string("ana@contoso.test")])]),
                                          "toRecipients": .array([])])]),
                "@odata.nextLink": .string("https://graph.microsoft.test/v1.0/me/messages?$skiptoken=2")
            ])
        case ("GET", "me/mailFolders"):
            return Self.reply(url, 200, ["value": .array([.object(["id": .string("inbox-id"), "displayName": .string("Inbox")])])])
        case ("POST", "me/sendMail"), ("POST", "me/messages/m1/reply"), ("POST", "me/messages/d1/send"):
            return (Data(), Self.ok(url, status: 202))
        case ("POST", "me/messages"):
            return Self.reply(url, 201, ["id": .string("d1"), "conversationId": .string("c-d1"), "subject": body["subject"] ?? .null,
                                         "toRecipients": body["toRecipients"] ?? .array([]), "isDraft": .bool(true)])
        case ("POST", "me/messages/d1/attachments"):
            return Self.reply(url, 201, ["id": .string("a1"), "name": body["name"] ?? .null])
        case ("POST", "me/messages/d1/attachments/createUploadSession"):
            lock.withLock {
                sessionSize = OutlookMailTransport.integer(body["AttachmentItem"]?["size"]) ?? 0
                received = Data()
            }
            return Self.reply(url, 201, ["uploadUrl": .string(Self.uploadURL), "expirationDateTime": .string("2026-10-27T10:00:00Z"),
                                         "nextExpectedRanges": .array([.string("0-")])])
        case ("DELETE", "me/messages/d1"):
            return (Data(), Self.ok(url, status: 204))
        case ("GET", "me/messages/report"), ("GET", "me/messages/report/attachments/doc%3D"),
             ("GET", "me/messages/report/attachments/large"):
            let large = path.hasSuffix("/large")
            let file: [String: ToolJSON] = [
                "id": .string(large ? "large" : "doc="), "name": .string("../../report.pdf"), "contentType": .string("application/pdf"),
                "size": .integer(Int64(large ? MailAttachmentDownload.maximumBytes + 1 : attachment.count))
            ]
            return Self.reply(url, 200, path.hasSuffix("/report") ? ["attachments": .array([.object(file)])] : file)
        case ("GET", "me/messages/report/attachments/doc%3D/$value"):
            return (attachment, Self.ok(url))
        case ("GET", "me/messages/d1"):
            func file(_ id: String, _ name: String, _ size: Int64, inline: Bool) -> ToolJSON {
                .object(["id": .string(id), "name": .string(name), "size": .integer(size), "isInline": .bool(inline)])
            }
            return Self.reply(url, 200, [
                "id": .string("d1"), "subject": .string("Report"), "isDraft": .bool(true),
                "toRecipients": .array([.object(["emailAddress": .object(["name": .string("Bo"), "address": .string("bo@contoso.test")])])]),
                "lastModifiedDateTime": .string("2026-10-27T09:00:00Z"),
                "body": .object(["contentType": .string("text"), "content": .string("Attached.")]),
                "attachments": .array([file("a1", "보고서.pdf", 2_048, inline: false), file("a2", "logo.png", 10, inline: true)])
            ])
        case ("POST", "me/events"):
            return Self.reply(url, 201, ["id": .string("e1"), "subject": body["subject"] ?? .null, "start": body["start"] ?? .null,
                                         "end": body["end"] ?? .null, "isAllDay": .bool(false)])
        case ("POST", "me/calendar/getSchedule"):
            if scheduleUnavailable {
                return Self.reply(url, 400, ["error": .object(["code": .string("ErrorInvalidRequest"),
                                                               "message": .string("Not supported for personal accounts.")])])
            }
            return Self.reply(url, 200, ["value": .array([])])
        case ("GET", "me/calendars"):
            return Self.reply(url, 200, ["value": .array([
                .object(["id": .string("birthdays"), "name": .string("Birthdays"), "isDefaultCalendar": .bool(false), "hexColor": .string("")]),
                .object(["id": .string("cal-1"), "name": .string("Calendar"), "isDefaultCalendar": .bool(true),
                         "hexColor": .string("#1F77B4")])
            ])])
        case ("GET", "me/calendars/cal-1/calendarView"):
            func time(_ text: String) -> ToolJSON { .object(["dateTime": .string(text), "timeZone": .string("UTC")]) }
            return Self.reply(url, 200, ["value": .array([
                .object(["id": .string("ev-1"), "subject": .string("Planning"), "isAllDay": .bool(false),
                         "start": time("2026-10-28T01:00:00.0000000"), "end": time("2026-10-28T02:00:00.0000000"),
                         "isOrganizer": .bool(false), "responseStatus": .object(["response": .string("notResponded")]),
                         "organizer": .object(["emailAddress": .object(["name": .string("Bo"), "address": .string("bo@contoso.test")])]),
                         "onlineMeeting": .object(["joinUrl": .string("https://teams.microsoft.test/join/1")]),
                         "webLink": .string("https://outlook.microsoft.test/calendar/item/ev-1")]),
                .object(["id": .string("ev-2"), "subject": .string("Offsite"), "isAllDay": .bool(true),
                         "start": time("2026-10-29T00:00:00.0000000"), "end": time("2026-10-30T00:00:00.0000000"),
                         "isOrganizer": .bool(true), "responseStatus": .object(["response": .string("organizer")])]),
                .object(["id": .string("ev-3"), "subject": .string("Canceled: Sync"), "isCancelled": .bool(true),
                         "start": time("2026-10-28T05:00:00.0000000"), "end": time("2026-10-28T06:00:00.0000000")])
            ])])
        case ("POST", "me/events/ev-1/accept"):
            return (Data(), Self.ok(url, status: 202))
        case ("GET", "me/calendarView"):
            return Self.reply(url, 200, ["value": .array([.object([
                "start": .object(["dateTime": .string("2026-10-28T01:00:00.0000000"), "timeZone": .string("UTC")]),
                "end": .object(["dateTime": .string("2026-10-28T02:00:00.0000000"), "timeZone": .string("UTC")]),
                "showAs": .string("busy")
            ])])])
        case ("GET", "me/drive/root/children"):
            return Self.reply(url, 200, ["value": .array([])])
        case ("PUT", "me/drive/root:/notes.md:/content"):
            return Self.reply(url, 201, ["id": .string("f2"), "name": .string("notes.md"), "file": .object(["mimeType": .string("text/markdown")])])
        case ("GET", "me/drive/items/f1"):
            return Self.reply(url, 200, ["id": .string("f1"), "name": .string("hello.txt"), "size": .integer(5),
                                         "file": .object(["mimeType": .string("text/plain")]),
                                         "@microsoft.graph.downloadUrl": .string("https://download.microsoft.test/f1?sig=x")])
        case ("POST", "chats/19%3Aabc%40thread.v2/messages"):
            return Self.reply(url, 201, ["id": .string("c1"), "createdDateTime": .string("2026-10-27T09:00:00Z")])
        default:
            return Self.reply(url, 404, ["error": .object(["code": .string("itemNotFound"), "message": .string("Not found: \(method) \(path)")])])
        }
    }

    private static func ok(_ url: URL, status: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
    }

    private static func reply(_ url: URL, _ status: Int, _ body: [String: ToolJSON]) -> (Data, HTTPURLResponse) {
        ((try? JSONEncoder().encode(ToolJSON.object(body))) ?? Data(),
         HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!)
    }
}

private final class AttachmentResponseProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let headers = url.path == "/declared" ? ["Content-Length": "9"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 1, count: 8))
        if url.path == "/chunked" { client?.urlProtocol(self, didLoad: Data([1])) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
