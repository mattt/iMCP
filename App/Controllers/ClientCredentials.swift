import CryptoKit
import Foundation
import OSLog
import Security

/// A secret that iMCP issues to one MCP client.
///
/// A client presents its credential through `imcp-server`,
/// which reads it from the ``environmentVariable`` environment variable
/// in the client's MCP server settings.
/// iMCP stores only the credential's ``identifier(for:)``,
/// a SHA-256 hash, so the credential itself can't be read back from iMCP.
enum ClientCredential {
    /// The environment variable that `imcp-server` reads the credential from.
    static let environmentVariable = LocalSocketHello.credentialEnvironmentVariable

    static let prefix = "imcp_"
    static let secretByteCount = 32

    /// Returns a new credential with 256 random bits.
    static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: secretByteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return prefix + base64URLEncoded(Data(bytes))
    }

    /// Returns the identifier that iMCP stores for `credential`,
    /// or `nil` if `credential` isn't in the format that ``generate()`` returns.
    static func identifier(for credential: String) -> String? {
        guard credential.hasPrefix(prefix),
            let secret = base64URLDecoded(String(credential.dropFirst(prefix.count))),
            secret.count == secretByteCount
        else { return nil }

        return SHA256.hash(data: Data(credential.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func base64URLEncoded(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecoded(_ string: String) -> Data? {
        guard string.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return nil
        }
        var base64 =
            string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

/// The name that a client reports, made safe to show.
enum ClientName {
    /// The most characters of a reported name that iMCP shows.
    static let maximumLength = 64

    /// The name to show when a client reports an empty name.
    static let unnamed = "Unnamed Client"

    /// Returns `name` on one line, without control or invisible formatting characters,
    /// such as bidirectional overrides, and at most ``maximumLength`` characters long.
    ///
    /// A client chooses its name freely,
    /// so it could otherwise imitate other text in the approval dialog.
    static func sanitized(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
                scalars.append(" ")
            default:
                scalars.append(scalar)
            }
        }
        let words = String(scalars).split(whereSeparator: \.isWhitespace)
        let line = words.joined(separator: " ")
        guard !line.isEmpty else { return unnamed }
        guard line.count > maximumLength else { return line }
        return line.prefix(maximumLength - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// What iMCP stores about a client that it trusts:
/// a credential that it issued, or a code signature.
struct ClientRecord: Codable, Equatable, Identifiable, Sendable {
    /// For a credential, its identifier, from ``ClientCredential/identifier(for:)``.
    /// For a signature, ``id(for:)``.
    var id: String
    /// The client name to show for the record.
    /// For a record made from the approval dialog,
    /// this is the name that the client reported when the person approved it.
    var name: String
    /// When iMCP issued the credential or trusted the signature.
    var issuedAt: Date
    /// Whether the client connects without an approval dialog.
    ///
    /// iMCP issues an untrusted credential when it writes a client's settings,
    /// so that the first approval can apply to that credential.
    var isTrusted: Bool
    /// The signing identity that the record trusts, or `nil` for a credential.
    ///
    /// The identity has no path or code hash, so it keeps working when the client updates.
    var signature: ClientSignature?
    /// When this client last connected or ran a tool, or `nil` if not recorded yet.
    var lastUsedAt: Date? = nil
    /// Whether `imcp auth login` made the record, or `nil` for a record of any other client.
    ///
    /// The name doesn't tell: another client can report the same one.
    var isCommandLine: Bool? = nil

    /// The name to show for the client: the signing identifier for a signature,
    /// or the stored name for a credential.
    ///
    /// For a signature, ``name`` is the name that the client reported when the person approved it,
    /// which any process can send, so iMCP doesn't show it.
    /// The approval dialog showed the signing identifier, and so does everything after it.
    var displayName: String {
        signature?.identifier ?? name
    }

    /// Returns the record identifier for a signing identity.
    ///
    /// A credential's identifier is a hexadecimal hash, so the two kinds can't collide.
    static func id(for signature: ClientSignature) -> String {
        "signature:\(signature.team):\(signature.identifier)"
    }

    /// How a connection that this record approves without a dialog was admitted.
    var admission: ClientAdmission {
        ClientAdmission(
            verifiedSignature: signature,
            credentialName: signature == nil ? name : nil,
            trustedRecordID: isTrusted ? id : nil
        )
    }
}

/// How iMCP admitted a connection,
/// which decides the client name that the connection's tool calls show.
///
/// iMCP decides this once, when it approves the connection,
/// and keeps it for the life of the connection.
/// Removing a trusted record closes the connections that it approved,
/// so the identity of an open connection doesn't change.
struct ClientAdmission: Equatable, Sendable {
    /// The signing identity of the client,
    /// if a verified signature admitted the connection:
    /// a trusted signature, or the dialog for a verified client.
    /// `nil` if a credential or the dialog for an unverified client admitted it.
    var verifiedSignature: ClientSignature?
    /// The name in the record of the credential that the client presented,
    /// if iMCP issued it and no verified signature admitted the connection.
    var credentialName: String?
    /// Only a trusted record can authorize Remote Mail, regardless of the displayed name.
    var trustedRecordID: String?

    /// The client that windows, alerts, and notifications show during the connection's tool calls.
    ///
    /// For a verified signature, the name is the signing identifier.
    /// For a credential that iMCP issued, it's the name in the credential's record,
    /// which the client can't change.
    /// The approval dialog, the "Client Connected" notification, and Settings show the same names.
    /// Otherwise it's `reportedName`, the name that the client sends in its `initialize` request,
    /// which any process can choose.
    ///
    /// `claimedName` is the `name` that the client sends there, even if it also sends a title.
    func toolCallClient(reportedName: String?, claimedName: String?) -> ToolCallClient {
        ToolCallClient(
            name: verifiedSignature?.identifier ?? credentialName ?? reportedName,
            isVerified: verifiedSignature != nil,
            team: verifiedSignature?.team,
            claimedName: claimedName,
            trustedRecordID: trustedRecordID
        )
    }
}

/// The client name that a connection's tool calls show, and whether iMCP verified it.
///
/// See ``ClientAdmission/toolCallClient(reportedName:claimedName:)``.
struct ToolCallClient: Equatable, Sendable {
    /// The signing identifier of a verified client, or else the name in its credential's record,
    /// or else the name that the client reports.
    var name: String?
    /// Whether `name` is the signing identifier of a client
    /// that a verified code signature admitted.
    var isVerified: Bool

    /// The team of a verified client.
    var team: String?
    /// The `name` that the client sends in its `initialize` request, not its title.
    var claimedName: String?
    var trustedRecordID: String?

    /// The client in the log, for anyone who can read the log.
    ///
    /// A client that isn't verified can put anything in its names,
    /// including personal information, so the label leaves them out.
    var logLabel: String {
        guard isVerified, let name, let team else { return "(not verified)" }
        return "\(name) (team \(team))"
    }

    /// ``claimedName`` on one short line, which the log must keep private.
    var privateLogName: String {
        // Sanitizing reads the whole name, which can be very long, so cut it first.
        ClientName.sanitized(String((claimedName ?? "").unicodeScalars.prefix(ClientName.maximumLength)))
    }
}

extension ToolCallContext {
    /// Runs `operation` as a tool call that `client` made on the connection `connectionID`.
    static func withCall<T>(
        connectionID: UUID,
        client: ToolCallClient,
        operation: () async throws -> T
    ) async rethrows -> T {
        try await $connectionID.withValue(connectionID) {
            try await $clientName.withValue(client.name) {
                try await $clientNameIsVerified.withValue(client.isVerified) {
                    try await $trustedRecordID.withValue(client.trustedRecordID) {
                        try await operation()
                    }
                }
            }
        }
    }
}

/// Persistent storage for ``ClientRecord`` values.
protocol ClientRecordStorage {
    func loadAll() throws -> [ClientRecord]
    func save(_ record: ClientRecord) throws
    /// Sets the last-used time of the stored record with `id`, and changes nothing else.
    ///
    /// - Returns: `false` if storage has no record with `id`.
    ///   This method never adds a record,
    ///   so a record that was removed since it was loaded stays removed.
    func updateLastUsed(id: String, at date: Date) throws -> Bool
    func delete(id: String) throws
    func deleteAll() throws
}

/// Stores client records in memory, for tests.
final class InMemoryClientRecordStorage: ClientRecordStorage {
    var records: [String: ClientRecord] = [:]
    var error: (any Error)?

    func loadAll() throws -> [ClientRecord] {
        if let error { throw error }
        return Array(records.values)
    }

    func save(_ record: ClientRecord) throws {
        if let error { throw error }
        records[record.id] = record
    }

    func updateLastUsed(id: String, at date: Date) throws -> Bool {
        if let error { throw error }
        guard records[id] != nil else { return false }
        records[id]?.lastUsedAt = date
        return true
    }

    func delete(id: String) throws {
        if let error { throw error }
        records.removeValue(forKey: id)
    }

    func deleteAll() throws {
        if let error { throw error }
        records.removeAll()
    }
}

/// Stores client records as generic password items in the Keychain.
///
/// Release builds use the data protection keychain,
/// where the items belong to the app's access group
/// and other apps can't read, add, or change them.
/// Each item holds a record in its attributes and no secret data;
/// the credential itself isn't stored.
struct KeychainClientRecordStorage: ClientRecordStorage {
    enum Error: Swift.Error, CustomStringConvertible {
        case status(OSStatus)

        var description: String {
            switch self {
            case .status(let status):
                let message = SecCopyErrorMessageString(status, nil) as String? ?? "Unknown error"
                return "\(message) (\(status))"
            }
        }
    }

    var service = "\(Bundle.main.bundleIdentifier ?? LocalSocket.appBundleIdentifier).client-credentials"

    /// Whether to use the data protection keychain.
    ///
    /// An unsigned Debug build has no application identifier,
    /// so the data protection keychain refuses it with `errSecMissingEntitlement`.
    /// Debug builds then fall back to the login keychain.
    /// Release builds don't contain the fallback.
    static let usesDataProtectionKeychain: Bool = {
        #if DEBUG
            // The login keychain doesn't limit items to this app:
            // any process that runs as the same user can add a record there,
            // including a trusted one, so a Debug build's trust protects nothing.
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecUseDataProtectionKeychain: true,
                kSecAttrService: "\(LocalSocket.appBundleIdentifier).entitlement-check",
                kSecMatchLimit: kSecMatchLimitOne,
            ]
            return SecItemCopyMatching(query as CFDictionary, nil) != errSecMissingEntitlement
        #else
            return true
        #endif
    }()

    private var baseQuery: [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
        ]
        if Self.usesDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain] = true
        }
        return query
    }

    func loadAll() throws -> [ClientRecord] {
        var query = baseQuery
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw Error.status(status) }

        let items = result as? [[CFString: Any]] ?? []
        let decoder = JSONDecoder()
        return items.compactMap { item in
            guard let data = item[kSecAttrGeneric] as? Data else { return nil }
            return try? decoder.decode(ClientRecord.self, from: data)
        }
    }

    private static func encoded(_ record: ClientRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(record)
    }

    func save(_ record: ClientRecord) throws {
        let data = try Self.encoded(record)

        var item = baseQuery
        item[kSecAttrAccount] = record.id

        let attributes: [CFString: Any] = [
            kSecAttrGeneric: data,
            kSecAttrLabel: "iMCP client: \(record.displayName)",
        ]
        var status = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            item.merge(attributes) { $1 }
            if Self.usesDataProtectionKeychain {
                item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Error.status(status) }
    }

    func updateLastUsed(id: String, at date: Date) throws -> Bool {
        var item = baseQuery
        item[kSecAttrAccount] = id

        // Read the stored record, not a cached copy,
        // so that the update keeps the trust and name that storage has now.
        var query = item
        query[kSecMatchLimit] = kSecMatchLimitOne
        query[kSecReturnAttributes] = true
        var result: CFTypeRef?
        let readStatus = SecItemCopyMatching(query as CFDictionary, &result)
        if readStatus == errSecItemNotFound { return false }
        guard readStatus == errSecSuccess else { throw Error.status(readStatus) }
        guard let attributes = result as? [CFString: Any],
            let data = attributes[kSecAttrGeneric] as? Data,
            var record = try? JSONDecoder().decode(ClientRecord.self, from: data)
        else { return false }

        record.lastUsedAt = date
        let update: [CFString: Any] = [kSecAttrGeneric: try Self.encoded(record)]
        let status = SecItemUpdate(item as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw Error.status(status) }
        return true
    }

    func delete(id: String) throws {
        var query = baseQuery
        query[kSecAttrAccount] = id
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Error.status(status) }
    }

    func deleteAll() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Error.status(status) }
    }
}

