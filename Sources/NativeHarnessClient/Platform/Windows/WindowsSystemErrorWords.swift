import Foundation
import FoundationNetworking
import WinSDK

extension Error {
    @_disfavoredOverload var localizedDescription: String {
        WindowsSystemErrorWords.of(self as NSError) ?? (self as NSError).localizedDescription
    }
}

enum WindowsSystemErrorWords {
    static func of(_ error: NSError) -> String? {
        switch error.domain {
        case NSCocoaErrorDomain where error.userInfo[NSLocalizedDescriptionKey] == nil: file(error) ?? unnamed(error)
        case NSPOSIXErrorDomain: device(error) ?? unnamed(error)
        case NSURLErrorDomain: connection(error)
        default: unnamed(error)
        }
    }

    private static func file(_ error: NSError) -> String? {
        let path = error.userInfo[NSFilePathErrorKey] as? String ?? (error.userInfo[NSURLErrorKey] as? URL)?.nativePath
        let name = path.map { URL(filePath: $0).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
        switch CocoaError.Code(rawValue: error.code) {
        case .fileNoSuchFile, .fileReadNoSuchFile: return missing(name)
        case .fileReadNoPermission, .fileWriteNoPermission, .fileWriteVolumeReadOnly: return refused(name)
        case .fileWriteFileExists:
            return name.map { L10n.format("“%@” already exists.", $0) } ?? L10n.string("A file with this name already exists.")
        case .fileWriteOutOfSpace: return full
        case .fileReadCorruptFile, .propertyListReadCorrupt, .coderReadCorrupt, .coderValueNotFound:
            return name.map { L10n.format("The content of “%@” can't be read.", $0) } ?? L10n.string("The content can't be read.")
        case .fileReadInvalidFileName, .fileWriteInvalidFileName:
            return name.map { L10n.format("Windows can't use the name “%@”.", $0) }
        case .fileReadUnknown, .fileWriteUnknown: return name.map { L10n.format("Windows can't read or change “%@” now.", $0) }
        default: return nil
        }
    }

    private static func device(_ error: NSError) -> String? {
        switch Int32(truncatingIfNeeded: error.code) {
        case ENOENT: missing(nil)
        case EACCES, EPERM: refused(nil)
        case ENOSPC: full
        default: nil
        }
    }

    private static func connection(_ error: NSError) -> String? {
        let words = error.localizedDescription
        guard words != ProxySignIn.words else { return words }
        return switch URLError.Code(rawValue: error.code) {
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed:
            L10n.string("The server couldn't be found. Check your internet connection.")
        case .cannotConnectToHost: L10n.string("Couldn't connect to the server.")
        case .timedOut: L10n.string("The server took too long to answer.")
        case .networkConnectionLost: L10n.string("The connection to the server was lost.")
        case .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            L10n.string("The server's certificate has expired, or the date and time of this PC are wrong.")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
            L10n.string("A secure connection to the server couldn't be made.")
        case .badServerResponse: L10n.string("The server's answer couldn't be read.")
        case .badURL, .unsupportedURL: L10n.string("This address can't be opened.")
        default: unnamed(error) ?? L10n.format("The connection failed: %@", words)
        }
    }

    private static func unnamed(_ error: NSError) -> String? {
        guard error.localizedDescription.hasPrefix("The operation could not be completed.") else { return nil }
        if let words = windows(error.userInfo[NSUnderlyingErrorKey] as? NSError) { return words }
        let kind = error.domain.split(separator: ".").last.map(String.init) ?? error.domain
        return L10n.format("The operation couldn't be completed (%@ %lld).", kind, Int64(error.code))
    }

    private static func windows(_ error: NSError?) -> String? {
        guard let error, error.domain == "org.swift.Foundation.WindowsError" else { return nil }
        let code = DWORD(truncatingIfNeeded: error.code)
        return WindowsErrorWords.of(code) ?? L10n.format("Windows error %lld", Int64(code))
    }

    private static func missing(_ name: String?) -> String {
        name.map { L10n.format("“%@” doesn't exist.", $0) } ?? L10n.string("The file or folder doesn't exist.")
    }

    private static func refused(_ name: String?) -> String {
        name.map { L10n.format("Windows doesn't allow access to “%@”. Another program may have it open.", $0) }
            ?? L10n.string("Windows doesn't allow access to this file. Another program may have it open.")
    }

    private static var full: String { L10n.string("There isn't enough space on the disk.") }
}
