import Foundation

enum IMAPFailure: Error, Equatable, LocalizedError {
    case refused(String)
    case signInRefused(String)
    case missingCapability(String)
    case unexpected(String)

    static var responseTooLarge: IMAPFailure { .unexpected(L10n.string("The response exceeds the size limit.")) }

    var errorDescription: String? {
        switch self {
        case let .refused(text): L10n.format("The mail server refused the request: %@", text)
        case let .signInRefused(text): L10n.format("The mail server did not accept the name and password: %@", text)
        case let .missingCapability(name): L10n.format("The mail server does not offer %@.", name)
        case let .unexpected(text): L10n.format("The mail server sent a reply that could not be read: %@", text)
        }
    }
}

actor IMAPClient {
    private let opener: any MailSocketOpening
    private let host: String
    private let port: Int
    private let security: MailSocketSecurity
    private let username: String
    private let password: String

    private(set) var capabilities: Set<String> = []
    private(set) var selection: IMAPSelection?

    private var socket: (any MailSocket)?
    private var isTLS = false
    private var buffer = MailReadBuffer()
    private var nextTag = 1
    private var remainingResponseBytes: Int?
    private var reading: (@Sendable (Int) -> Void)?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(opener: any MailSocketOpening, host: String, port: Int, security: MailSocketSecurity,
         username: String, password: String) {
        self.opener = opener
        self.host = host
        self.port = port
        self.security = security
        self.username = username
        self.password = password
    }

    func connect() async throws {
        await acquire()
        defer { release() }
        drop()
        let socket = try await opener.open(host: host, port: port, tls: security == .tls)
        self.socket = socket
        isTLS = security == .tls
        nextTag = 1
        do {
            try await openSession(socket)
        } catch {
            drop()
            throw error
        }
    }

    func list() async throws -> [IMAPMailbox] {
        await acquire()
        defer { release() }
        let options = capabilities.contains("SPECIAL-USE") ? " RETURN (SPECIAL-USE)" : ""
        var mailboxes: [IMAPMailbox] = []
        for case let .list(mailbox) in try await run("LIST \"\" \"*\"\(options)").untagged {
            mailboxes.append(mailbox)
        }
        return mailboxes
    }

    func status(_ rawName: String) async throws -> IMAPStatus {
        await acquire()
        defer { release() }
        var statuses: [(name: String, status: IMAPStatus)] = []
        for case let .status(name, status) in try await run("STATUS \(Self.quoted(rawName)) (MESSAGES UNSEEN UIDNEXT UIDVALIDITY)").untagged {
            statuses.append((name, status))
        }
        guard let status = statuses.first(where: { $0.name == rawName })?.status ?? statuses.last?.status else {
            throw IMAPFailure.unexpected(L10n.string("The server gave no STATUS for the folder."))
        }
        return status
    }

    func create(_ rawName: String) async throws {
        await acquire()
        defer { release() }
        do {
            try await run("CREATE \(Self.quoted(rawName))")
        } catch let IMAPFailure.refused(text) where text.uppercased().hasPrefix("[ALREADYEXISTS]") {
            return
        }
    }

    func rename(_ rawName: String, to newName: String) async throws {
        await acquire()
        defer { release() }
        try await run("RENAME \(Self.quoted(rawName)) \(Self.quoted(newName))")
    }

    func delete(_ rawName: String) async throws {
        await acquire()
        defer { release() }
        try await run("DELETE \(Self.quoted(rawName))")
    }

    func select(_ rawName: String, readOnly: Bool) async throws -> IMAPSelection {
        await acquire()
        defer { release() }
        selection = nil
        let completion = try await run("\(readOnly ? "EXAMINE" : "SELECT") \(Self.quoted(rawName))")
        var opened = IMAPSelection(exists: 0)
        for response in completion.untagged {
            switch response {
            case let .exists(count): opened.exists = count
            case let .condition(condition) where condition.code == "UIDVALIDITY":
                opened.uidValidity = condition.codeArguments.first?.number32
            case let .condition(condition) where condition.code == "UIDNEXT":
                opened.uidNext = condition.codeArguments.first?.number32
            default: break
            }
        }
        selection = opened
        return opened
    }

    func fetch(sequence: [UInt32]? = nil, uids: [UInt32]? = nil, items: String,
               maximumResponseBytes: Int? = nil, progress: (@Sendable (Int) -> Void)? = nil) async throws -> [IMAPFetch] {
        await acquire()
        remainingResponseBytes = maximumResponseBytes
        reading = progress
        defer {
            remainingResponseBytes = nil
            reading = nil
            release()
        }
        let command: String
        let wanted: (IMAPFetch) -> Bool
        if let uids {
            guard !uids.isEmpty else { return [] }
            let set = Set(uids)
            command = "UID FETCH \(Self.sequenceSet(uids))"
            wanted = { $0.uid.map(set.contains) ?? false }
        } else if let sequence {
            guard !sequence.isEmpty else { return [] }
            let set = Set(sequence)
            command = "FETCH \(Self.sequenceSet(sequence))"
            wanted = { set.contains($0.sequence) }
        } else {
            command = "FETCH 1:*"
            wanted = { _ in true }
        }
        let list = items.hasPrefix("(") ? items : "(\(items))"
        var order: [UInt32] = []
        var fetched: [UInt32: IMAPFetch] = [:]
        for case let .fetch(fetch) in try await run("\(command) \(list)").untagged {
            if fetched[fetch.sequence] == nil {
                order.append(fetch.sequence)
                fetched[fetch.sequence] = fetch
            } else {
                fetched[fetch.sequence]?.merge(fetch)
            }
        }
        return order.compactMap { fetched[$0] }.filter(wanted)
    }

    func search(_ criteria: String) async throws -> [UInt32] {
        await acquire()
        defer { release() }
        let parts = Self.parts(criteria)
        var command = "SEARCH "
        if parts.contains(where: \.isLiteral) { command += "CHARSET UTF-8 " }
        var found: [UInt32] = []
        for case let .search(numbers) in try await run([.text(Array(command.utf8))] + parts).untagged {
            found += numbers
        }
        return found
    }

    func uidSearch(_ criteria: String) async throws -> [UInt32] {
        await acquire()
        defer { release() }
        return try await searchUIDs(criteria)
    }

    private func searchUIDs(_ criteria: String) async throws -> [UInt32] {
        let parts = Self.parts(criteria)
        var command = "UID SEARCH "
        if parts.contains(where: \.isLiteral) { command += "CHARSET UTF-8 " }
        var found: [UInt32] = []
        for case let .search(numbers) in try await run([.text(Array(command.utf8))] + parts).untagged {
            found += numbers
        }
        return found
    }

    func uidStore(_ uids: [UInt32], adding: Bool, flags: [String]) async throws {
        await acquire()
        defer { release() }
        guard !uids.isEmpty, !flags.isEmpty else { return }
        try await store(uids, adding: adding, flags: flags)
    }

    @discardableResult
    func uidMove(_ uids: [UInt32], to rawName: String) async throws -> (validity: UInt32, uids: [UInt32], sources: [UInt32])? {
        await acquire()
        defer { release() }
        var validity: UInt32?
        var moved: [UInt32] = [], sources: [UInt32] = []
        for chunk in Self.chunks(uids) {
            let completion: Completion
            if capabilities.contains("MOVE") {
                completion = try await run("UID MOVE \(Self.sequenceSet(chunk)) \(Self.quoted(rawName))")
            } else {
                completion = try await run("UID COPY \(Self.sequenceSet(chunk)) \(Self.quoted(rawName))")
                try await expunge(chunk)
            }
            guard let copied = Self.copied(completion, chunk) else { continue }
            validity = validity ?? copied.validity
            moved += copied.uids
            sources += copied.sources
        }
        guard let validity, !moved.isEmpty else { return nil }
        return (validity, moved, sources)
    }

    private static func copied(_ completion: Completion, _ chunk: [UInt32]) -> (validity: UInt32, uids: [UInt32], sources: [UInt32])? {
        let conditions = [completion.condition] + completion.untagged.compactMap { response -> IMAPCondition? in
            if case let .condition(condition) = response { condition } else { nil }
        }
        guard let copied = conditions.first(where: { $0.code == "COPYUID" }), copied.codeArguments.count >= 3,
              let validity = copied.codeArguments[0].number32, let set = copied.codeArguments[2].text else { return nil }
        let moved = numbers(set)
        var sources = copied.codeArguments[1].text.map(numbers) ?? copied.codeArguments[1].number32.map { [$0] } ?? []
        if sources.count != moved.count { sources = chunk.count == 1 && moved.count == 1 ? chunk : [] }
        return sources.isEmpty ? nil : (validity, moved, sources)
    }

    static let longestSet = 400

    static func chunks(_ uids: [UInt32]) -> [[UInt32]] {
        let sorted = Set(uids).sorted()
        return stride(from: 0, to: sorted.count, by: longestSet).map { Array(sorted[$0..<min($0 + longestSet, sorted.count)]) }
    }

    func uidExpunge(_ uids: [UInt32]) async throws {
        await acquire()
        defer { release() }
        guard !uids.isEmpty else { return }
        try await expunge(uids)
    }

    func append(_ rawName: String, message: Data, flags: [String] = [], date: Date? = nil) async throws -> UInt32? {
        await acquire()
        defer { release() }
        var command = "APPEND \(Self.quoted(rawName)) "
        if !flags.isEmpty { command += "(\(flags.joined(separator: " "))) " }
        if let date { command += "\"\(IMAPDate.format(date))\" " }
        let completion = try await run([.text(Array(command.utf8)), .literal(MailWireText.crlfLines(message))])
        guard completion.condition.code == "APPENDUID", completion.condition.codeArguments.count >= 2 else {
            return nil
        }
        return completion.condition.codeArguments[1].number32
    }

    func noop() async throws {
        await acquire()
        defer { release() }
        try await run("NOOP")
    }

    func logout() async {
        await acquire()
        defer { release() }
        if socket != nil { _ = try? await run("LOGOUT") }
        drop()
    }

    static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\", "\"": out += "\\\(scalar)"
            case "\r", "\n", "\0": out += " "
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    static func sequenceSet(_ numbers: [UInt32]) -> String {
        let sorted = Set(numbers).sorted()
        var ranges: [String] = []
        var index = 0
        while index < sorted.count {
            var end = index
            while end + 1 < sorted.count, sorted[end + 1] == sorted[end] &+ 1 { end += 1 }
            ranges.append(end == index ? "\(sorted[index])" : "\(sorted[index]):\(sorted[end])")
            index = end + 1
        }
        return ranges.joined(separator: ",")
    }

    static func numbers(_ set: String) -> [UInt32] {
        var numbers: [UInt32] = []
        for range in set.split(separator: ",") {
            let parts = range.split(separator: ":", omittingEmptySubsequences: false)
            let ends = parts.compactMap { UInt32($0) }
            guard (1...2).contains(parts.count), ends.count == parts.count,
                  let first = ends.min(), let last = ends.max(), last - first < 10_000 else { return [] }
            numbers += Array(first...last)
        }
        return numbers
    }

    private enum Part {
        case text([UInt8])
        case literal([UInt8])

        var isLiteral: Bool {
            if case .literal = self { true } else { false }
        }
    }

    private static func parts(_ command: String) -> [Part] {
        let bytes = Array(command.utf8)
        var parts: [Part] = []
        var text: [UInt8] = []
        var index = 0
        while index < bytes.count {
            guard bytes[index] == 0x22 else {
                text.append(bytes[index])
                index += 1
                continue
            }
            var content: [UInt8] = []
            var end = index + 1
            var closed = false
            while end < bytes.count {
                if bytes[end] == 0x5C, end + 1 < bytes.count {
                    content.append(bytes[end + 1])
                    end += 2
                } else if bytes[end] == 0x22 {
                    closed = true
                    break
                } else {
                    content.append(bytes[end])
                    end += 1
                }
            }
            guard closed else {
                text += bytes[index...]
                break
            }
            if content.contains(where: { $0 >= 0x80 }) {
                parts.append(.text(text))
                parts.append(.literal(content))
                text = []
            } else {
                text += bytes[index...end]
            }
            index = end + 1
        }
        if !text.isEmpty || parts.isEmpty { parts.append(.text(text)) }
        return parts
    }

    private func openSession(_ socket: any MailSocket) async throws {
        guard case let .untagged(.condition(greeting)) = try await readResponse() else {
            throw IMAPFailure.unexpected(L10n.string("The server sent no greeting."))
        }
        switch greeting.kind {
        case .ok, .preauth: note(.condition(greeting))
        case .bye: throw IMAPFailure.refused(redacted(greeting.text))
        case .no, .bad: throw IMAPFailure.unexpected(redacted(greeting.text))
        }
        if security == .startTLS {
            guard greeting.kind != .preauth else {
                throw IMAPFailure.unexpected(L10n.string("The server signed in before the connection was encrypted."))
            }
            if capabilities.isEmpty { try await run("CAPABILITY") }
            guard capabilities.contains("STARTTLS") else { throw IMAPFailure.missingCapability("STARTTLS") }
            try await run("STARTTLS")
            buffer.removeAll()
            capabilities = []
            try await socket.startTLS()
            isTLS = true
            try await run("CAPABILITY")
        }
        guard greeting.kind != .preauth else { return }
        if capabilities.isEmpty { try await run("CAPABILITY") }
        try await signIn()
    }

    private func signIn() async throws {
        guard isTLS else {
            throw IMAPFailure.unexpected(L10n.string("The connection is not encrypted, so the client did not sign in."))
        }
        let completion: Completion
        if capabilities.contains("AUTH=PLAIN") {
            let response = Array(plainResponse.utf8)
            var answered = capabilities.contains("SASL-IR")
            let command = answered ? "AUTHENTICATE PLAIN \(plainResponse)" : "AUTHENTICATE PLAIN"
            completion = try await run([.text(Array(command.utf8))], refusal: IMAPFailure.signInRefused) { _ in
                defer { answered = true }
                return answered ? Array("*".utf8) : response
            }
        } else if capabilities.contains("LOGINDISABLED") {
            throw IMAPFailure.missingCapability("a password sign-in")
        } else {
            completion = try await run(Self.parts("LOGIN \(Self.quoted(username)) \(Self.quoted(password))"),
                                       refusal: IMAPFailure.signInRefused)
        }
        let refreshed = completion.condition.code == "CAPABILITY" || completion.untagged.contains {
            if case .capability = $0 { true } else { false }
        }
        if !refreshed { try await run("CAPABILITY") }
    }

    private var plainResponse: String {
        Data([0] + Array(username.utf8) + [0] + Array(password.utf8)).base64EncodedString()
    }

    private func expunge(_ uids: [UInt32]) async throws {
        try await store(uids, adding: true, flags: ["\\Deleted"])
        if capabilities.contains("UIDPLUS") {
            for chunk in Self.chunks(uids) { try await run("UID EXPUNGE \(Self.sequenceSet(chunk))") }
        } else if try await searchUIDs("DELETED").allSatisfy(uids.contains) {
            try await run("EXPUNGE")
        }
    }

    private func store(_ uids: [UInt32], adding: Bool, flags: [String]) async throws {
        for chunk in Self.chunks(uids) {
            try await run("UID STORE \(Self.sequenceSet(chunk)) \(adding ? "+" : "-")FLAGS.SILENT (\(flags.joined(separator: " ")))")
        }
    }

    private struct Completion {
        var untagged: [IMAPUntagged]
        var condition: IMAPCondition
    }

    @discardableResult
    private func run(_ command: String) async throws -> Completion {
        try await run(Self.parts(command))
    }

    @discardableResult
    private func run(_ parts: [Part], refusal: (String) -> IMAPFailure = IMAPFailure.refused,
                     continuing: ((String) -> [UInt8])? = nil) async throws -> Completion {
        let tag = "A\(nextTag)"
        nextTag += 1
        var untagged: [IMAPUntagged] = []
        var pending = Array("\(tag) ".utf8)
        for part in parts {
            switch part {
            case let .text(text):
                pending += text
            case let .literal(bytes):
                let followsAtOnce = capabilities.contains("LITERAL+")
                    || (capabilities.contains("LITERAL-") && bytes.count <= 4096)
                pending += Array("{\(bytes.count)\(followsAtOnce ? "+" : "")}\r\n".utf8)
                if !followsAtOnce {
                    try await write(pending)
                    pending = []
                    waiting: while true {
                        switch try await readResponse() {
                        case .continuation: break waiting
                        case let .untagged(response):
                            note(response)
                            untagged.append(response)
                        case let .tagged(answered, condition):
                            return try complete(tag, answered, condition, untagged, refusal)
                        }
                    }
                }
                pending += bytes
            }
        }
        try await write(pending + [0x0D, 0x0A])
        while true {
            switch try await readResponse() {
            case let .continuation(text):
                guard let continuing else {
                    drop()
                    throw IMAPFailure.unexpected(L10n.string("The server asked for more of a command that was complete."))
                }
                try await write(continuing(text) + [0x0D, 0x0A])
            case let .untagged(response):
                note(response)
                untagged.append(response)
            case let .tagged(answered, condition):
                return try complete(tag, answered, condition, untagged, refusal)
            }
        }
    }

    private func complete(_ tag: String, _ answered: String, _ condition: IMAPCondition,
                          _ untagged: [IMAPUntagged], _ refusal: (String) -> IMAPFailure) throws -> Completion {
        guard answered == tag else {
            drop()
            throw IMAPFailure.unexpected(L10n.format("The server answered command %@ while %@ was waiting.", answered, tag))
        }
        switch condition.kind {
        case .ok:
            note(.condition(condition))
            return Completion(untagged: untagged, condition: condition)
        case .no, .bad:
            throw refusal(redacted(condition.text))
        case .preauth, .bye:
            drop()
            throw IMAPFailure.unexpected(redacted(condition.text))
        }
    }

    private func note(_ response: IMAPUntagged) {
        switch response {
        case let .capability(names):
            capabilities = Set(names.map { $0.uppercased() })
        case let .condition(condition) where condition.code == "CAPABILITY":
            capabilities = Set(condition.codeArguments.compactMap { $0.text?.uppercased() })
        case let .exists(count):
            selection?.exists = count
        case .expunge:
            if let exists = selection?.exists, exists > 0 { selection?.exists = exists - 1 }
        default:
            break
        }
    }

    private func redacted(_ text: String) -> String {
        var text = text
        for secret in [plainResponse, Self.quoted(password), password] where !password.isEmpty {
            text = text.replacingOccurrences(of: secret, with: "••••")
        }
        return text
    }

    private func write(_ bytes: [UInt8]) async throws {
        guard let socket else { throw MailSocketFailure.closed }
        do {
            try await socket.write(Data(bytes))
        } catch {
            drop()
            throw error
        }
    }

    private func readResponse() async throws -> IMAPResponse {
        do {
            var bytes: [UInt8] = []
            while true {
                let line = try await readLine()
                bytes += line
                guard let length = Self.literalLength(endingLine: line) else { break }
                try chargeResponse(length)
                bytes += [0x0D, 0x0A]
                bytes += try await read(length)
            }
            return try IMAPResponse.parse(bytes)
        } catch let IMAPFailure.unexpected(text) {
            drop()
            throw IMAPFailure.unexpected(redacted(text))
        } catch {
            drop()
            throw error
        }
    }

    private static func literalLength(endingLine line: [UInt8]) -> Int? {
        guard line.last == 0x7D, let open = line.lastIndex(of: 0x7B) else { return nil }
        let digits = line[(open + 1)..<(line.count - 1)]
        guard !digits.isEmpty, digits.count <= 10, digits.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return Int(String(decoding: digits, as: UTF8.self))
    }

    private func readLine() async throws -> [UInt8] {
        while true {
            if let line = buffer.takeLine() {
                try chargeResponse(line.count + 2)
                return line
            }
            if let remainingResponseBytes, buffer.count >= remainingResponseBytes {
                throw IMAPFailure.responseTooLarge
            }
            try await fill()
        }
    }

    private func chargeResponse(_ count: Int) throws {
        guard let remainingResponseBytes else { return }
        guard count <= remainingResponseBytes else {
            throw IMAPFailure.responseTooLarge
        }
        self.remainingResponseBytes = remainingResponseBytes - count
    }

    private func read(_ count: Int) async throws -> [UInt8] {
        while true {
            if let bytes = buffer.take(count) {
                reading?(bytes.count)
                return bytes
            }
            if let reading {
                try Task.checkCancellation()
                reading(buffer.count)
            }
            try await fill()
        }
    }

    private func fill() async throws {
        guard let socket else { throw MailSocketFailure.closed }
        let data = try await socket.read()
        guard !data.isEmpty else { throw MailSocketFailure.closed }
        buffer.append(data)
    }

    private func drop() {
        socket?.close()
        socket = nil
        isTLS = false
        buffer.removeAll()
        selection = nil
    }

    private func acquire() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
