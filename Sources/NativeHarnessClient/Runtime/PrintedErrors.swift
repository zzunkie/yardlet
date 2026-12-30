import Foundation

enum PrintedErrors {
    static func text(_ data: Data) -> String {
#if os(Windows)
        WindowsLetters.printedText(data)
#else
        String(decoding: data, as: UTF8.self)
#endif
    }
}
