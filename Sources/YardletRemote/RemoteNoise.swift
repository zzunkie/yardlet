import Crypto
import Foundation

public enum RemoteNoise {
    public static let protocolName = "Noise_IK_25519_ChaChaPoly_SHA256"
    public static let prologue = Data("yardlet-remote/2".utf8)
    public static let maxMessageLength = 65_535
    public static let tagLength = 16
    public static let keyLength = 32
    public static let maxChunkLength = maxMessageLength - tagLength - 1

    public struct Failure: Error, Equatable, Sendable {
        public var reason: String
        public init(_ reason: String) { self.reason = reason }

        public static let undecryptable = Failure("Decryption failed")
    }
}

public struct RemoteKeyPair: Equatable, Sendable {
    public let privateKey: Data
    public let publicKey: Data

    public init(privateKey: Data) throws {
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        self.privateKey = key.rawRepresentation
        publicKey = key.publicKey.rawRepresentation
    }

    public static func generate() -> RemoteKeyPair {
        let key = Curve25519.KeyAgreement.PrivateKey()
        return try! RemoteKeyPair(privateKey: key.rawRepresentation)
    }

    func agree(with publicKey: Data) throws -> Data {
        let mine = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        let theirs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        let shared = try mine.sharedSecretFromKeyAgreement(with: theirs)
        return shared.withUnsafeBytes { Data($0) }
    }
}

public struct RemoteNoiseCipher: @unchecked Sendable {
    var key: SymmetricKey?
    private(set) var nonce: UInt64 = 0

    init(key: Data? = nil) {
        self.key = key.map { SymmetricKey(data: $0) }
    }

    var hasKey: Bool { key != nil }

    private func nonceBytes() -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: nonce.littleEndian) { bytes.append(contentsOf: $0) }
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    public mutating func encrypt(_ plaintext: Data, ad: Data = Data()) throws -> Data {
        guard let key else { return plaintext }
        guard nonce < .max else { throw RemoteNoise.Failure("Nonce exhausted") }
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: nonceBytes(), authenticating: ad)
        nonce += 1
        return box.ciphertext + box.tag
    }

    public mutating func decrypt(_ ciphertext: Data, ad: Data = Data()) throws -> Data {
        guard let key else { return ciphertext }
        guard nonce < .max else { throw RemoteNoise.Failure("Nonce exhausted") }
        guard ciphertext.count >= RemoteNoise.tagLength else { throw RemoteNoise.Failure("Message too short") }
        let split = ciphertext.count - RemoteNoise.tagLength
        do {
            let box = try ChaChaPoly.SealedBox(nonce: nonceBytes(), ciphertext: ciphertext.prefix(split),
                                               tag: ciphertext.suffix(RemoteNoise.tagLength))
            let plaintext = try ChaChaPoly.open(box, using: key, authenticating: ad)
            nonce += 1
            return plaintext
        } catch {
            throw RemoteNoise.Failure.undecryptable
        }
    }
}

struct RemoteNoiseSymmetric {
    private(set) var chainingKey: Data
    private(set) var hash: Data
    var cipher = RemoteNoiseCipher()

    init(protocolName: String) {
        let name = Data(protocolName.utf8)
        hash = name.count <= 32 ? name + Data(count: 32 - name.count) : Data(SHA256.hash(data: name))
        chainingKey = hash
    }

    mutating func mixHash(_ data: Data) {
        hash = Data(SHA256.hash(data: hash + data))
    }

    mutating func mixKey(_ input: Data) {
        let (chaining, key) = Self.hkdf2(chainingKey, input)
        chainingKey = chaining
        cipher = RemoteNoiseCipher(key: key)
    }

    mutating func encryptAndHash(_ plaintext: Data) throws -> Data {
        let ciphertext = try cipher.encrypt(plaintext, ad: hash)
        mixHash(ciphertext)
        return ciphertext
    }

    mutating func decryptAndHash(_ ciphertext: Data) throws -> Data {
        let plaintext = try cipher.decrypt(ciphertext, ad: hash)
        mixHash(ciphertext)
        return plaintext
    }

    func split() -> (RemoteNoiseCipher, RemoteNoiseCipher) {
        let (first, second) = Self.hkdf2(chainingKey, Data())
        return (RemoteNoiseCipher(key: first), RemoteNoiseCipher(key: second))
    }

    static func hmac(_ key: Data, _ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    static func hkdf2(_ chainingKey: Data, _ input: Data) -> (Data, Data) {
        let temp = hmac(chainingKey, input)
        let first = hmac(temp, Data([1]))
        let second = hmac(temp, first + Data([2]))
        return (first, second)
    }
}

public struct RemoteNoiseHandshake {
    public enum Role: Sendable {
        case initiator
        case responder
    }

    public let role: Role
    private var symmetric = RemoteNoiseSymmetric(protocolName: RemoteNoise.protocolName)
    private let localStatic: RemoteKeyPair
    private var localEphemeral: RemoteKeyPair?
    public private(set) var remoteStatic: Data?
    private var remoteEphemeral: Data?
    private let presetEphemeral: RemoteKeyPair?