/// The open connections that each client record let in or was issued to.
///
/// Revoking a credential or a trusted signature stops it from approving new connections,
/// and this record lets iMCP close the connections that it already approved.
/// The `credentialID` of a signature is its record identifier.
struct CredentialSessions: Equatable {
    private(set) var connections: [String: Set<UUID>] = [:]
    /// The record that approved each connection.
    ///
    /// A connection can be in ``connections`` under more than one record,
    /// such as the untrusted credential that it presented
    /// and the signature that the person then chose to trust,
    /// so this keeps the one that approved it.
    private(set) var approvedRecordIDs: [UUID: String] = [:]

    /// Records that `connectionID` presented, or was issued, the credential with `credentialID`.
    mutating func add(_ connectionID: UUID, credentialID: String) {
        connections[credentialID, default: []].insert(connectionID)
    }

    /// Records that the record with `recordID` approved `connectionID`,
    /// so that removing the record closes the connection.
    mutating func approve(_ connectionID: UUID, recordID: String) {
        add(connectionID, credentialID: recordID)
        approvedRecordIDs[connectionID] = recordID
    }

    /// Forgets a connection that closed.
    mutating func remove(_ connectionID: UUID) {
        for (credentialID, var ids) in connections where ids.contains(connectionID) {
            ids.remove(connectionID)
            connections[credentialID] = ids.isEmpty ? nil : ids
        }
        approvedRecordIDs[connectionID] = nil
    }

