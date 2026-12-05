import CommonCrypto
import CryptoKit
import Foundation
import MCP
import Network
import Security

/// Pairs iMCP with iMCP Helper through a one-time code that the helper shows in its window.
///
/// Until it is paired, the helper accepts only pairing connections,
/// which use TLS with a pre-shared key derived from the code.
/// On a pairing connection, iMCP sends a new random 256-bit key,
/// and both apps keep that key in their keychains.
/// Later connections use TLS with that key,
/// so a connection without it fails the TLS handshake.
///
/// The code is short, so the pairing connection's TLS protects the key
/// only as long as its ECDHE key exchange holds.
/// On macOS 26 and later, iMCP also seals the key with X-Wing HPKE
/// to a one-time public key from the helper (see `Exchange`),
/// so someone who records the connection must break both X25519 and ML-KEM-768 to read the key.
/// The code and the TLS handshake still authenticate the two apps to each other.
///
/// A process that pretends to be the helper while iMCP pairs
/// receives a TLS `Finished` message that it can use to search for the code offline.
/// The key derivation makes each guess slow,
/// and the code stops working once iMCP pairs or after a few failed handshakes.
enum HomeHelperPairing {
    /// The version of the protocol between iMCP and the helper.
    /// The helper declares it in its Info.plist and its Bonjour TXT record;
    /// helpers from before pairing declare neither.
    static let protocolVersion = 3
    static let protocolVersionInfoKey = "iMCPHelperProtocolVersion"
    static let protocolVersionTXTKey = "protocol"
    static let processIDTXTKey = "pid"
    /// Present with the value `1` while the helper shows a code.
    static let pairingTXTKey = "pairing"
    static let serviceType = "_imcp-helper._tcp"

    /// iMCP's bundle identifier, which the helper uses to find iMCP and open its pairing window.
    static let appBundleIdentifier = "co.dododo.iMCP"
    /// The URL that opens iMCP's pairing window.
    /// It carries no data: iMCP reads only its scheme and host.
    static let appPairingURL = URL(string: "imcp://pair")!

