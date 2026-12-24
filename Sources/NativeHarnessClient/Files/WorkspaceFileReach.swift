import Foundation
#if os(Windows)
import WinSDK
#endif

extension WorkspaceFileLocation {
    static func names(aFileHere path: String, from workspace: URL, rules: PathRules = .current) -> Bool {
        names(aFileHere: path, from: [workspace], rules: rules)
    }

    static func names(aFileHere path: String, from folders: [URL], rules: PathRules = .current) -> Bool {
        guard rules.isWindows else { return true }
        guard !rules.names(path).contains(where: PathRules.isReadAsAnotherNameOnWindows) else { return false }
        return !rules.isNetworkOrDevice(path) || folders.contains { rules.isInside(path, folder: rules.path(of: $0)) }
    }

    static func isHere(_ file: URL, from folders: [URL], rules: PathRules = .current) -> Bool {
        names(aFileHere: rules.path(of: file), from: folders, rules: rules)
    }

    static func canLookQuickly(at path: String, from workspace: URL?) -> Bool {
        if let workspace, !names(aFileHere: path, from: workspace) { return false }
#if os(Windows)
        guard let drive = drive(of: path) else { return workspace != nil || !PathRules.current.isNetworkOrDevice(path) }
        if let workspace, drive == self.drive(of: PathRules.current.path(of: workspace)) { return true }
        let kind = "\(drive)\\".withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) }
        return kind == UINT(DRIVE_FIXED) || kind == UINT(DRIVE_NO_ROOT_DIR)
#else
        return true
#endif
    }

#if os(Windows)
    private static func drive(of path: String) -> String? {
        let name = PathRules.current.names(path).first { !$0.isEmpty }
        return name.flatMap { $0.count == 2 && $0.hasSuffix(":") ? $0.uppercased() : nil }
    }
#endif
}
