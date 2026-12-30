import Foundation

struct DesktopWindowPlacement: Codable, Equatable {
    struct Frame: Codable, Equatable {
        var x: Int
        var y: Int
        var width: Int
        var height: Int
    }

    var frame: Frame
    var isMaximized: Bool
    var countsPixels: Bool?
    var scale: Double?

    static let mainWindowKey = "WindowsMainWindowPlacement"
    static func mainWindowKey(number: Int) -> String { number > 1 ? "\(mainWindowKey)-\(number)" : mainWindowKey }

    static let remoteWindowKey = "WindowsRemoteWindowPlacement"

    func fitted(into area: Frame, minimumWidth: Int, minimumHeight: Int) -> DesktopWindowPlacement {
        let width = min(max(frame.width, minimumWidth), area.width)
        let height = min(max(frame.height, minimumHeight), area.height)
        let x = min(max(frame.x, area.x), area.x + area.width - width)
        let y = min(max(frame.y, area.y), area.y + area.height - height)
        return DesktopWindowPlacement(frame: Frame(x: x, y: y, width: width, height: height), isMaximized: isMaximized)
    }

    static func over(_ source: Frame?, width: Int, height: Int, offset: Int, in area: Frame) -> Frame {
        let anchor = source ?? area
        let frame = Frame(x: anchor.x + (anchor.width - width) / 2 + offset, y: anchor.y + (anchor.height - height) / 2 + offset,
                          width: width, height: height)
        return DesktopWindowPlacement(frame: frame, isMaximized: false).fitted(into: area, minimumWidth: 0, minimumHeight: 0).frame
    }

    func beside(_ offset: Int) -> DesktopWindowPlacement {
        DesktopWindowPlacement(frame: Frame(x: frame.x + offset, y: frame.y + offset, width: frame.width, height: frame.height),
                               isMaximized: false, countsPixels: countsPixels, scale: scale)
    }

    func resized(for new: Double) -> DesktopWindowPlacement {
        guard let scale, scale > 0, new > 0, new != scale else { return self }
        var resized = self
        resized.frame.width = Int(saturating: (Double(frame.width) * new / scale).rounded())
        resized.frame.height = Int(saturating: (Double(frame.height) * new / scale).rounded())
        resized.scale = new
        return resized
    }

    func inPixels(scale: Double) -> DesktopWindowPlacement {
        guard countsPixels != true else { return self }
        func pixels(_ length: Int) -> Int { Int(saturating: (Double(length) * scale).rounded()) }
        return DesktopWindowPlacement(frame: Frame(x: pixels(frame.x), y: pixels(frame.y), width: pixels(frame.width),
                                                   height: pixels(frame.height)),
                                      isMaximized: isMaximized, countsPixels: true)
    }

    func inPoints(scale: Double) -> DesktopWindowPlacement {
        guard countsPixels == true, scale > 0 else { return self }
        func points(_ length: Int) -> Int { Int(saturating: (Double(length) / scale).rounded()) }
        return DesktopWindowPlacement(frame: Frame(x: points(frame.x), y: points(frame.y), width: points(frame.width),
                                                   height: points(frame.height)),
                                      isMaximized: isMaximized)
    }

    static func saved(_ key: String, in defaults: UserDefaults = .yardlet) -> DesktopWindowPlacement? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(DesktopWindowPlacement.self, from: $0) }
    }

    static func forget(_ key: String, in defaults: UserDefaults = .yardlet) {
        defaults.removeObject(forKey: key)
        defaults.synchronize()
    }

    func save(_ key: String, in defaults: UserDefaults = .yardlet) {
        guard frame.width > 0, frame.height > 0, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
        defaults.synchronize()
    }
}

enum DesktopDialogWidth {
    static func fitting(_ width: Double, windowWidth: Double) -> Double {
        guard windowWidth.isFinite, windowWidth > 0 else { return width }
        return min(width, max(280, windowWidth - 96))
    }
}

enum DesktopSidebarWidth {
    static let minimum: Double = 240
    static let maximum: Double = 520
    static let standard: Double = 240
    static let key = "WindowsSidebarWidth"

    static func clamped(_ width: Double) -> Double {
        min(max(width.rounded(), minimum), maximum)
    }

    static func fitting(_ width: Double, windowWidth: Double) -> Double {
        let set = clamped(width)
        guard windowWidth.isFinite, windowWidth > 0 else { return set }
        return max(minimum, min(set, (windowWidth - 1 - SplitPaneSizes.minimumWidth).rounded(.down)))
    }

    static func saved(in defaults: UserDefaults = .yardlet) -> Double {
        let width = defaults.double(forKey: key)
        return width > 0 ? clamped(width) : standard
    }

    static func save(_ width: Double, in defaults: UserDefaults = .yardlet) {
        defaults.set(clamped(width), forKey: key)
        defaults.synchronize()
    }
}