    /// Whether `url` asks iMCP to open its pairing window.
    /// Ignores every other part of the URL, so a link can't pass a code or any other data.
    static func isPairingURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == appPairingURL.scheme && url.host()?.lowercased() == appPairingURL.host()
    }

    /// How many failed pairing handshakes the helper allows before it replaces the code.
    static let failedPairingLimit = 5
    /// PBKDF2-HMAC-SHA256 iterations, about half a second on Apple silicon.
    static let keyDerivationIterations: UInt32 = 3_500_000
    /// The only cipher suite that the apps accept: ECDHE with the pre-shared key,
    /// so a recorded connection stays secret even if the code or key is found later.
    static let cipherSuite = tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))!

    /// Crockford's base32 alphabet, which leaves out I, L, O, and U.
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let codeLength = 8
    private static let groupLength = 4
    private static let keyDerivationSalt = Data("iMCP Helper pairing code v3".utf8)
    private static let pairingIdentity = Data("iMCP Helper pairing v3".utf8)
    private static let pairedIdentity = Data("iMCP Helper paired v3".utf8)

    // MARK: - Code

    /// Makes a code of eight characters, which holds 40 random bits.
    static func generateCode() throws -> String {
        var bytes = [UInt8](repeating: 0, count: codeLength)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw HomeError("Cannot create a pairing code for iMCP Helper.")
        }
        // 256 is a multiple of 32, so every character is equally likely.
        return format(String(bytes.map { alphabet[Int($0 & 31)] }))
    }

    /// Returns the code's characters without separators, in uppercase,
    /// or nil if the text isn't a code.
    /// Accepts spaces and hyphens, either case,
    /// and the letters that Crockford's base32 reads as digits (I and L as 1, O as 0).
    static func normalize(_ text: String) -> String? {
        var characters: [Character] = []
        for character in text.uppercased() {
            switch character {
            case " ", "-": continue
            case "I", "L": characters.append("1")
            case "O": characters.append("0")
            case _ where alphabet.contains(character): characters.append(character)
            default: return nil
            }
        }
        guard characters.count == codeLength else { return nil }
        return String(characters)
    }

    /// Formats a code in two hyphen-separated groups, such as `0123-ABCD`.
    static func format(_ code: String) -> String {
        let characters = Array(normalize(code) ?? code)
        return stride(from: 0, to: characters.count, by: groupLength)
            .map { String(characters[$0 ..< min($0 + groupLength, characters.count)]) }
            .joined(separator: "-")
    }

    // MARK: - Keys

    /// Derives the pairing connection's pre-shared key from a code with PBKDF2-HMAC-SHA256.
    static func pairingKey(code: String) throws -> SymmetricKey {
        guard let code = normalize(code) else { throw HomeError("That isn't an iMCP Helper pairing code.") }
        let password = Array(code.utf8).map { CChar(bitPattern: $0) }
        var key = [UInt8](repeating: 0, count: 32)
        let status = keyDerivationSalt.withUnsafeBytes { salt in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                password,
                password.count,
                salt.bindMemory(to: UInt8.self).baseAddress,
                salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                keyDerivationIterations,
                &key,
                key.count
            )
        }
        guard status == kCCSuccess else { throw HomeError("Cannot prepare the pairing code (\(status)).") }
        return SymmetricKey(data: key)
    }

    /// Makes the random 256-bit key that iMCP sends when it pairs.
    static func generateKey() -> SymmetricKey { SymmetricKey(size: .bits256) }

    /// TCP parameters for a pairing connection, with the code's key.
    static func pairingParameters(code: String) throws -> NWParameters {
        parameters(key: try pairingKey(code: code), identity: pairingIdentity)
    }

    /// TCP parameters for a paired connection, with the key that iMCP sent when it paired.
    static func parameters(key: SymmetricKey) -> NWParameters {
        parameters(key: key, identity: pairedIdentity)
    }

    /// Returns TCP parameters for the loopback interface
    /// with TLS 1.2 that uses only one pre-shared key.
    private static func parameters(key: SymmetricKey, identity: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(
            options,
            key.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData,
            identity.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
        )
        // PSK cipher suites exist only in TLS 1.2.
        // Network.framework still offers and accepts its default PSK suites,
        // so both apps also check the negotiated suite with `usesCipherSuite(_:)`.
        sec_protocol_options_append_tls_ciphersuite(options, cipherSuite)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let parameters = NWParameters(tls: tls)
        parameters.acceptLocalOnly = true
        parameters.requiredInterfaceType = .loopback
        parameters.includePeerToPeer = false
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        return parameters
    }

    /// Whether a ready connection negotiated `cipherSuite`.
    static func usesCipherSuite(_ connection: NWConnection) -> Bool {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return false }
        return sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata.securityProtocolMetadata) == cipherSuite
    }

    /// The JSON-RPC error code with which the helper refuses a pairing and doesn't keep its key.
    /// Other errors, such as a failed send, don't say whether the helper kept the key.
    static let refusalCode = -32010

    // MARK: - Exchange

    /// How iMCP sends the key on a pairing connection.
    /// The raw value is the version of the pairing exchange.
    enum Exchange: Int, Sendable {
        /// iMCP sends the key as plain JSON in `Pair`, protected only by the connection's TLS.
        /// Versions of macOS before 26 have no X-Wing, so they use this exchange.
        case plain = 1
        /// iMCP asks for the helper's one-time X-Wing public key with `Begin`,
        /// then sends the key sealed to it with HPKE in `Pair`.
        case sealed = 2

        /// The exchange for this version of macOS.
        /// Both apps run on one Mac, so both choose the same exchange,
        /// and neither accepts the other one.
        static var current: Exchange {
            if #available(macOS 26.0, iOS 26.0, macCatalyst 26.0, *) { .sealed } else { .plain }
        }
    }

    /// The request that starts a sealed exchange:
    /// iMCP sends the version of its exchange, and the helper answers with a one-time public key.
    /// A helper that uses the plain exchange doesn't have this method.
    enum Begin: MCP.Method {
        static let name = "imcp/pair/begin"

        struct Parameters: Hashable, Codable, Sendable {
            let version: Int
        }

        struct Result: Hashable, Codable, Sendable {
            /// The raw representation of an X-Wing (ML-KEM-768 with X25519) public key.
            let publicKey: Data
        }
    }

    /// The request that ends a pairing:
    /// iMCP sends the key that both apps use from then on,
    /// as `key` in the plain exchange and as `sealedKey` in the sealed exchange.
    enum Pair: MCP.Method {
        static let name = "imcp/pair"

        struct Parameters: Hashable, Codable, Sendable {
            var key: Data?
            var sealedKey: SealedKey?
        }
    }

    /// A pairing key that HPKE sealed to the helper's one-time public key.
    struct SealedKey: Hashable, Codable, Sendable {
        let encapsulatedKey: Data
        let ciphertext: Data
    }

    /// The helper's key pair for one sealed exchange.
    /// The private key exists only in this value, so it is gone when the helper drops the value.
    struct OneTimeKey: Sendable {
        /// The raw representation of the public key, which the helper sends to iMCP.
        let publicKey: Data
        private let openKey: @Sendable (SealedKey, Data) throws -> Data

        @available(macOS 26.0, iOS 26.0, macCatalyst 26.0, *)
        init() throws {
            let privateKey = try XWingMLKEM768X25519.PrivateKey.generate()
            publicKey = privateKey.publicKey.rawRepresentation
            openKey = { sealed, info in
                var recipient = try HPKE.Recipient(
                    privateKey: privateKey,
                    ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256,
                    info: info,
                    encapsulatedKey: sealed.encapsulatedKey
                )
                return try recipient.open(sealed.ciphertext)
            }
        }

        /// Opens a key that iMCP sealed with the same `info`.
        func open(_ sealed: SealedKey, info: Data) throws -> Data {
            guard sealed.ciphertext.count == sealedKeyLength else {
                throw HomeError("The sealed pairing key has the wrong length.")
            }
            return try openKey(sealed, info)
        }
    }

    /// Seals a pairing key to the helper's one-time public key with HPKE in base mode.
    /// HPKE with X-Wing has no mode that takes a pre-shared key,
    /// so the TLS handshake with the code is what authenticates the helper.
    @available(macOS 26.0, iOS 26.0, macCatalyst 26.0, *)
    static func seal(_ key: Data, to publicKey: Data, info: Data) throws -> SealedKey {
        var sender = try HPKE.Sender(
            recipientKey: try XWingMLKEM768X25519.PublicKey(rawRepresentation: publicKey),
            ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256,
            info: info
        )
        let ciphertext = try sender.seal(key)
        return SealedKey(encapsulatedKey: sender.encapsulatedKey, ciphertext: ciphertext)
    }

    /// The length of a sealed pairing key: the 32-byte key and the 16-byte AES-GCM tag.
    static let sealedKeyLength = 48
    private static let sealingLabel = Data("iMCP Helper pairing key v2".utf8)
    /// RFC 5705 reserves labels that begin with "EXPERIMENTAL" for private use.
    private static let exporterLabel = "EXPERIMENTAL iMCP Helper pairing"
    private static let exportedSecretLength = 32

    /// The HPKE `info` for a pairing key: a fixed label, then a secret exported from the TLS connection.
    /// Both apps export the same secret only from the same TLS connection,
    /// so a sealed key opens only on the connection that iMCP sealed it for.
    static func sealingInfo(exportedSecret: Data) -> Data { sealingLabel + exportedSecret }

    /// The HPKE `info` for a pairing key on a ready connection.
    static func sealingInfo(for connection: NWConnection) throws -> Data {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
            let secret = sec_protocol_metadata_create_secret(
                metadata.securityProtocolMetadata,
                exporterLabel.utf8.count,
                exporterLabel,
                exportedSecretLength
            ),
            case let secret = Data(secret as DispatchData), secret.count == exportedSecretLength
        else { throw HomeError("Cannot bind the pairing key to its connection.") }
        return sealingInfo(exportedSecret: secret)
    }

    // MARK: - Keychain

    /// Keeps the pairing key as a generic password in this app's keychain.
    struct Keychain: Sendable {
        /// The helper's key.
        static let helper = Keychain(service: "iMCP Helper pairing key")
        /// iMCP's key.
        /// Its own service keeps the apps' items apart in the login keychain,
        /// which unsigned builds use.
        static let app = Keychain(service: "iMCP pairing key for iMCP Helper")
        /// The key that iMCP sent while pairing, until the helper acknowledges it.
        static let appPending = Keychain(service: "iMCP pending pairing key for iMCP Helper")

        let service: String
        private let account = "pairing-key"

        /// Returns the stored key, or nil if there is none.
        func read() throws -> SymmetricKey? {
            for dataProtection in [true, false] {
                var query = baseQuery(dataProtection: dataProtection)
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var result: AnyObject?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                switch status {
                case errSecSuccess:
                    guard let data = result as? Data, data.count == 32 else { return nil }
                    return SymmetricKey(data: data)
                // Apps without an application identifier get errSecItemNotFound
                // from the data protection keychain, not errSecMissingEntitlement,
                // so check the file-based keychain in both cases.
                case errSecItemNotFound, errSecMissingEntitlement:
                    continue
                default:
                    throw HomeError("Cannot read the pairing from the keychain (\(status)).")
                }
            }
            return nil
        }

        func save(_ key: SymmetricKey) throws {
            for dataProtection in [true, false] {
                let query = baseQuery(dataProtection: dataProtection)
                SecItemDelete(query as CFDictionary)
                var item = query
                item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
                // The data protection keychain applies this attribute; the file-based keychain ignores it.
                if dataProtection {
                    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                }
                let status = SecItemAdd(item as CFDictionary, nil)
                if status == errSecSuccess { return }
                // Apps without an application identifier, such as unsigned Debug builds,
                // can't use the data protection keychain.
                if status != errSecMissingEntitlement {
                    throw HomeError("Cannot save the pairing in the keychain (\(status)).")
                }
            }
        }

        func delete() throws {
            for dataProtection in [true, false] {
                let status = SecItemDelete(baseQuery(dataProtection: dataProtection) as CFDictionary)
                guard [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(status) else {
                    throw HomeError("Cannot remove the pairing from the keychain (\(status)).")
                }
            }
        }

        private func baseQuery(dataProtection: Bool) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecUseDataProtectionKeychain as String: dataProtection,
            ]
        }
    }
}