    /// Returns the identifier of the credential or signature record that approved `connectionID`, if any.
    func approvedRecordID(for connectionID: UUID) -> String? {
        approvedRecordIDs[connectionID]
    }

    /// Forgets the credential with `credentialID` and returns its connections to close.
    mutating func revoke(credentialID: String) -> Set<UUID> {
        let closed = connections.removeValue(forKey: credentialID) ?? []
        approvedRecordIDs = approvedRecordIDs.filter { !closed.contains($0.key) && $0.value != credentialID }
        return closed
    }

    /// Forgets every credential and returns all their connections to close.
    mutating func revokeAll() -> Set<UUID> {
        defer {
            connections.removeAll()
            approvedRecordIDs.removeAll()
        }
        return connections.values.reduce(into: []) { $0.formUnion($1) }
    }
}

/// Issues, checks, and revokes client credentials, trusts clients by their code signatures,
/// and tracks clients that were trusted by name before credentials.
@MainActor
final class ClientCredentialStore {
    /// The `UserDefaults` key where earlier versions stored the names of trusted clients.
    static let legacyTrustedClientsKey = "trustedClients"

    /// Minimum interval between Keychain saves for `lastUsedAt` updates on the same record,
    /// so rapid tool calls don't thrash the Keychain.
    static let lastUsedSaveInterval: TimeInterval = 60

