import Foundation
#if os(Windows)
import WinSDK
#endif

extension WorkspaceFileLocation {
    static func names(aFileHere path: String, from workspace: URL, rules: PathRules = .current) -> Bool {
        guard rules.isWindows else { return true }
        guard !rules.names(path).contains(where: PathRules.isReadAsAnotherNameOnWindows) else { return false }
        return !rules.isNetworkOrDevice(path) || rules.isInside(path, folder: rules.path(of: workspace))
    }

    static func canLookQuickly(at path: String, from workspace: URL) -> Bool {
        guard names(aFileHere: path, from: workspace) else { return false }
#if os(Windows)
        guard let drive = drive(of: path), drive != self.drive(of: PathRules.current.path(of: workspace)) else { return true }
        let kind = "\(drive)\\".withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) }
        return kind == UINT(DRIVE_FIXED)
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