    public init(role: Role, localStatic: RemoteKeyPair, remoteStatic: Data? = nil,
                prologue: Data = RemoteNoise.prologue, ephemeral: RemoteKeyPair? = nil) throws {
        self.role = role
        self.localStatic = localStatic
        presetEphemeral = ephemeral
        symmetric.mixHash(prologue)
        switch role {
        case .initiator:
            guard let remoteStatic, remoteStatic.count == 32 else { throw RemoteNoise.Failure("IK needs the responder's key") }
            self.remoteStatic = remoteStatic
            symmetric.mixHash(remoteStatic)
        case .responder:
            symmetric.mixHash(localStatic.publicKey)
        }
    }

    public var handshakeHash: Data { symmetric.hash }

    public mutating func writeMessage1(payload: Data) throws -> Data {
        guard role == .initiator, localEphemeral == nil, let remoteStatic else { throw RemoteNoise.Failure("Out of order") }
        let ephemeral = presetEphemeral ?? .generate()
        localEphemeral = ephemeral
        var message = ephemeral.publicKey
        symmetric.mixHash(ephemeral.publicKey)
        symmetric.mixKey(try ephemeral.agree(with: remoteStatic))
        message += try symmetric.encryptAndHash(localStatic.publicKey)
        symmetric.mixKey(try localStatic.agree(with: remoteStatic))
        message += try symmetric.encryptAndHash(payload)
        try Self.checkLength(message)
        return message
    }

    public mutating func readMessage1(_ message: Data) throws -> Data {
        guard role == .responder, remoteEphemeral == nil else { throw RemoteNoise.Failure("Out of order") }
        try Self.checkLength(message)
        let bytes = Data(message)
        guard bytes.count >= 32 + 32 + RemoteNoise.tagLength * 2 else { throw RemoteNoise.Failure("Message 1 too short") }
        let ephemeral = bytes.prefix(32)
        remoteEphemeral = ephemeral
        symmetric.mixHash(ephemeral)
        symmetric.mixKey(try localStatic.agree(with: ephemeral))
        let encryptedStatic = bytes.dropFirst(32).prefix(32 + RemoteNoise.tagLength)
        let initiatorStatic = try symmetric.decryptAndHash(Data(encryptedStatic))
        remoteStatic = initiatorStatic
        symmetric.mixKey(try localStatic.agree(with: initiatorStatic))
        return try symmetric.decryptAndHash(Data(bytes.dropFirst(32 + 32 + RemoteNoise.tagLength)))
    }

    public mutating func writeMessage2(payload: Data) throws -> Data {
        guard role == .responder, localEphemeral == nil, let remoteEphemeral, let remoteStatic else {
            throw RemoteNoise.Failure("Out of order")
        }
        let ephemeral = presetEphemeral ?? .generate()
        localEphemeral = ephemeral
        var message = ephemeral.publicKey
        symmetric.mixHash(ephemeral.publicKey)
        symmetric.mixKey(try ephemeral.agree(with: remoteEphemeral))
        symmetric.mixKey(try ephemeral.agree(with: remoteStatic))
        message += try symmetric.encryptAndHash(payload)
        try Self.checkLength(message)
        return message
    }

    public mutating func readMessage2(_ message: Data) throws -> Data {
        guard role == .initiator, let localEphemeral, remoteEphemeral == nil else { throw RemoteNoise.Failure("Out of order") }
        try Self.checkLength(message)
        let bytes = Data(message)
        guard bytes.count >= 32 + RemoteNoise.tagLength else { throw RemoteNoise.Failure("Message 2 too short") }
        let ephemeral = bytes.prefix(32)
        remoteEphemeral = ephemeral
        symmetric.mixHash(ephemeral)
        symmetric.mixKey(try localEphemeral.agree(with: ephemeral))
        symmetric.mixKey(try localStatic.agree(with: ephemeral))
        return try symmetric.decryptAndHash(Data(bytes.dropFirst(32)))
    }

    public func split() -> (send: RemoteNoiseCipher, receive: RemoteNoiseCipher) {
        let (first, second) = symmetric.split()
        return role == .initiator ? (first, second) : (second, first)
    }

    private static func checkLength(_ message: Data) throws {
        guard message.count <= RemoteNoise.maxMessageLength else { throw RemoteNoise.Failure("Message too long") }
    }
}

public enum RemoteNoiseFraming {
    public static func seal(_ message: Data, with cipher: inout RemoteNoiseCipher) throws -> [Data] {
        var frames: [Data] = []
        var offset = message.startIndex
        repeat {
            let end = message.index(offset, offsetBy: RemoteNoise.maxChunkLength, limitedBy: message.endIndex) ?? message.endIndex
            var plaintext = Data([end == message.endIndex ? 1 : 0])
            plaintext += message[offset..<end]
            frames.append(try cipher.encrypt(plaintext))
            offset = end
        } while offset < message.endIndex
        return frames
    }

    public struct Joiner: Sendable {
        private var pending = Data()
        public var limit: Int

        public init(limit: Int) {
            self.limit = limit
        }

        public mutating func add(_ frame: Data, with cipher: inout RemoteNoiseCipher) throws -> Data? {
            guard frame.count <= RemoteNoise.maxMessageLength else { throw RemoteNoise.Failure("Frame too long") }
            let plaintext = try cipher.decrypt(frame)
            guard let flag = plaintext.first, flag <= 1 else { throw RemoteNoise.Failure("Bad chunk flag") }
            pending += plaintext.dropFirst()
            guard pending.count <= limit else { throw TooLarge() }
            guard flag == 1 else { return nil }
            defer { pending = Data() }
            return pending
        }

        public struct TooLarge: Error {}
    }
}
