import Foundation

enum HarnessWorkspaceRootLaunchArguments {
    static func flag(for harness: HarnessKind) -> String? {
        flagsByHarness[harness]
    }

    static func arguments(for roots: [URL], harness: HarnessKind) -> [String] {
        guard let flag = flag(for: harness) else { return [] }
        return arguments(for: roots, flag: flag)
    }

    static func arguments(for roots: [URL], flag: String) -> [String] {
        roots.flatMap { root in
            [flag, root.standardizedFileURL.path(percentEncoded: false)]
        }
    }

    private static let flagsByHarness: [HarnessKind: String] = [:]
}