    private let storage: any ClientRecordStorage
    private let defaults: UserDefaults
    private let now: () -> Date
    private(set) var records: [String: ClientRecord] = [:]
    private var lastSavedUse: [String: Date] = [:]

    init(
        storage: any ClientRecordStorage,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.storage = storage
        self.defaults = defaults
        self.now = now
        reload()
    }

    /// Reads the records from storage again.
    func reload() {
        lastSavedUse.removeAll()
        do {
            records = Dictionary(try storage.loadAll().map { ($0.id, $0) }) { first, _ in first }
        } catch {
            Logger.server.error("Failed to load client credentials: \(String(describing: error), privacy: .public)")
            records = [:]
        }
    }

    /// The trusted clients, in Finder order of name, then in order of identifier.
    var trustedRecords: [ClientRecord] {
        records.values
            .filter(\.isTrusted)
            .sorted(byLocalizedName: \.displayName, tieBreaker: \.id)
    }

    /// Returns the record for `credential`, if iMCP issued it and hasn't revoked it.
    func record(for credential: String?) -> ClientRecord? {
        guard let credential, let id = ClientCredential.identifier(for: credential) else { return nil }
        return records[id]
    }

    /// Returns the record that trusts `signature`, if the person trusts the client by its signature.
    func record(for signature: ClientSignature) -> ClientRecord? {
        guard let record = records[ClientRecord.id(for: signature)], record.isTrusted,
            let trusted = record.signature,
            trusted.identifier == signature.identifier, trusted.team == signature.team
        else { return nil }
        return record
    }

