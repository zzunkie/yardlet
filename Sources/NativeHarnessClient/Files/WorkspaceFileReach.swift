import Foundation
#if os(Windows)
import WinSDK
import YardletRemote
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

    static func onDrive(_ path: String, from workspace: URL?) -> String {
#if os(Windows)
        guard path.hasPrefix("/"), RemoteFileReader.isDrivePath(ofShell: path) || RemoteFileReader.isTemporaryPath(ofShell: path)
        else { return path }
        if let own = workspace.flatMap({ DiskLook.root(of: PathRules.current.path(of: $0)) }), !own.hasPrefix("//"),
           DiskLook.isQuick(own + path), FileManager.default.fileExists(atPath: own + path) { return own + path }
        return RemoteFileReader.drivePath(ofShellPath: path) ?? RemoteFileReader.temporaryPath(ofShellPath: path) ?? path
#else
        return path
#endif
    }

    static func namedByAgent(_ path: String) -> String {
        let placed = onDrive(path, from: nil)
        return placed == path ? path : PathRules.current.nativePath(placed)
    }

    static func canLookQuickly(at path: String, from workspace: URL?) -> Bool {
        let rules = PathRules.current, isWhole = rules.isAbsolute(path) || rules.isNetworkOrDevice(path)
        return mayLook(at: path, from: workspace) && DiskLook.isQuick(isWhole ? path : workspace.map(rules.path) ?? path)
    }

    static func mayLook(at path: String, from workspace: URL?) -> Bool {
        if let workspace, !names(aFileHere: path, from: workspace) { return false }
#if os(Windows)
        let isElsewhere = PathRules.current.isNetworkOrDevice(path)
        guard !isElsewhere, let drive = DiskLook.root(of: path) else { return workspace != nil || !isElsewhere }
        if let workspace, drive == DiskLook.root(of: PathRules.current.path(of: workspace)) { return true }
        let kind = "\(drive)\\".withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) }
        return kind == UINT(DRIVE_FIXED) || kind == UINT(DRIVE_NO_ROOT_DIR)
#else
        return true
#endif
    }
}
