import YardletRemote

extension RemoteHostSettings {
    @MainActor
    static func keyHidingNote(_ settings: RemoteHostSettings?) -> String {
        let isMac = [YardletSetting.simulator, .keepWorkingWithLidClosed].contains { settings?.values[$0.id] != nil }
        return settings?.credentialHidingAllowedBuild == false && !isMac ? L10n.string("Always on until Windows Hello is set up.")
            : L10n.string("Always on in a build that is not team-signed.")
    }
}
