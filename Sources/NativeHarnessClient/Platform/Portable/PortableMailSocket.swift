struct LiveMailSockets: MailSocketOpening {
    static let isSupported = false

    func open(host: String, port: Int, tls: Bool) async throws -> any MailSocket {
        throw MailSocketFailure.unreachable("Mail connections are not available on this platform yet.")
    }
}
