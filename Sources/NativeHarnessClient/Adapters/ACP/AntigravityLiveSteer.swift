import Foundation

struct AntigravityLiveSteer: Sendable {
    static let preferenceKey = "YardletAntigravityLiveSteer"
    static let pluginName = "yardlet-live-steer"

    static var isSupported: Bool {
#if os(Windows)
        false
#else
        true
#endif
    }

    static func isEnabled(in defaults: UserDefaults = .yardlet) -> Bool {
        isSupported && defaults.bool(forKey: preferenceKey)
    }

    let folder: URL
    let isEnabled: @Sendable () -> Bool

    static var live: AntigravityLiveSteer {
        AntigravityLiveSteer(
            folder: FileManager.default.homeDirectoryForCurrentUser
                .appending(path: ".gemini/config/plugins/\(pluginName)", directoryHint: .isDirectory),
            isEnabled: { Self.isEnabled(in: .yardlet) })
    }

    static func setEnabled(_ isOn: Bool, in defaults: UserDefaults = .yardlet) -> String? {
        guard isSupported else { return nil }
        let plugin = AntigravityLiveSteer(folder: live.folder, isEnabled: { isOn })
        do {
            try plugin.reconcile()
        } catch {
            return error.localizedDescription
        }
        defaults.set(isOn, forKey: preferenceKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
        return nil
    }

    static let didChangeNotification = Notification.Name("YardletAntigravityLiveSteerDidChange")

    static let manifest = """
    {
      "name": "\(pluginName)",
      "author": "Yardlet"
    }

    """

    static let hooks = """
    {
      "\(pluginName)": {
        "PreInvocation": [
          { "type": "command", "command": "./deliver.sh", "timeout": 5 }
        ]
      }
    }

    """

    static let deliverScript = """
    #!/bin/sh
    # Added by Yardlet while its "Steer Antigravity turns" setting is on; turning it off removes this folder.
    # Hands a message Yardlet left for this conversation to the running turn, or answers {}.
    # The payload's first "conversationId" key, in the C locale so no byte of the user's input stops grep or sed.
    LC_ALL=C
    export LC_ALL
    id=$(grep -o '"conversationId"[[:space:]]*:[[:space:]]*"[0-9A-Za-z-]*"' | head -n 1 | sed 's/.*"\\([0-9A-Za-z-]*\\)"$/\\1/')
    file="pending/$id.json"
    if [ -n "$id" ] && [ -f "$file" ] && mv "$file" "$file.$$" 2>/dev/null; then
      cat "$file.$$"
      rm -f "$file.$$"
    else
      echo '{}'
    fi

    """

    private var manifestURL: URL { folder.appending(path: "plugin.json") }
    private var pendingFolder: URL { folder.appending(path: "pending", directoryHint: .isDirectory) }

    var isInstalled: Bool {
        guard Self.isRealFolder(folder), !Self.isLink(manifestURL),
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode([String: String].self, from: data) else { return false }
        return manifest["name"] == Self.pluginName && manifest["author"] == "Yardlet"
    }

    func install(fileManager: FileManager = .default) throws {
        guard folder.lastPathComponent == Self.pluginName else { return }
        let path = folder.path(percentEncoded: false)
        if Self.isLink(folder) || fileManager.fileExists(atPath: path) && !isInstalled {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: path])
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if Self.isLink(pendingFolder) { try fileManager.removeItem(at: pendingFolder) }
        try fileManager.createDirectory(at: pendingFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let files = [("hooks.json", Self.hooks, 0o600), ("deliver.sh", Self.deliverScript, 0o700),
                     ("plugin.json", Self.manifest, 0o600)]
        for (name, contents, permissions) in files {
            let url = folder.appending(path: name)
            let data = Data(contents.utf8)
            if Self.isLink(url) || (try? Data(contentsOf: url)) != data {
                try Self.write(data, to: url, permissions: permissions, fileManager: fileManager)
            }
        }
        for (path, permissions) in [(folder, 0o700), (pendingFolder, 0o700), (folder.appending(path: "deliver.sh"), 0o700)] {
            try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: path.path(percentEncoded: false))
        }
    }