    /// Stores a record that trusts `signature`.
    func trust(_ signature: ClientSignature, name: String) throws -> ClientRecord {
        let timestamp = now()
        let record = ClientRecord(
            id: ClientRecord.id(for: signature),
            name: name,
            issuedAt: timestamp,
            isTrusted: true,
            signature: signature,
            lastUsedAt: timestamp
        )
        try storage.save(record)
        records[record.id] = record
        lastSavedUse[record.id] = timestamp
        return record
    }

    /// Issues a credential and stores its record.
    ///
    /// - Returns: The credential, which iMCP can't show again,
    ///   and the stored record.
    func issue(
        name: String,
        trusted: Bool,
        isCommandLine: Bool = false
    ) throws -> (credential: String, record: ClientRecord) {
        let credential = ClientCredential.generate()
        guard let id = ClientCredential.identifier(for: credential) else {
            preconditionFailure("A generated credential has an identifier")
        }
        var record = ClientRecord(id: id, name: name, issuedAt: now(), isTrusted: trusted)
        if isCommandLine {
            record.isCommandLine = true
        }
        try storage.save(record)
        records[id] = record
        return (credential, record)
    }

    /// Marks the record with `id` as trusted.
    func trust(id: String) throws {
        guard var record = records[id] else { return }
        let timestamp = now()
        record.isTrusted = true
        record.lastUsedAt = timestamp
        try storage.save(record)
        records[id] = record
        lastSavedUse[id] = timestamp
    }

    /// Records that the trusted client with `id` connected or ran a tool.
    /// Updates the in-memory record immediately and saves to storage at most once per ``lastUsedSaveInterval``.
    @discardableResult
    func recordUse(id: String) -> Bool {
        guard var record = records[id], record.isTrusted else { return false }
        let timestamp = now()
        record.lastUsedAt = timestamp
        records[id] = record
        let shouldSave = lastSavedUse[id].map { timestamp.timeIntervalSince($0) >= Self.lastUsedSaveInterval } ?? true
        if shouldSave {
            do {
                // Update only the last-used time: a record removed or changed elsewhere stays as it is.
                if try storage.updateLastUsed(id: id, at: timestamp) {
                    lastSavedUse[id] = timestamp
                }
            } catch {
                Logger.server.error(
                    "Failed to save last-used time for client: \(String(describing: error), privacy: .public)"
                )
            }
        }
        return true
    }

    /// Deletes the record with `id`, so that its credential stops working.
    func revoke(id: String) throws {
        try storage.delete(id: id)
        records.removeValue(forKey: id)
        lastSavedUse.removeValue(forKey: id)
    }

