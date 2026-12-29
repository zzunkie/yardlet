import Foundation

enum RemotePictureMessage {
    private static let start = Data(#"{"event":"tabFrame","#.utf8)
    private static let key = Data(#""image":""#.utf8)
    private static let quote = Data("\"".utf8)
    private static let headLength = 512

    static func text(_ event: RemoteEvent) -> String? {
        guard event.event == .tabFrame, let picture = event.image else { return nil }
        var rest = event
        rest.image = Data()
        guard var data = try? RemoteJSON.encoder.encode(rest), let place = place(in: data) else { return nil }
        data.insert(contentsOf: picture.base64EncodedData(), at: place)
        return String(decoding: data, as: UTF8.self)
    }

    static func event(_ data: Data) -> RemoteEvent? {
        guard let place = place(in: data), let end = data.range(of: quote, in: place..<data.endIndex),
              let picture = Data(base64Encoded: data[place..<end.lowerBound]) else { return nil }
        var rest = data[..<place]
        rest.append(data[end.lowerBound...])
        guard var event = try? JSONDecoder().decode(RemoteEvent.self, from: rest) else { return nil }
        event.image = picture
        return event
    }

    private static func place(in data: Data) -> Data.Index? {
        let head = data.prefix(headLength)
        guard head.starts(with: start) else { return nil }
        return head.range(of: key)?.upperBound
    }
}
