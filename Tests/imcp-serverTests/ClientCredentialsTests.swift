import Foundation
import XCTest

/// Tests for client credentials and the trust decisions based on them.
///
/// These tests use in-memory storage and a throwaway defaults suite,
/// so they don't touch the Keychain or the app's preferences.
@MainActor
final class ClientCredentialsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var storage: InMemoryClientRecordStorage!

    override func setUp() async throws {
        suiteName = "imcp-credential-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        storage = InMemoryClientRecordStorage()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeStore() -> ClientCredentialStore {
        ClientCredentialStore(storage: storage, defaults: defaults, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    // MARK: - Format

    func testGeneratedCredentialsAreDistinctAndWellFormed() {
        let first = ClientCredential.generate()
        let second = ClientCredential.generate()
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasPrefix("imcp_"))
        XCTAssertEqual(first.count, "imcp_".count + 43)

        let identifier = ClientCredential.identifier(for: first)
        XCTAssertEqual(identifier?.count, 64)
        XCTAssertEqual(identifier, ClientCredential.identifier(for: first))
        XCTAssertNotEqual(identifier, ClientCredential.identifier(for: second))
    }

    func testIdentifierRejectsMalformedCredentials() {
        let valid = ClientCredential.generate()
        let malformed: [String] = [
            "",
            "imcp_",
            "imcp_short",
            "IMCP_" + String(valid.dropFirst(5)),
            String(valid.dropLast()),
            valid + "A",
            String(valid.dropLast()) + "!",
            String(valid.dropLast()) + "=",
        ]
        for credential in malformed {
            XCTAssertNil(ClientCredential.identifier(for: credential), credential)
        }
    }

    func testHelloReadsCredentialFromEnvironment() {
        XCTAssertNil(LocalSocketHello.fromEnvironment([:]).credential)
        XCTAssertNil(LocalSocketHello.fromEnvironment(["IMCP_CLIENT_CREDENTIAL": " \n"]).credential)
        XCTAssertEqual(
            LocalSocketHello.fromEnvironment(["IMCP_CLIENT_CREDENTIAL": " imcp_abc\n"]).credential,
            "imcp_abc"
        )
    }

    func testHelloWithCredentialRoundTrips() throws {
        let hello = LocalSocketHello(credential: ClientCredential.generate())
        let data = try hello.encoded()
        XCTAssertEqual(try LocalSocketHello.decode(data.dropLast()), hello)
        XCTAssertLessThanOrEqual(data.count - 1, LocalSocketHello.maximumLength)
    }

    // MARK: - Names

    func testReportedNamesAreSanitizedForDisplay() {
        XCTAssertEqual(ClientName.sanitized("Claude Desktop"), "Claude Desktop")
        XCTAssertEqual(ClientName.sanitized(" Claude\n\nDesktop\t"), "Claude Desktop")
        XCTAssertEqual(ClientName.sanitized("Claude\u{202E}potkseD"), "Claude potkseD")
        XCTAssertEqual(ClientName.sanitized("Zero\u{200B}Width"), "Zero Width")
        XCTAssertEqual(ClientName.sanitized("\u{0007}\n "), ClientName.unnamed)

        let long = ClientName.sanitized(String(repeating: "a", count: 500))
        XCTAssertEqual(long.count, ClientName.maximumLength)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testEvaluateShowsSanitizedName() {
        let store = makeStore()
        guard case .ask(let request) = store.evaluate(credential: nil, claimedName: "Evil\nThis client uses") else {
            return XCTFail("A connection without a credential must ask")
        }
        XCTAssertEqual(request.claimedName, "Evil This client uses")
    }

    // MARK: - Issuing and checking

    func testTrustedCredentialApprovesWithoutDialog() throws {
        let store = makeStore()
        let (credential, record) = try store.issue(name: "Claude Desktop", trusted: true)

        XCTAssertEqual(store.evaluate(credential: credential, claimedName: "Anything"), .approve(record))
        XCTAssertEqual(store.trustedRecords, [record])
    }

    func testStorageKeepsOnlyTheCredentialHash() throws {
        let store = makeStore()
        let (credential, record) = try store.issue(name: "Client", trusted: true)

        XCTAssertEqual(Array(storage.records.values), [record])
        let stored = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        XCTAssertFalse(stored.contains(String(credential.dropFirst(5))))
        XCTAssertEqual(record.id, ClientCredential.identifier(for: credential))
    }

    func testNameOfTrustedClientDoesNotApprove() throws {
        let store = makeStore()
        _ = try store.issue(name: "Claude Desktop", trusted: true)

        guard case .ask(let request) = store.evaluate(credential: nil, claimedName: "Claude Desktop") else {
            return XCTFail("A claimed name must not approve a connection")
        }
        XCTAssertNil(request.record)
        XCTAssertFalse(request.hasUnrecognizedCredential)
    }

    func testUnknownAndRevokedCredentialsAsk() throws {
        let store = makeStore()
        let (credential, record) = try store.issue(name: "Client", trusted: true)

        guard case .ask(let unknown) = store.evaluate(credential: ClientCredential.generate(), claimedName: "Client")
        else { return XCTFail("An unknown credential must ask") }
        XCTAssertTrue(unknown.hasUnrecognizedCredential)

        guard case .ask(let malformed) = store.evaluate(credential: "not a credential", claimedName: "Client")
        else { return XCTFail("A malformed credential must ask") }
        XCTAssertTrue(malformed.hasUnrecognizedCredential)

        try store.revoke(id: record.id)
        guard case .ask(let revoked) = store.evaluate(credential: credential, claimedName: "Client") else {
            return XCTFail("A revoked credential must ask")
        }
        XCTAssertTrue(revoked.hasUnrecognizedCredential)
        XCTAssertTrue(storage.records.isEmpty)
    }

    func testRecordsPersistAcrossStores() throws {
        let (credential, record) = try makeStore().issue(name: "Client", trusted: true)
        XCTAssertEqual(makeStore().evaluate(credential: credential, claimedName: "Client"), .approve(record))
    }

    func testFailedSaveIssuesNothing() {
        struct Failure: Error {}
        let store = makeStore()
        storage.error = Failure()

        XCTAssertThrowsError(try store.issue(name: "Client", trusted: true))
        XCTAssertTrue(store.records.isEmpty)
    }

    // MARK: - Always trust

    func testAlwaysTrustWithoutCredentialIssuesOne() throws {
        let store = makeStore()
        guard case .ask(let request) = store.evaluate(credential: nil, claimedName: "Cursor") else {
            return XCTFail("A connection without a credential must ask")
        }

        let credential = try XCTUnwrap(try store.alwaysTrust(request).credential)
        guard case .approve(let record) = store.evaluate(credential: credential, claimedName: "Cursor") else {
            return XCTFail("The issued credential must approve")
        }
        XCTAssertEqual(record.name, "Cursor")

        // The approval applies to the credential, not to the name.
        guard case .ask = store.evaluate(credential: nil, claimedName: "Cursor") else {
            return XCTFail("Another connection with the same name must ask")
        }
    }

    func testUntrustedCredentialIsTrustedOnlyAfterApproval() throws {
        let store = makeStore()
        let credential = try store.issue(name: "Claude Desktop", trusted: false).credential

        guard case .ask(let request) = store.evaluate(credential: credential, claimedName: "Claude") else {
            return XCTFail("An untrusted credential must ask until it's approved")
        }
        XCTAssertEqual(request.record?.name, "Claude Desktop")
        XCTAssertTrue(store.trustedRecords.isEmpty)

        XCTAssertNil(try store.alwaysTrust(request).credential)
        guard case .approve(let record) = store.evaluate(credential: credential, claimedName: "Claude") else {
            return XCTFail("An approved credential must approve")
        }
        XCTAssertEqual(record.name, "Claude Desktop")
        XCTAssertEqual(store.records.count, 1)
    }

    func testApprovalKeyFollowsCredentialNotName() throws {
        let store = makeStore()
        let credential = try store.issue(name: "Client", trusted: false).credential
        let first = UUID()
        let second = UUID()

        guard case .ask(let withCredential) = store.evaluate(credential: credential, claimedName: "Client"),
            case .ask(let withoutCredential) = store.evaluate(credential: nil, claimedName: "Client")
        else { return XCTFail("Both connections must ask") }

        XCTAssertEqual(
            withCredential.approvalKey(connectionID: first),
            withCredential.approvalKey(connectionID: second)
        )
        XCTAssertNotEqual(
            withoutCredential.approvalKey(connectionID: first),
            withoutCredential.approvalKey(connectionID: second)
        )
    }

    func testCooldownKeyFollowsCredentialAndIgnoresName() throws {
        let store = makeStore()
        let credential = try store.issue(name: "Client", trusted: false).credential

        guard case .ask(let withCredential) = store.evaluate(credential: credential, claimedName: "Client"),
            case .ask(let renamed) = store.evaluate(credential: credential, claimedName: "Other Name"),
            case .ask(let withoutCredential) = store.evaluate(credential: nil, claimedName: "Client"),
            case .ask(let withUnknownCredential) = store.evaluate(
                credential: ClientCredential.generate(),
                claimedName: "Client"
            )
        else { return XCTFail("Every connection must ask") }

        XCTAssertNotNil(withCredential.cooldownKey)
        XCTAssertEqual(withCredential.cooldownKey, renamed.cooldownKey)
        // A name or an unrecognized credential can be changed freely, so it keys no cooldown.
        XCTAssertNil(withoutCredential.cooldownKey)
        XCTAssertNil(withUnknownCredential.cooldownKey)
    }

    func testIdentityNoteSaysWhenClientPresentsNoCredential() throws {
        defaults.set(try JSONEncoder().encode(Set(["Claude"])), forKey: "trustedClients")
        let store = makeStore()

        guard case .ask(let unnamed) = store.evaluate(credential: nil, claimedName: "Client"),
            case .ask(let formerlyTrusted) = store.evaluate(credential: nil, claimedName: "Claude"),
            case .ask(let unknown) = store.evaluate(credential: ClientCredential.generate(), claimedName: "Client")
        else { return XCTFail("Every connection must ask") }

        XCTAssertEqual(unnamed.title, "Allow an unverified app to connect to iMCP?")
        XCTAssertEqual(unnamed.identityNote, "iMCP can’t verify the app that calls itself “Client”.")
        XCTAssertNil(unnamed.legacyNameNote)
        XCTAssertEqual(formerlyTrusted.identityNote, "iMCP can’t verify the app that calls itself “Claude”.")
        XCTAssertEqual(formerlyTrusted.legacyNameNote, "iMCP no longer trusts clients by name.")
        XCTAssertEqual(unknown.identityNote, "It has a credential that iMCP didn’t create or has removed.")
        XCTAssertEqual(unknown.alwaysAllowLabel, "Always allow this client")
        XCTAssertEqual(unknown.alwaysAllowNote, "iMCP gives you a credential to add to the client’s settings.")
    }

    func testDialogTextForKnownCredential() throws {
        let store = makeStore()
        let credential = try store.issue(name: "Claude Desktop", trusted: false).credential
        guard case .ask(let request) = store.evaluate(credential: credential, claimedName: "Claude") else {
            return XCTFail("An untrusted credential must ask")
        }

        XCTAssertEqual(request.title, "Allow an unverified app to connect to iMCP?")
        XCTAssertEqual(request.identityNote, "It has the credential that iMCP created for “Claude Desktop”.")
        XCTAssertEqual(request.alwaysAllowLabel, "Always allow this client")
        // Trusting the client trusts the credential that it already has, so there's nothing to add.
        XCTAssertNil(request.alwaysAllowNote)
        XCTAssertNil(request.sharedAccessNote)
    }

    func testServicesNote() {
        XCTAssertEqual(
            ClientCredentialStore.Request.servicesNote(for: ["Calendar", "Contacts", "Reminders"]),
            "It can use Calendar, Contacts, and Reminders."
        )
        XCTAssertEqual(ClientCredentialStore.Request.servicesNote(for: ["Calendar"]), "It can use Calendar.")
        XCTAssertEqual(ClientCredentialStore.Request.servicesNote(for: []), "No services are turned on.")
    }

    /// Utilities has no switch in Settings, but its tool is available while its binding is on.
    func testServicesNoteIncludesUtilities() {
        typealias Request = ClientCredentialStore.Request
        func note(_ services: [String], utilities: Bool) -> String {
            Request.servicesNote(for: Request.serviceNames(turnedOn: services, includingUtilities: utilities))
        }
        XCTAssertEqual(note([], utilities: true), "It can use Utilities.")
        XCTAssertEqual(note([], utilities: false), "No services are turned on.")
        XCTAssertEqual(note(["Calendar", "Weather"], utilities: true), "It can use Calendar, Utilities, and Weather.")
        XCTAssertEqual(note(["Calendar"], utilities: false), "It can use Calendar.")
    }

    func testLegacyNameNoteForVerifiedAndUnverifiedClients() throws {
        defaults.set(try JSONEncoder().encode(Set(["claude"])), forKey: "trustedClients")
        let store = makeStore()

        guard
            case .ask(let verified) = store.evaluate(
                credential: nil,
                verification: Self.verified(),
                claimedName: "claude"
            ),
            case .ask(let unverified) = store.evaluate(credential: nil, claimedName: "claude")
        else { return XCTFail("Every connection must ask") }

        for request in [verified, unverified] {
            XCTAssertEqual(request.legacyNameNote, "iMCP no longer trusts clients by name.")
        }
        XCTAssertNil(verified.identityNote)
    }

    // MARK: - Trust by signature

    nonisolated private static let claudeCode = ClientSignature(
        identifier: "com.anthropic.claude-code",
        team: "Q6L2SF6YDW",
        publisher: "Anthropic PBC"
    )

    private static func verified(
        _ signature: ClientSignature = claudeCode,
        isApplication: Bool = false
    ) -> ClientVerification {
        .verified(VerifiedClient(signature: signature, launcherIdentifier: nil, isApplication: isApplication))
    }

    func testAlwaysTrustStoresVerifiedSignatureWithoutCredential() throws {
        let store = makeStore()
        guard
            case .ask(let request) = store.evaluate(
                credential: nil,
                verification: Self.verified(),
                claimedName: "claude"
            )
        else { return XCTFail("An untrusted signature must ask") }

        let trust = try store.alwaysTrust(request)
        XCTAssertNil(trust.credential)
        XCTAssertEqual(trust.record.signature, Self.claudeCode)
        XCTAssertEqual(trust.record.name, "claude")
        XCTAssertEqual(trust.record.id, "signature:Q6L2SF6YDW:com.anthropic.claude-code")
        XCTAssertEqual(Array(storage.records.values), [trust.record])

        XCTAssertEqual(
            store.evaluate(credential: nil, verification: Self.verified(), claimedName: "Other"),
            .approve(trust.record)
        )
        XCTAssertEqual(store.trustedRecords, [trust.record])
        XCTAssertEqual(
            makeStore().evaluate(credential: nil, verification: Self.verified(), claimedName: "Other"),
            .approve(trust.record)
        )
    }

    func testTrustedSignatureApprovesAfterUpdate() throws {
        let store = makeStore()
        let record = try store.trust(Self.claudeCode, name: "claude")

        // An update can change the publisher's name; the identifier and the team stay.
        var updated = Self.claudeCode
        updated.publisher = "Anthropic, PBC"
        XCTAssertEqual(
            store.evaluate(credential: nil, verification: Self.verified(updated), claimedName: "x"),
            .approve(record)
        )
    }

    func testSignatureApprovesOnlyItsIdentifierAndTeam() throws {
        let store = makeStore()
        _ = try store.trust(Self.claudeCode, name: "claude")

        var otherTeam = Self.claudeCode
        otherTeam.team = "ABCDE12345"
        var otherIdentifier = Self.claudeCode
        otherIdentifier.identifier = "com.anthropic.claudefordesktop"
        for verification in [
            Self.verified(otherTeam), Self.verified(otherIdentifier), .failed(.notHardened), .unidentified,
        ] {
            guard case .ask = store.evaluate(credential: nil, verification: verification, claimedName: "claude") else {
                return XCTFail("\(verification) must ask")
            }
        }
    }

    func testUnverifiedClientKeepsCredentialFlow() throws {
        let store = makeStore()
        guard
            case .ask(let request) = store.evaluate(
                credential: nil,
                verification: .failed(.electronFuses),
                claimedName: "Code"
            )
        else { return XCTFail("A client that fails the checks must ask") }

        // The reason for the failure goes to the log; the dialog says only that the app is unverified.
        XCTAssertEqual(request.title, "Allow an unverified app to connect to iMCP?")
        XCTAssertEqual(request.identityNote, "iMCP can’t verify the app that calls itself “Code”.")
        XCTAssertNil(request.verifiedClient)
        XCTAssertNotNil(try store.alwaysTrust(request).credential)
    }

    func testTrustedCredentialAndTrustedSignatureTogether() throws {
        let store = makeStore()
        let (credential, credentialRecord) = try store.issue(name: "Claude Desktop", trusted: true)
        let signatureRecord = try store.trust(Self.claudeCode, name: "claude")

        // The credential decides first.
        XCTAssertEqual(
            store.evaluate(credential: credential, verification: Self.verified(), claimedName: "claude"),
            .approve(credentialRecord)
        )
        // An unknown credential doesn't stop a trusted signature.
        XCTAssertEqual(
            store.evaluate(
                credential: ClientCredential.generate(),
                verification: Self.verified(),
                claimedName: "claude"
            ),
            .approve(signatureRecord)
        )
        XCTAssertEqual(Set(store.trustedRecords.map(\.id)), [credentialRecord.id, signatureRecord.id])

        try store.revoke(id: credentialRecord.id)
        XCTAssertEqual(
            store.evaluate(credential: credential, verification: Self.verified(), claimedName: "claude"),
            .approve(signatureRecord)
        )
        try store.revoke(id: signatureRecord.id)
        guard case .ask = store.evaluate(credential: credential, verification: Self.verified(), claimedName: "claude")
        else { return XCTFail("Both records are removed") }
    }

    func testVerifiedSignatureWithUntrustedSettingsCredentialTrustsSignature() throws {
        var current = Date(timeIntervalSince1970: 1_800_000_000)
        let store = ClientCredentialStore(storage: storage, defaults: defaults, now: { current })
        let credential = try store.issue(name: "Claude Desktop", trusted: false).credential
        guard
            case .ask(let request) = store.evaluate(
                credential: credential,
                verification: Self.verified(),
                claimedName: "Claude"
            )
        else { return XCTFail("An untrusted credential must ask") }

        let trust = try store.alwaysTrust(request)
        XCTAssertNil(trust.credential)
        XCTAssertNotNil(trust.record.signature)
        let credentialRecord = try XCTUnwrap(store.record(for: credential))
        XCTAssertFalse(credentialRecord.isTrusted)

        // The same calls that `ServerController` makes while the connection waits,
        // after "Always allow this app", and on a tool call.
        var sessions = CredentialSessions()
        let connection = UUID()
        sessions.add(connection, credentialID: credentialRecord.id)
        sessions.approve(connection, recordID: trust.record.id)
        current = current.addingTimeInterval(5)
        let approvedID = try XCTUnwrap(sessions.approvedRecordID(for: connection))
        XCTAssertTrue(store.recordUse(id: approvedID))

        XCTAssertEqual(approvedID, trust.record.id)
        XCTAssertEqual(sessions.connections, [credentialRecord.id: [connection], trust.record.id: [connection]])
        XCTAssertEqual(store.records[trust.record.id]?.lastUsedAt, current)
        XCTAssertNil(store.records[credentialRecord.id]?.lastUsedAt)
    }

    func testRemovingSignatureReturnsItsConnectionsToClose() throws {
        // The same calls that `ServerController` makes when it approves and then removes a client.
        let store = makeStore()
        let record = try store.trust(Self.claudeCode, name: "claude")
        let credentialRecord = try store.issue(name: "Other", trusted: true).record
        var sessions = CredentialSessions()
        let connection = UUID()
        let other = UUID()
        sessions.add(connection, credentialID: record.id)
        sessions.add(other, credentialID: credentialRecord.id)

        let removal = store.remove(id: record.id, sessions: &sessions)
        XCTAssertEqual(removal.connections, [connection])
        XCTAssertNil(removal.error)
        XCTAssertEqual(sessions.connections, [credentialRecord.id: [other]])
        XCTAssertNil(store.records[record.id])
        guard case .ask = store.evaluate(credential: nil, verification: Self.verified(), claimedName: "claude") else {
            return XCTFail("A removed signature must ask")
        }
    }

    func testFailedRemovalStillReturnsConnectionsToClose() throws {
        struct Failure: Error {}
        let store = makeStore()
        let record = try store.trust(Self.claudeCode, name: "claude")
        var sessions = CredentialSessions()
        let connection = UUID()
        sessions.add(connection, credentialID: record.id)
        storage.error = Failure()

        let removal = store.remove(id: record.id, sessions: &sessions)
        XCTAssertEqual(removal.connections, [connection])
        XCTAssertNotNil(removal.error)
    }

    func testRemovingAllReturnsEveryConnectionToClose() throws {
        let store = makeStore()
        let signature = try store.trust(Self.claudeCode, name: "claude")
        let credential = try store.issue(name: "Other", trusted: true).record
        var sessions = CredentialSessions()
        let first = UUID()
        let second = UUID()
        sessions.add(first, credentialID: signature.id)
        sessions.add(second, credentialID: credential.id)

        let removal = store.removeAll(sessions: &sessions)
        XCTAssertEqual(removal.connections, [first, second])
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(sessions.connections.isEmpty)
    }

    func testSignatureKeysCoalescingAndCooldown() {
        let store = makeStore()
        guard case .ask(let first) = store.evaluate(credential: nil, verification: Self.verified(), claimedName: "a"),
            case .ask(let renamed) = store.evaluate(credential: nil, verification: Self.verified(), claimedName: "b"),
            case .ask(let failed) = store.evaluate(
                credential: nil,
                verification: .failed(.notHardened),
                claimedName: "a"
            )
        else { return XCTFail("Every connection must ask") }

        XCTAssertEqual(first.approvalKey(connectionID: UUID()), renamed.approvalKey(connectionID: UUID()))
        XCTAssertEqual(first.cooldownKey, "signature:Q6L2SF6YDW:com.anthropic.claude-code")
        XCTAssertEqual(first.cooldownKey, renamed.cooldownKey)
        XCTAssertNil(failed.cooldownKey)
    }

    func testDialogNotesForVerifiedClients() {
        let store = makeStore()
        guard
            case .ask(let tool) = store.evaluate(credential: nil, verification: Self.verified(), claimedName: "claude"),
            case .ask(let app) = store.evaluate(
                credential: nil,
                verification: Self.verified(isApplication: true),
                claimedName: "Claude"
            )
        else { return XCTFail("Every connection must ask") }

        XCTAssertEqual(tool.title, "Allow “com.anthropic.claude-code” to connect to iMCP?")
        XCTAssertEqual(tool.verifiedPublisher, "Anthropic PBC")
        XCTAssertNil(tool.identityNote)
        XCTAssertEqual(tool.sharedAccessNote, "Other apps that run it get the same access.")
        XCTAssertEqual(tool.alwaysAllowLabel, "Always allow this app")
        XCTAssertNil(tool.alwaysAllowNote)
        XCTAssertEqual(app.sharedAccessNote, "Software that runs as you outside App Sandbox can use its connection.")

        // A certificate without an organization shows the team.
        guard
            case .ask(let teamOnly) = store.evaluate(
                credential: nil,
                verification: Self.verified(ClientSignature(identifier: "com.example.app", team: "ABCDE12345")),
                claimedName: "x"
            )
        else { return XCTFail("An untrusted signature must ask") }
        XCTAssertEqual(teamOnly.verifiedPublisher, "Team ABCDE12345")
        XCTAssertEqual(teamOnly.verifiedPublisherAccessibilityLabel, "Verified team: ABCDE12345")
        XCTAssertEqual(tool.verifiedPublisherAccessibilityLabel, "Verified publisher: Anthropic PBC")
    }

    func testSignatureRecordShowsSigningIdentifierNotReportedName() throws {
        let store = makeStore()
        guard
            case .ask(let request) = store.evaluate(
                credential: nil,
                verification: Self.verified(),
                claimedName: "Totally Not Claude"
            )
        else { return XCTFail("An untrusted signature must ask") }
        XCTAssertEqual(request.displayName, "com.anthropic.claude-code")

        let record = try store.alwaysTrust(request).record
        XCTAssertEqual(record.displayName, "com.anthropic.claude-code")
        // A later connection's notification names what the person approved.
        guard
            case .approve(let approved) = store.evaluate(
                credential: nil,
                verification: Self.verified(),
                claimedName: "Something Else"
            )
        else { return XCTFail("A trusted signature must approve") }
        XCTAssertEqual(approved.displayName, "com.anthropic.claude-code")

        // A credential keeps its stored name, and an unverified request its reported one.
        let credential = try store.issue(name: "Cursor", trusted: true).record
        XCTAssertEqual(credential.displayName, "Cursor")
        guard case .ask(let unverified) = store.evaluate(credential: nil, claimedName: "node-test") else {
            return XCTFail("An unverified client must ask")
        }
        XCTAssertEqual(unverified.displayName, "node-test")
        XCTAssertEqual(store.trustedRecords.map(\.displayName), ["com.anthropic.claude-code", "Cursor"])
    }

    func testTrustedRecordsAreInFinderOrderThenByIdentifier() throws {
        let store = makeStore()
        // Several records with the same name, so that a dictionary's order is unlikely to match by chance.
        let sameName = try (0 ..< 4).map { _ in try store.issue(name: "Client 10", trusted: true).record }
        _ = try store.issue(name: "Client 2", trusted: true)

        // A new store reads the records in the storage's order, which is a dictionary's.
        let reloaded = makeStore()
        XCTAssertEqual(
            reloaded.trustedRecords.map(\.displayName),
            ["Client 2"] + Array(repeating: "Client 10", count: 4)
        )
        XCTAssertEqual(reloaded.trustedRecords.dropFirst().map(\.id), sameName.map(\.id).sorted())
    }

    func testSignatureRecordFromEarlierBuildShowsSigningIdentifier() throws {
        // A record that this branch stored before the display name existed, with the reported name.
        let data = Data(
            #"{"id":"signature:Q6L2SF6YDW:com.anthropic.claude-code","isTrusted":true,"issuedAt":0,"name":"claude","signature":{"identifier":"com.anthropic.claude-code","publisher":"Anthropic PBC","team":"Q6L2SF6YDW"}}"#
                .utf8
        )
        let record = try JSONDecoder().decode(ClientRecord.self, from: data)
        XCTAssertEqual(record.name, "claude")
        XCTAssertEqual(record.displayName, "com.anthropic.claude-code")
    }

    func testRecordsFromEarlierVersionsDecodeWithoutSignature() throws {
        let data = Data(#"{"id":"abc","isTrusted":true,"issuedAt":0,"name":"Client"}"#.utf8)
        let record = try JSONDecoder().decode(ClientRecord.self, from: data)
        XCTAssertNil(record.signature)
        XCTAssertEqual(record.name, "Client")
    }

    // MARK: - Name in tool calls

    /// A tool call's confirmation or picker names a verified client by the identifier
    /// that the approval dialog showed, not by the name that the client reports.
    func testVerifiedConnectionShowsSigningIdentifierInToolCalls() throws {
        let store = makeStore()
        guard
            case .ask(let request) = store.evaluate(
                credential: nil,
                verification: Self.verified(),
                claimedName: "Claude"
            )
        else { return XCTFail("An untrusted signature must ask") }
        XCTAssertEqual(
            request.admission.toolCallClient(reportedName: "Messages", claimedName: nil),
            ToolCallClient(name: "com.anthropic.claude-code", isVerified: true, team: "Q6L2SF6YDW")
        )

        _ = try store.alwaysTrust(request)
        guard
            case .approve(let record) = store.evaluate(
                credential: nil,
                verification: Self.verified(),
                claimedName: "Messages"
            )
        else { return XCTFail("A trusted signature must approve") }
        XCTAssertEqual(
            record.admission.toolCallClient(reportedName: "Messages", claimedName: nil),
            ToolCallClient(
                name: "com.anthropic.claude-code",
                isVerified: true,
                team: "Q6L2SF6YDW",
                trustedRecordID: record.id
            )
        )
        XCTAssertEqual(
            record.admission.toolCallClient(reportedName: nil, claimedName: nil),
            ToolCallClient(
                name: "com.anthropic.claude-code",
                isVerified: true,
                team: "Q6L2SF6YDW",
                trustedRecordID: record.id
            )
        )
    }

    /// A connection that the dialog for an unverified client admitted, without a credential that iMCP issued,
    /// shows the name that the client reports.
    func testUnverifiedConnectionShowsReportedNameInToolCalls() throws {
        let store = makeStore()
        for verification in [ClientVerification.failed(.notHardened), .unidentified] {
            guard
                case .ask(let request) = store.evaluate(
                    credential: nil,
                    verification: verification,
                    claimedName: "Claude"
                )
            else { return XCTFail("An unverified client must ask") }
            XCTAssertEqual(
                request.admission.toolCallClient(reportedName: "Claude", claimedName: nil),
                ToolCallClient(name: "Claude", isVerified: false)
            )
            XCTAssertEqual(
                request.admission.toolCallClient(reportedName: nil, claimedName: nil),
                ToolCallClient(name: nil, isVerified: false)
            )
        }
    }

    /// Tool calls name a client with a credential as the "Client Connected" notification does,
    /// by the name in the credential's record, which the client can't change.
    func testConnectionWithACredentialShowsItsStoredNameInToolCalls() throws {
        let store = makeStore()
        let stored = ToolCallClient(name: "Claude Desktop", isVerified: false)

        // The dialog for an untrusted credential names its record, and so do tool calls after it.
        let untrusted = try store.issue(name: "Claude Desktop", trusted: false).credential
        guard case .ask(let request) = store.evaluate(credential: untrusted, claimedName: "Messages")
        else { return XCTFail("An untrusted credential must ask") }
        XCTAssertEqual(request.admission.toolCallClient(reportedName: "Messages", claimedName: nil), stored)

        // A trusted credential decides before a verified signature.
        let credential = try store.issue(name: "Claude Desktop", trusted: true).credential
        for verification in [ClientVerification.unidentified, Self.verified()] {
            guard
                case .approve(let record) = store.evaluate(
                    credential: credential,
                    verification: verification,
                    claimedName: "Messages"
                )
            else { return XCTFail("A trusted credential must approve") }
            XCTAssertEqual(record.displayName, "Claude Desktop")
            XCTAssertEqual(
                record.admission.toolCallClient(reportedName: "Messages", claimedName: nil),
                ToolCallClient(name: "Claude Desktop", isVerified: false, trustedRecordID: record.id)
            )
        }
    }

    /// The log's public text names a verified client and its team,
    /// and nothing that an unverified client says about itself.
    func testLogLabelLeavesOutTheNamesOfAnUnverifiedClient() {
        XCTAssertEqual(
            ClientAdmission(verifiedSignature: Self.claudeCode)
                .toolCallClient(reportedName: "Alice", claimedName: "alice@example.com").logLabel,
            "com.anthropic.claude-code (team Q6L2SF6YDW)"
        )

        let client = ClientAdmission(verifiedSignature: nil)
            .toolCallClient(reportedName: "alice@example.com", claimedName: "inventory-script")
        XCTAssertEqual(client.name, "alice@example.com")
        XCTAssertEqual(client.logLabel, "(not verified)")
        XCTAssertEqual(client.privateLogName, "inventory-script")
    }

    func testPrivateLogNameIsShortAndOnOneLine() {
        func privateLogName(_ claimedName: String?) -> String {
            ClientAdmission(verifiedSignature: nil)
                .toolCallClient(reportedName: nil, claimedName: claimedName).privateLogName
        }
        XCTAssertEqual(privateLogName("Claude\nTool call received"), "Claude Tool call received")
        XCTAssertEqual(privateLogName(nil), ClientName.unnamed)
        // One character can hold any number of combining marks.
        let padded = "Claude" + String(repeating: "\u{FE0F}", count: 500)
        XCTAssertEqual(privateLogName(padded).unicodeScalars.count, ClientName.maximumLength)
        // Only a name that is cut before it's sanitized loses the text after the spaces.
        let spaces = String(repeating: " ", count: ClientName.maximumLength)
        XCTAssertEqual(privateLogName(spaces + "Claude"), ClientName.unnamed)
    }

    // MARK: - Sessions

    func testRevokingCredentialReturnsItsConnections() {
        var sessions = CredentialSessions()
        let first = UUID()
        let second = UUID()
        let other = UUID()
        sessions.add(first, credentialID: "a")
        sessions.add(second, credentialID: "a")
        sessions.add(other, credentialID: "b")

        XCTAssertEqual(sessions.revoke(credentialID: "a"), [first, second])
        XCTAssertEqual(sessions.revoke(credentialID: "a"), [])
        XCTAssertEqual(sessions.connections, ["b": [other]])
    }

    func testClosedConnectionsAreForgotten() {
        var sessions = CredentialSessions()
        let closed = UUID()
        let open = UUID()
        sessions.add(closed, credentialID: "a")
        sessions.add(open, credentialID: "b")

        sessions.remove(closed)

        XCTAssertEqual(sessions.connections, ["b": [open]])
        XCTAssertEqual(sessions.revoke(credentialID: "a"), [])
    }

    func testRevokingAllReturnsEveryConnection() {
        var sessions = CredentialSessions()
        let first = UUID()
        let second = UUID()
        sessions.add(first, credentialID: "a")
        sessions.add(second, credentialID: "b")

        XCTAssertEqual(sessions.revokeAll(), [first, second])
        XCTAssertTrue(sessions.connections.isEmpty)
    }

    // MARK: - Trust by name from earlier versions

    func testNameTrustedByEarlierVersionMustReenroll() throws {
        defaults.set(try JSONEncoder().encode(Set(["Claude", "Cursor"])), forKey: "trustedClients")
        let store = makeStore()
        XCTAssertEqual(store.legacyTrustedNames, ["Claude", "Cursor"])

        guard case .ask(let request) = store.evaluate(credential: nil, claimedName: "Claude") else {
            return XCTFail("A name trusted by an earlier version must not approve")
        }
        XCTAssertTrue(request.wasTrustedByName)

        let credential = try XCTUnwrap(try store.alwaysTrust(request).credential)
        XCTAssertEqual(store.legacyTrustedNames, ["Cursor"])
        guard case .approve = store.evaluate(credential: credential, claimedName: "Claude") else {
            return XCTFail("The re-enrolled client's credential must approve")
        }

        store.removeLegacyTrustedName("Cursor")
        XCTAssertEqual(store.legacyTrustedNames, [])
        XCTAssertNil(defaults.object(forKey: "trustedClients"))
    }

    func testRevokeAllRemovesCredentialsAndNames() throws {
        defaults.set(try JSONEncoder().encode(Set(["Claude"])), forKey: "trustedClients")
        let store = makeStore()
        let (credential, _) = try store.issue(name: "Client", trusted: true)

        try store.revokeAll()

        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(storage.records.isEmpty)
        XCTAssertEqual(store.legacyTrustedNames, [])
        guard case .ask = store.evaluate(credential: credential, claimedName: "Client") else {
            return XCTFail("A revoked credential must ask")
        }
    }

    func testRecordUseUpdatesLastUsedAndThrottlesPersistence() throws {
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        var current = epoch
        let store = ClientCredentialStore(storage: storage, defaults: defaults, now: { current })
        let (_, record) = try store.issue(name: "Claude Code", trusted: true)
        XCTAssertNil(record.lastUsedAt)

        XCTAssertTrue(store.recordUse(id: record.id))
        XCTAssertEqual(store.records[record.id]?.lastUsedAt, epoch)
        XCTAssertEqual(storage.records[record.id]?.lastUsedAt, epoch)

        // Within the throttle interval, memory updates immediately without rewriting storage.
        current = epoch.addingTimeInterval(30)
        XCTAssertTrue(store.recordUse(id: record.id))
        XCTAssertEqual(store.records[record.id]?.lastUsedAt, epoch.addingTimeInterval(30))
        XCTAssertEqual(storage.records[record.id]?.lastUsedAt, epoch)

        // After the throttle interval, storage receives the new timestamp.
        current = epoch.addingTimeInterval(ClientCredentialStore.lastUsedSaveInterval)
        XCTAssertTrue(store.recordUse(id: record.id))
        XCTAssertEqual(store.records[record.id]?.lastUsedAt, current)
        XCTAssertEqual(storage.records[record.id]?.lastUsedAt, current)

        // Untrusted and unknown records are ignored.
        let (_, untrusted) = try store.issue(name: "Pending", trusted: false)
        XCTAssertFalse(store.recordUse(id: untrusted.id))
        XCTAssertFalse(store.recordUse(id: "missing"))
    }

    func testRecordUseDoesNotRestoreRecordRemovedByAnotherStore() throws {
        let first = makeStore()
        let (credential, record) = try first.issue(name: "Claude Code", trusted: true)
        let second = makeStore()
        try second.revoke(id: record.id)

        first.recordUse(id: record.id)

        XCTAssertNil(storage.records[record.id])
        XCTAssertNil(makeStore().record(for: credential))
    }

    func testRecordUseKeepsNameChangedByAnotherStore() throws {
        var current = Date(timeIntervalSince1970: 1_800_000_000)
        let first = ClientCredentialStore(storage: storage, defaults: defaults, now: { current })
        let record = try first.trust(Self.claudeCode, name: "claude")
        let second = makeStore()
        _ = try second.trust(Self.claudeCode, name: "Claude Code")

        // After the throttle interval, so that the use is saved.
        current = current.addingTimeInterval(ClientCredentialStore.lastUsedSaveInterval)
        first.recordUse(id: record.id)

        let stored = makeStore().records[record.id]
        XCTAssertEqual(stored?.name, "Claude Code")
        XCTAssertEqual(stored?.isTrusted, true)
        XCTAssertEqual(stored?.lastUsedAt, current)
    }

    func testOlderClientRecordWithoutLastUsedDecodesCleanly() throws {
        let legacyJSON = Data(
            #"{"id":"abc","issuedAt":1800000000,"isTrusted":true,"name":"Claude Code"}"#.utf8
        )
        let decoded = try JSONDecoder().decode(ClientRecord.self, from: legacyJSON)
        XCTAssertEqual(decoded.id, "abc")
        XCTAssertNil(decoded.lastUsedAt)
    }

    func testCredentialSessionsLooksUpApprovingRecordForConnection() {
        var sessions = CredentialSessions()
        let connection = UUID()
        XCTAssertNil(sessions.approvedRecordID(for: connection))
        // A credential that a waiting connection presented didn't approve it.
        sessions.add(connection, credentialID: "cred-1")
        XCTAssertNil(sessions.approvedRecordID(for: connection))
        sessions.approve(connection, recordID: "signature-1")
        XCTAssertEqual(sessions.approvedRecordID(for: connection), "signature-1")
        sessions.remove(connection)
        XCTAssertNil(sessions.approvedRecordID(for: connection))
    }

    func testRevokingForgetsWhichRecordApprovedConnections() {
        var sessions = CredentialSessions()
        let connection = UUID()
        let other = UUID()
        sessions.add(connection, credentialID: "cred-1")
        sessions.approve(connection, recordID: "signature-1")
        sessions.approve(other, recordID: "cred-2")

        // Revoking the presented credential closes the connection that the signature approved.
        XCTAssertEqual(sessions.revoke(credentialID: "cred-1"), [connection])
        XCTAssertNil(sessions.approvedRecordID(for: connection))
        XCTAssertEqual(sessions.approvedRecordID(for: other), "cred-2")

        XCTAssertEqual(sessions.revokeAll(), [connection, other])
        XCTAssertNil(sessions.approvedRecordID(for: other))
    }
}