    /// What removing trusted clients did.
    struct Removal {
        /// The connections that the removed records approved, which the caller closes.
        var connections: Set<UUID>
        /// The error from storage, if a record couldn't be deleted.
        var error: (any Error)?
    }

    /// Deletes the record with `id` and returns the connections that it approved.
    ///
    /// The connections are returned even if storage fails,
    /// so that the caller closes them.
    func remove(id: String, sessions: inout CredentialSessions) -> Removal {
        let connections = sessions.revoke(credentialID: id)
        do {
            try revoke(id: id)
            return Removal(connections: connections)
        } catch {
            return Removal(connections: connections, error: error)
        }
    }

    /// Deletes every record and every name from earlier versions,
    /// and returns every connection that a record approved.
    func removeAll(sessions: inout CredentialSessions) -> Removal {
        let connections = sessions.revokeAll()
        do {
            try revokeAll()
            return Removal(connections: connections)
        } catch {
            return Removal(connections: connections, error: error)
        }
    }

    /// Deletes every record and every name from earlier versions.
    func revokeAll() throws {
        try storage.deleteAll()
        records.removeAll()
        lastSavedUse.removeAll()
        defaults.removeObject(forKey: Self.legacyTrustedClientsKey)
    }

    // MARK: - Trust by name

    /// The names of clients that earlier versions trusted by name.
    ///
    /// These names no longer approve a connection.
    /// iMCP keeps them only to tell the person
    /// that a client needs to be approved again.
    var legacyTrustedNames: [String] {
        guard let data = defaults.data(forKey: Self.legacyTrustedClientsKey),
            let names = try? JSONDecoder().decode(Set<String>.self, from: data)
        else { return [] }
        // The names are unique, so a name is its own tie-breaker.
        return names.sorted(byLocalizedName: { $0 }, tieBreaker: { $0 })
    }

    /// Forgets that an earlier version trusted `name`.
    func removeLegacyTrustedName(_ name: String) {
        var names = Set(legacyTrustedNames)
        guard names.remove(name) != nil else { return }
        if names.isEmpty {
            defaults.removeObject(forKey: Self.legacyTrustedClientsKey)
        } else if let data = try? JSONEncoder().encode(names) {
            defaults.set(data, forKey: Self.legacyTrustedClientsKey)
        }
    }

    // MARK: - Approval

    /// What iMCP knows about a connection that asks for approval.
    struct Request: Equatable {
        /// The name that the client reported, which it can choose freely,
        /// after ``ClientName/sanitized(_:)``.
        var claimedName: String
        /// The record for the credential that the connection presented.
        var record: ClientRecord?
        /// Whether the connection presented a credential that iMCP doesn't recognize.
        var hasUnrecognizedCredential: Bool
        /// Whether an earlier version trusted a client with the claimed name.
        var wasTrustedByName: Bool
        /// What iMCP found out about the client's code signature.
        var verification: ClientVerification = .unidentified
        /// The code that the dialog shows for a login of the command-line client, or `nil` for any other request.
        ///
        /// iMCP makes the code, and no other request shows one.
        /// The name that an unverified program reports appears only in quotation marks in a note.
        /// The title can show text that a developer chose: the signing identifier of a verified client.
        var loginCode: LoginCode?

        /// Whether the request is a login of the command-line client,
        /// which gets a trusted credential when the person allows it.
        var isLogin: Bool { loginCode != nil }

        /// The client whose signature iMCP verified, if it passes every check.
        var verifiedClient: VerifiedClient? {
            verification.verifiedClient
        }

        /// How a connection that the person approves in the dialog for this request is admitted.
        ///
        /// Connections that share a dialog share its request's key,
        /// so they have the same verified signature, or none.
        var admission: ClientAdmission {
            ClientAdmission(
                verifiedSignature: verifiedClient?.signature,
                credentialName: verifiedClient == nil ? record?.name : nil
            )
        }

