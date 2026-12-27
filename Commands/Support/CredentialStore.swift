import Foundation
import Security

/// Where `imcp auth login` keeps the command-line client's credential.
///
/// Tests use a fake, so that no test touches the login Keychain.
protocol CredentialStore {
    func load() throws -> String?
    func save(_ credential: String) throws
    func delete() throws
}

/// Keeps the credential in the file-based login Keychain,
/// whose access control lets only `imcp` read the item without asking.
struct KeychainCredentialStore: CredentialStore {
    struct Failure: Error, Equatable, LocalizedError {
        var status: OSStatus

        var errorDescription: String? {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            return "Keychain error \(status): \(reason)"
        }
    }

    /// The Keychain calls that change the item, so that a test can check their order without a Keychain.
    var add: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
    var remove: (CFDictionary) -> OSStatus = { SecItemDelete($0) }
    var copy: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = { SecItemCopyMatching($0, $1) }

    /// The item's service name.
    static let service = "\(LocalSocket.appBundleIdentifier).command-line"
    /// The item's account name.
    static let account = "imcp"

    /// The attributes that identify the item.
    ///
    /// Without `kSecUseDataProtectionKeychain`, the item goes to the login Keychain,
    /// which needs no provisioning profile.
    static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    func load() throws -> String? {
        var query = Self.query
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = copy(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    /// Saves the credential in a new item.
    ///
    /// Another program can make an item with these names first, with an access list that lets it read the item.
    /// An update keeps that list, so this deletes the item and never updates it.
    /// The Keychain gives a new item the default access list, which names only `imcp`.
    /// If another program adds an item in between, adding fails with `errSecDuplicateItem`.
    func save(_ credential: String) throws {
        let earlier = try? load()
        try delete()
        do {
            try addItem(credential)
        } catch {
            // The app keeps the earlier login when this one isn't saved.
            if let earlier { try? addItem(earlier) }
            throw error
        }
    }

    private func addItem(_ credential: String) throws {
        var item = Self.query
        item[kSecValueData] = Data(credential.utf8)
        item[kSecAttrLabel] = "iMCP Command Line"
        let status = add(item as CFDictionary)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func delete() throws {
        let status = remove(Self.query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// The credential that a command presents, and where it came from.
struct PresentedCredential: Equatable {
    enum Source: String, Encodable {
        case environment, keychain
    }

    var value: String
    var source: Source
}

extension CommandEnvironment {
    /// The credential in `IMCP_CLIENT_CREDENTIAL`, which takes the place of the Keychain item.
    var environmentCredential: String? {
        LocalSocketHello.fromEnvironment(variables).credential
    }

    /// Returns the credential that commands present, or `nil` if there is none.
    func presentedCredential() throws -> PresentedCredential? {
        if let environmentCredential {
            return PresentedCredential(value: environmentCredential, source: .environment)
        }
        return try storedCredential().map { PresentedCredential(value: $0, source: .keychain) }
    }

    /// Returns the credential that `imcp auth login` stored.
    func storedCredential() throws -> String? {
        do {
            return try credentials.load()
        } catch {
            throw CommandFailure(
                code: .failure,
                message: "Couldn't read the credential from your Keychain: \(error.localizedDescription)"
            )
        }
    }
}
