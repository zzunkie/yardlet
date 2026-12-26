import Foundation
import YardletRemote

@propertyWrapper
struct OutsideName: Codable, Hashable, Sendable {
    private var name: String

    var wrappedValue: String {
        get { name }
        set { name = RemoteFileDownload.visible(newValue) }
    }

    init(wrappedValue: String) {
        name = RemoteFileDownload.visible(wrappedValue)
    }

    init(from decoder: Decoder) throws {
        self.init(wrappedValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}
