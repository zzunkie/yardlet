import Foundation
@preconcurrency import WindowsFoundation

extension WindowsErrorWords {
    static func of(_ error: any Swift.Error) -> String? {
        (error as? WindowsFoundation.Error).map { result(UInt32(bitPattern: $0.hr)) }
    }

    static func result(_ code: UInt32) -> String {
        of(code).map { "\($0) (0x\(String(code, radix: 16)))" } ?? L10n.format("Windows couldn't do this (error %lld).", Int64(code))
    }
}
