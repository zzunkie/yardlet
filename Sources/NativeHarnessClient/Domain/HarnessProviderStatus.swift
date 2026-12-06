import Foundation

struct HarnessRateLimit: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case allowed
        case warning
        case rejected
    }

    enum Window: String, Codable, Sendable {
        case session
        case weekly
        case model
        case overage
    }

    struct WindowUsage: Codable, Equatable, Sendable {
        let window: Window
        let model: String?
        let usedFraction: Double
        let resetsAt: Date?
    }

    var status: Status
    var window: Window?
    var model: String?
    var resetsAt: Date?
    var usedFraction: Double?
    var isUsingOverage = false
    var windows: [WindowUsage] = []
    var message: String?
}

struct HarnessProviderRetry: Codable, Equatable, Sendable {
    enum Cause: String, Codable, Sendable {
        case overloaded
        case rateLimited
        case serverError
        case connection
        case other
    }

    let attempt: Int
    let maxRetries: Int
    let cause: Cause
}

struct HarnessContextCompaction: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case started
        case completed
        case failed
    }

    var phase: Phase
    var tokensBefore: UInt64? = nil
    var tokensAfter: UInt64? = nil
    var message: String? = nil
    var whileIdle: Bool? = nil
    var providerID: String? = nil

    var savedTokens: UInt64? {
        guard let tokensBefore, let tokensAfter, tokensBefore > tokensAfter else { return nil }
        return tokensBefore - tokensAfter
    }
}
