import Foundation

package enum ComputerUseWire {
    package static let helperName = "Yardlet Computer Use"
    package static let helperIdentifierSuffix = ".computer-use"
    package static let socketArgument = "--yardlet-socket"
    package static let idleLimit: Duration = .seconds(600)
    package static let maximumFrame = 64 << 20
    package static let longestString = 8_192

    package static func appIdentifier(ofHelper helper: String) -> String? {
        guard helper.hasSuffix(helperIdentifierSuffix), helper.count > helperIdentifierSuffix.count else { return nil }
        return String(helper.dropLast(helperIdentifierSuffix.count))
    }

    package static func requirement(identifier: String, team: String?) -> String {
        let quoted = "\"" + identifier.replacingOccurrences(of: "\"", with: "") + "\""
        guard let team, !team.isEmpty else { return "identifier \(quoted)" }
        let unit = "\"" + team.replacingOccurrences(of: "\"", with: "") + "\""
        return "identifier \(quoted) and anchor apple generic and certificate leaf[subject.OU] = \(unit)"
    }

    package static func frame(_ body: Data) -> Data {
        var length = UInt32(body.count).bigEndian
        var framed = Data(bytes: &length, count: 4)
        framed.append(body)
        return framed
    }

    package static func length(ofHeader header: Data) -> Int? {
        guard header.count == 4 else { return nil }
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        return length <= maximumFrame ? length : nil
    }
}

package struct ComputerUseRect: Codable, Equatable, Sendable {
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

package struct ComputerUseAccess: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, Sendable {
        case accessibility
        case screenRecording
    }

    package var accessibility: Bool
    package var screenRecording: Bool

    package init(accessibility: Bool, screenRecording: Bool) {
        self.accessibility = accessibility
        self.screenRecording = screenRecording
    }
}

package struct ComputerUseApp: Codable, Equatable, Sendable {
    package var pid: Int32
    package var bundleID: String?
    package var name: String
    package var category: String?
    package var opensWebLinks: Bool
    package var isFrontmost: Bool
    package var isHidden: Bool

    package init(pid: Int32, bundleID: String?, name: String, category: String? = nil, opensWebLinks: Bool = false,
                 isFrontmost: Bool = false, isHidden: Bool = false) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.category = category
        self.opensWebLinks = opensWebLinks
        self.isFrontmost = isFrontmost
        self.isHidden = isHidden
    }
}

package struct ComputerUseApps: Codable, Equatable, Sendable {
    package var apps: [ComputerUseApp]
    package var secondsSincePersonInput: Double?

    package init(apps: [ComputerUseApp], secondsSincePersonInput: Double? = nil) {
        self.apps = apps
        self.secondsSincePersonInput = secondsSincePersonInput
    }
}

package struct ComputerUseWindow: Codable, Equatable, Sendable {
    package var id: UInt32
    package var title: String?
    package var frame: ComputerUseRect
    package var isMinimized: Bool
    package var isOnScreen: Bool
    package var isFocused: Bool

    package init(id: UInt32, title: String?, frame: ComputerUseRect, isMinimized: Bool = false, isOnScreen: Bool = true,
                 isFocused: Bool = false) {
        self.id = id
        self.title = title
        self.frame = frame
        self.isMinimized = isMinimized
        self.isOnScreen = isOnScreen
        self.isFocused = isFocused
    }
}

package struct ComputerUseNode: Codable, Equatable, Sendable {
    package var depth: Int
    package var path: [Int]
    package var role: String
    package var subrole: String?
    package var identifier: String?
    package var title: String?
    package var label: String?
    package var value: String?
    package var placeholder: String?
    package var actions: [String]
    package var isEnabled: Bool
    package var isFocused: Bool
    package var isSelected: Bool
    package var frame: ComputerUseRect?

    package init(depth: Int, path: [Int], role: String, subrole: String? = nil, identifier: String? = nil,
                 title: String? = nil, label: String? = nil, value: String? = nil, placeholder: String? = nil,
                 actions: [String] = [], isEnabled: Bool = true, isFocused: Bool = false, isSelected: Bool = false,
                 frame: ComputerUseRect? = nil) {
        self.depth = depth
        self.path = path
        self.role = role
        self.subrole = subrole
        self.identifier = identifier
        self.title = title
        self.label = label
        self.value = value
        self.placeholder = placeholder
        self.actions = actions
        self.isEnabled = isEnabled
        self.isFocused = isFocused
        self.isSelected = isSelected
        self.frame = frame
    }
}

package struct ComputerUseTree: Codable, Equatable, Sendable {
    package var nodes: [ComputerUseNode]
    package var isTruncated: Bool
    package var seconds: Double

    package init(nodes: [ComputerUseNode], isTruncated: Bool = false, seconds: Double = 0) {
        self.nodes = nodes
        self.isTruncated = isTruncated
        self.seconds = seconds
    }
}

package struct ComputerUseCapture: Codable, Equatable, Sendable {
    package var png: Data
    package var pixelWidth: Int
    package var pixelHeight: Int
    package var window: ComputerUseRect
    package var source: ComputerUseRect
    package var backingScale: Double

    package init(png: Data, pixelWidth: Int, pixelHeight: Int, window: ComputerUseRect, source: ComputerUseRect,
                 backingScale: Double) {
        self.png = png
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.window = window
        self.source = source
        self.backingScale = backingScale
    }
}

package struct ComputerUseHelperFailure: Codable, Equatable, Error, Sendable {
    package enum Kind: String, Codable, Sendable {
        case noAccessibility
        case noScreenRecording
        case appNotFound
        case blocked
        case windowNotFound
        case timedOut
        case unavailable
        case failed
    }

    package var kind: Kind
    package var message: String

    package init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

package struct ComputerUseRequest: Codable, Equatable, Sendable {
    package enum Command: Codable, Equatable, Sendable {
        case access
        case askForAccess(ComputerUseAccess.Kind)
        case apps
        case windows(pid: Int32, bundleID: String?)
        case snapshot(pid: Int32, bundleID: String?, window: UInt32, limit: Int)
        case screenshot(pid: Int32, bundleID: String?, window: UInt32, longestEdge: Int, region: ComputerUseRect?)
        case quit
    }

    package var id: UInt64
    package var command: Command

    package init(id: UInt64, command: Command) {
        self.id = id
        self.command = command
    }
}

package struct ComputerUseResponse: Codable, Equatable, Sendable {
    package enum Outcome: Codable, Equatable, Sendable {
        case access(ComputerUseAccess)
        case apps(ComputerUseApps)
        case windows([ComputerUseWindow])
        case snapshot(ComputerUseTree)
        case screenshot(ComputerUseCapture)
        case done
        case failed(ComputerUseHelperFailure)
    }

    package var id: UInt64
    package var outcome: Outcome

    package init(id: UInt64, outcome: Outcome) {
        self.id = id
        self.outcome = outcome
    }
}
