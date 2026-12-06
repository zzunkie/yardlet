import Foundation

struct BrowserViewportEmulation: Equatable, Sendable {
    enum Owner: Equatable, Sendable {
        case person
        case agent
        case remote
    }

    struct Preset: Equatable, Sendable {
        let id: String
        let width: Int
        let height: Int
    }

    static let mobile = Preset(id: "mobile", width: 375, height: 812)
    static let tablet = Preset(id: "tablet", width: 768, height: 1024)
    static let laptop = Preset(id: "1280x800", width: 1280, height: 800)
    static let computer = Preset(id: "1024x768", width: 1024, height: 768)
    static let maximumSide = 9999

    var width: Int
    var height: Int
    var mobile: Bool
    var owner: Owner

    init(width: Int, height: Int, owner: Owner) {
        self.width = width
        self.height = height
        mobile = width < 768
        self.owner = owner
    }

    init(width: Int, height: Int, mobile: Bool, owner: Owner) {
        self.init(width: width, height: height, owner: owner)
        self.mobile = mobile
    }

    init(_ preset: Preset, owner: Owner) {
        self.init(width: preset.width, height: preset.height, owner: owner)
    }

    var preset: Preset? {
        [Self.mobile, Self.tablet, Self.laptop, Self.computer].first { $0.width == width && $0.height == height }
    }

    var deviceMetrics: [String: JSONValue] {
        ["width": .integer(Int64(width)), "height": .integer(Int64(height)),
         "deviceScaleFactor": .integer(mobile ? 2 : 0), "mobile": .bool(mobile)]
    }

    static func phoneUserAgent(chromeMajor: String) -> String {
        "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(chromeMajor).0.0.0 Mobile Safari/537.36"
    }

    static func phoneUserAgentMetadata(brands: [JSONValue]) -> JSONValue {
        .object(["brands": .array(brands), "platform": .string("Android"), "platformVersion": .string("14.0.0"),
                 "architecture": .string(""), "model": .string("Pixel 8"), "mobile": .bool(true)])
    }

    static func chromeMajor(in userAgent: String) -> String? {
        guard let range = userAgent.range(of: #"Chrome/\d+"#, options: .regularExpression) else { return nil }
        return String(userAgent[range].dropFirst("Chrome/".count))
    }

    static func pageFrame(for size: CGSize, in bounds: CGSize) -> (origin: CGPoint, scale: CGFloat) {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return (CGPoint(x: 0, y: 0), 1) }
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        return (CGPoint(x: ((bounds.width - size.width * scale) / 2).rounded(), y: 0), scale)
    }
}
