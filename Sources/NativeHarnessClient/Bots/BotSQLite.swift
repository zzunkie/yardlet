import CSQLite
import Foundation

enum BotStateStoreError: Error, Equatable, Sendable {
    case openFailed(String)
    case newerVersion
    case sqlite(Int32, String)
    case unknownBot(String)
    case forgotten(String)
    case notFound(String)
}

final class BotSQLite {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private var handle: OpaquePointer?

    init(path: String) throws {
        if path != ":memory:" {
            try FileManager.default.createDirectory(at: URL(filePath: path).deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var opened: OpaquePointer?
        let code = sqlite3_open_v2(path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let opened else {
            let message = opened.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite open failed (\(code))"
            if let opened { sqlite3_close(opened) }
            throw BotStateStoreError.openFailed(message)
        }
        handle = opened
    }

    deinit { close() }

    func close() {
        if let handle { sqlite3_close(handle) }
        handle = nil
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execute("COMMIT;")
            return result
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    @discardableResult
    func run(_ sql: String, _ values: [BotSQLValue] = []) throws -> Int {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE || code == SQLITE_ROW else { throw failure() }
        return Int(sqlite3_changes(handle))
    }

    func rows(_ sql: String, _ values: [BotSQLValue] = []) throws -> [BotSQLRow] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var rows: [BotSQLRow] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw failure() }
            var columns: [BotSQLValue] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_NULL: columns.append(.null)
                case SQLITE_INTEGER: columns.append(.int(sqlite3_column_int64(statement, column)))
                case SQLITE_FLOAT: columns.append(.double(sqlite3_column_double(statement, column)))
                default: columns.append(.text(sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""))
                }
            }
            rows.append(BotSQLRow(values: columns))
        }
        return rows
    }

    func scalar(_ sql: String, _ values: [BotSQLValue] = []) throws -> BotSQLValue {
        try rows(sql, values).first?.values.first ?? .null
    }

    private func prepare(_ sql: String, _ values: [BotSQLValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .null: sqlite3_bind_null(statement, index)
            case let .int(number): sqlite3_bind_int64(statement, index, number)
            case let .double(number): sqlite3_bind_double(statement, index, number)
            case let .text(text): sqlite3_bind_text(statement, index, text, -1, Self.transient)
            }
        }
        return statement
    }

    private func failure() -> BotStateStoreError {
        let code = sqlite3_errcode(handle)
        let message = sqlite3_errmsg(handle).map { String(cString: $0) } ?? "SQLite error"
        return .sqlite(code, message)
    }
}

enum BotSQLValue: Equatable, Sendable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)

    init(_ text: String?) { self = text.map(BotSQLValue.text) ?? .null }
    init(_ number: Int?) { self = number.map { .int(Int64($0)) } ?? .null }
    init(_ date: Date?) { self = date.map { .double($0.timeIntervalSince1970) } ?? .null }

    var text: String? {
        switch self {
        case let .text(text): return text
        case let .int(number): return String(number)
        default: return nil
        }
    }

    var int: Int? {
        switch self {
        case let .int(number): return Int(number)
        case let .double(number): return Int(number)
        default: return nil
        }
    }

    var double: Double? {
        switch self {
        case let .double(number): return number
        case let .int(number): return Double(number)
        default: return nil
        }
    }

    var date: Date? {
        switch self {
        case let .double(number): return Date(timeIntervalSince1970: number)
        case let .int(number): return Date(timeIntervalSince1970: Double(number))
        default: return nil
        }
    }
}

struct BotSQLRow: Sendable {
    var values: [BotSQLValue]

    subscript(_ index: Int) -> BotSQLValue { index < values.count ? values[index] : .null }
}
