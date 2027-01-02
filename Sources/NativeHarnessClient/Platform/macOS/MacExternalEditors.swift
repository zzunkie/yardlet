import AppKit
import Foundation

@MainActor
enum MacExternalEditors {
    static func installed(defaults: UserDefaults = .yardlet) -> [ExternalEditor] {
        var found: [ExternalEditor] = []
        var seenURLs = Set<URL>()
        for spec in ExternalEditorCatalog.known {
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: spec.bundleID) else { continue }
            let standardized = appURL.standardizedFileURL
            guard seenURLs.insert(standardized).inserted else { continue }
            let displayName = FileManager.default.displayName(atPath: standardized.path(percentEncoded: false))
                .replacingOccurrences(of: ".app", with: "")
            let name = displayName.isEmpty ? spec.name : displayName
            found.append(ExternalEditor(id: spec.bundleID, name: name, appURL: standardized))
        }
        return ExternalEditorCatalog.ordered(found, recentIDs: ExternalEditorCatalog.recentIDs(in: defaults))
    }

    @discardableResult
    static func open(_ fileURL: URL, in editor: ExternalEditor, defaults: UserDefaults = .yardlet) -> Bool {
        guard ExternalEditorCatalog.isSafeLaunchTarget(fileURL) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([fileURL], withApplicationAt: editor.appURL, configuration: configuration)
        ExternalEditorCatalog.remember(editor.id, in: defaults)
        return true
    }
}
