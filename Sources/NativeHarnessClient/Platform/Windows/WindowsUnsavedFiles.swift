import Foundation
import WinSDK

extension WindowsClipboard {
    static let virtualFiles = "FileGroupDescriptorW"
    private static let mostNames = 3

    static func names(inDescriptors data: Data) -> [String] {
        let head = MemoryLayout<UINT>.size, size = MemoryLayout<FILEDESCRIPTORW>.size
        let nameStart = size - Int(MAX_PATH) * MemoryLayout<WCHAR>.size
        let bytes = [UInt8](data)
        guard bytes.count >= head else { return [] }
        let count = bytes.prefix(head).reversed().reduce(0) { $0 << 8 | Int($1) }
        return (0..<min(count, (bytes.count - head) / size)).compactMap { index in
            let start = head + index * size
            let units = stride(from: start + nameStart, to: start + size, by: 2).lazy
                .map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }.prefix { $0 != 0 }
            let name = String(decoding: Array(units), as: UTF16.self)
            return name.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init)
        }
    }

    static func unsavedNotice(_ names: [String]) -> String {
        guard !names.isEmpty else {
            return L10n.string("This can't be attached from where it is. Save it to a folder first, then attach it from there.")
        }
        let shown = names.prefix(mostNames).joined(separator: ", ") + (names.count > mostNames ? "…" : "")
        return L10n.format("Can't be attached from where it is: %@. Save it to a folder first, then attach it from there.", shown)
    }
}