        /// The key that identifies the client, or `nil` if nothing does.
        ///
        /// A verified signature identifies the client first, then a recognized credential.
        private var clientKey: String? {
            if let verifiedClient { return ClientRecord.id(for: verifiedClient.signature) }
            if let record { return "credential:\(record.id)" }
            return nil
        }

        /// The key for coalescing approval dialogs.
        ///
        /// Connections with the same verified signature, or else the same credential, share a dialog.
        /// Other connections each get their own,
        /// because nothing shows that they come from the same client.
        func approvalKey(connectionID: UUID) -> String {
            clientKey ?? "connection:\(connectionID.uuidString)"
        }

        /// The key for refusing requests for a while after a denial,
        /// or `nil` if nothing identifies the client.
        ///
        /// A client without a recognized credential or a verified signature gets no cooldown.
        /// Its claimed name can't key one:
        /// a client could change its name to evade a cooldown,
        /// or claim another client's name to lock that client out.
        /// The limits on open and waiting requests bound such clients instead.
        ///
        /// A login has a key of its own: iMCP sets its name, so no other client can use the key.
        var cooldownKey: String? {
            isLogin ? "command-line-login" : clientKey
        }

        // MARK: Dialog text
        //
        // The dialog follows the Human Interface Guidelines for alerts:
        // the title is the question, and each other line adds something the person needs.
        // Why a client failed the signature check goes to the log, not the dialog.

        /// The name for the log and for alerts after the dialog:
        /// the signing identifier of a verified client, or the name that the client reported.
        var displayName: String {
            verifiedClient?.signature.identifier ?? claimedName
        }

        /// The dialog's title.
        ///
        /// For a client that iMCP couldn't verify, the title leaves out the name that it reports,
        /// because any process can send any name.
        var title: String {
            if let verifiedClient {
                return "Allow “\(verifiedClient.signature.identifier)” to connect to iMCP?"
            }
            if isLogin {
                // iMCP gives the client this name itself. The name doesn't show who asked:
                // a program can send the login and then become the genuine `imcp` with `exec`,
                // so the signature check passes. See ``identityNote``.
                return "Allow “\(claimedName)” to connect to iMCP?"
            }
            return "Allow an unverified app to connect to iMCP?"
        }

        /// The line under the seal for a verified client:
        /// the publisher, or the team when the certificate names no organization.
        var verifiedPublisher: String? {
            guard let signature = verifiedClient?.signature else { return nil }
            return signature.publisher ?? "Team \(signature.team)"
        }

        /// What VoiceOver reads for the line under the seal, which names a team
        /// when the certificate names no organization.
        var verifiedPublisherAccessibilityLabel: String? {
            guard let signature = verifiedClient?.signature else { return nil }
            if let publisher = signature.publisher {
                return "Verified publisher: \(publisher)"
            }
            return "Verified team: \(signature.team)"
        }

        /// What iMCP knows about a client that it couldn't verify, in one sentence,
        /// or `nil` for a verified client.
        var identityNote: String? {
            guard verifiedClient == nil else { return nil }
            if isLogin {
                return """
                    iMCP can’t tell which program asked. \
                    Allow this only if you just ran “imcp auth login” and your terminal shows the same code.
                    """
            }
            if let record {
                return "It has the credential that iMCP created for “\(record.name)”."
            }
            if hasUnrecognizedCredential {
                return "It has a credential that iMCP didn’t create or has removed."
            }
            return "iMCP can’t verify the app that calls itself “\(claimedName)”."
        }

        /// Who else gets the access that the person gives a verified client, or `nil`.
        ///
        /// A command-line tool, such as Claude Code, runs the MCP servers that it's told to run,
        /// so trusting its signature trusts every app that can start it.
        /// An unsandboxed process can also hand an app's connection to another process,
        /// so trusting an app's signature trusts such processes too.
        var sharedAccessNote: String? {
            if isLogin { return "Other apps and scripts that run imcp get the same access." }
            guard let verifiedClient else { return nil }
            guard verifiedClient.isApplication else {
                return "Other apps that run it get the same access."
            }
            return "Software that runs as you outside App Sandbox can use its connection."
        }

