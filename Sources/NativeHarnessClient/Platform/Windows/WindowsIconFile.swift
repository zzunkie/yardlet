import Foundation

enum WindowsIconFile {
    static func isDrawing(_ data: Data) -> Bool {
        String(decoding: data.prefix(1_024), as: UTF8.self).range(of: "<svg", options: .caseInsensitive) != nil
    }

    static func largestPicture(in data: Data) -> Data {
        let bytes = [UInt8](data)
        func number(_ place: Int, count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(bytes[place + $1]) << (8 * $1) } }
        guard bytes.count > 22, number(0, count: 2) == 0, number(2, count: 2) == 1 else { return data }
        let entries = (0..<number(4, count: 2)).compactMap { index -> (head: ArraySlice<UInt8>, area: Int, body: ArraySlice<UInt8>)? in
            let place = 6 + index * 16
            guard place + 16 <= bytes.count else { return nil }
            let size = number(place + 8, count: 4), start = number(place + 12, count: 4)
            guard size > 0, start >= 6, start <= bytes.count, size <= bytes.count - start else { return nil }
            let width = bytes[place] == 0 ? 256 : Int(bytes[place]), height = bytes[place + 1] == 0 ? 256 : Int(bytes[place + 1])
            return (bytes[place..<place + 12], width * height, bytes[start..<start + size])
        }
        guard let best = entries.max(by: { $0.area < $1.area }) else { return data }
        if best.body.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return Data(best.body) }
        return Data([0, 0, 1, 0, 1, 0] + best.head + [22, 0, 0, 0] + best.body)
    }
}