    private static func write(_ data: Data, to url: URL, permissions: Int, fileManager: FileManager) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        guard fileManager.createFile(atPath: temporary.path(percentEncoded: false), contents: data,
                                     attributes: [.posixPermissions: permissions]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path(percentEncoded: false)])
        }
        do {
            if isLink(url) { try fileManager.removeItem(at: url) }
            if fileManager.fileExists(atPath: url.path(percentEncoded: false)) {
                _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: url)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    private static func isLink(_ url: URL) -> Bool { type(of: url) == .typeSymbolicLink }

    private static func isRealFolder(_ url: URL) -> Bool { type(of: url) == .typeDirectory }

    private static func type(of url: URL) -> FileAttributeType? {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
    }

    func remove(fileManager: FileManager = .default) throws {
        guard folder.lastPathComponent == Self.pluginName,
              fileManager.fileExists(atPath: folder.path(percentEncoded: false)), isInstalled else { return }
        try fileManager.removeItem(at: folder)
    }

    func reconcile(fileManager: FileManager = .default) throws {
        if isEnabled() { try install(fileManager: fileManager) } else { try remove(fileManager: fileManager) }
    }

    private func pendingURL(_ conversationID: String) -> URL? {
        guard !conversationID.isEmpty,
              conversationID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return pendingFolder.appending(path: "\(conversationID).json")
    }

    func leave(_ texts: [String], for conversationID: String, fileManager: FileManager = .default) throws {
        guard let url = pendingURL(conversationID) else {
            throw HarnessAdapterError.invalidProviderEvent(L10n.string("Antigravity did not take this message."))
        }
        try install(fileManager: fileManager)
        let steps = texts.map { ["userMessage": $0] }
        let data = try JSONSerialization.data(withJSONObject: ["injectSteps": steps], options: [.withoutEscapingSlashes])
        try Self.write(data, to: url, permissions: 0o600, fileManager: fileManager)
    }

    func takeBack(for conversationID: String, fileManager: FileManager = .default) -> [String]? {
        guard let url = pendingURL(conversationID) else { return nil }
        let claimed = url.appendingPathExtension("yardlet-\(UUID().uuidString)")
        do {
            try fileManager.moveItem(at: url, to: claimed)
        } catch {
            return nil
        }
        defer { try? fileManager.removeItem(at: claimed) }
        guard let data = try? Data(contentsOf: claimed),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let steps = object["injectSteps"] as? [[String: Any]] else { return [] }
        return steps.compactMap { $0["userMessage"] as? String }
    }
}

struct AntigravitySteerLedger: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        let messageID: String
        let text: String
    }

    private(set) var waiting: [Entry] = []
    private(set) var taken: [Entry] = []
    private var chunks = ""
    private(set) var readIDs: Set<String> = []

    var isEmpty: Bool { waiting.isEmpty && taken.isEmpty }

    func wasRead(_ messageID: String) -> Bool { readIDs.contains(messageID) }

    mutating func hookTookWaiting() {
        taken += waiting
        waiting = []
    }

    mutating func add(_ entry: Entry) {
        waiting.append(entry)
    }

    mutating func withdraw(_ messageID: String) -> Bool {
        guard let index = waiting.firstIndex(where: { $0.messageID == messageID }) else { return false }
        waiting.remove(at: index)
        return true
    }

    func holds(_ messageID: String) -> Bool {
        waiting.contains { $0.messageID == messageID } || taken.contains { $0.messageID == messageID }
    }

    mutating func read(chunk: String) -> String? {
        let candidates = taken + waiting
        guard !candidates.isEmpty else { return nil }
        chunks += chunk
        let seen = chunks.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = candidates.first(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(seen) }) else {
            chunks = ""
            return nil
        }
        guard first.text.trimmingCharacters(in: .whitespacesAndNewlines) == seen else { return nil }
        chunks = ""
        if waiting.contains(first) { hookTookWaiting() }
        taken.removeAll { $0 == first }
        readIDs.insert(first.messageID)
        return first.messageID
    }

    mutating func settle(fileHadMessages: Bool, hookPresent: Bool) -> (read: [String], returned: [String]) {
        var read = taken.map(\.messageID)
        var returned: [String] = []
        if fileHadMessages || !hookPresent {
            returned = waiting.map(\.messageID)
        } else {
            read += waiting.map(\.messageID)
        }
        let readBefore = readIDs
        self = AntigravitySteerLedger()
        readIDs = readBefore.union(read)
        return (read, returned)
    }
}