        /// A sentence for a client with a name that an earlier version trusted, or `nil`.
        var legacyNameNote: String? {
            wasTrustedByName ? "iMCP no longer trusts clients by name." : nil
        }

        /// The label of the checkbox that trusts the client.
        var alwaysAllowLabel: String {
            verifiedClient != nil ? "Always allow this app" : "Always allow this client"
        }

        /// What the person must do after choosing the checkbox, or `nil` if nothing.
        ///
        /// iMCP issues a credential only for an unverified client without one that iMCP knows.
        var alwaysAllowNote: String? {
            guard verifiedClient == nil, record == nil, !isLogin else { return nil }
            return "iMCP gives you a credential to add to the client’s settings."
        }

        /// The names of the services that a client can use, for ``servicesNote(for:)``.
        ///
        /// Utilities has no switch in Settings, so it isn't among the services that are turned on there,
        /// but clients can still use its tool.
        static func serviceNames(turnedOn names: [String], includingUtilities: Bool) -> [String] {
            guard includingUtilities else { return names }
            let utilities = "Utilities"
            var names = names
            let index = names.firstIndex { $0.localizedStandardCompare(utilities) == .orderedDescending }
            names.insert(utilities, at: index ?? names.endIndex)
            return names
        }

        /// The sentence that names the services that the client can use.
        static func servicesNote(for serviceNames: [String]) -> String {
            guard !serviceNames.isEmpty else { return "No services are turned on." }
            // Keep the list in the language of the surrounding approval text.
            let formatter = ListFormatter()
            formatter.locale = Locale(identifier: "en_US")
            return "It can use \(formatter.string(from: serviceNames) ?? serviceNames.joined(separator: ", "))."
        }
    }

    enum Decision: Equatable {
        /// The credential or the signature is trusted, so the connection is approved without a dialog.
        case approve(ClientRecord)
        /// The person decides.
        case ask(Request)
    }

    /// Decides whether a connection needs approval.
    ///
    /// A trusted credential approves a connection first,
    /// then a verified signature that the person trusts.
    /// The claimed name never does, even if an earlier version trusted it.
    func evaluate(
        credential: String?,
        verification: ClientVerification = .unidentified,
        claimedName reportedName: String
    ) -> Decision {
        let claimedName = ClientName.sanitized(reportedName)
        let record = record(for: credential)
        if let record, record.isTrusted {
            return .approve(record)
        }
        if let client = verification.verifiedClient, let trusted = self.record(for: client.signature) {
            return .approve(trusted)
        }
        return .ask(
            Request(
                claimedName: claimedName,
                record: record,
                hasUnrecognizedCredential: credential != nil && record == nil,
                wasTrustedByName: legacyTrustedNames.contains(claimedName),
                verification: verification
            )
        )
    }

    /// The result of ``alwaysTrust(_:)``.
    struct Trust: Equatable {
        /// The record that now approves the client.
        var record: ClientRecord
        /// A new credential for the person to add to the client's settings, if iMCP issued one.
        var credential: String?
    }

    /// Records that the person approved `request` and chose to always trust the client.
    ///
    /// If the client passes the signature checks, iMCP trusts its signature.
    /// Otherwise, if the connection presented a credential that iMCP issued,
    /// that credential becomes trusted.
    /// Otherwise iMCP issues a trusted credential
    /// for the person to add to the client's settings.
    func alwaysTrust(_ request: Request) throws -> Trust {
        removeLegacyTrustedName(request.claimedName)
        if let client = request.verifiedClient {
            return Trust(record: try trust(client.signature, name: request.claimedName))
        }
        if let record = request.record {
            try trust(id: record.id)
            return Trust(record: records[record.id] ?? record)
        }
        let (credential, record) = try issue(name: request.claimedName, trusted: true)
        return Trust(record: record, credential: credential)
    }
}
