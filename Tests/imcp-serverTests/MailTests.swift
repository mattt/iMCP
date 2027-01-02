import Foundation
import Envelope
import MCP
import Security
import SQLite3
import XCTest

final class MailTests: XCTestCase {
    func testMailVaultDistinguishesSigningErrors() throws {
        try MailAccountVault.check(errSecSuccess)
        XCTAssertThrowsError(try MailAccountVault.check(errSecMissingEntitlement)) {
            XCTAssertEqual($0 as? MailAccountVault.Failure, .missingEntitlement)
        }
        XCTAssertThrowsError(try MailAccountVault.check(errSecInteractionNotAllowed)) {
            XCTAssertEqual($0 as? MailAccountVault.Failure, .unavailable)
        }
    }

    func testPackageErrorsPreserveToolGuidance() throws {
        XCTAssertThrowsError(try MailService.shared.mailboxID(from: "INBOX")) { error in
            let description = String(describing: MailToolError(underlying: error))
            XCTAssertTrue(description.contains("@id"))
            XCTAssertTrue(description.contains("\"V10:12\""))
            XCTAssertTrue(description.contains("url field"))
        }
        XCTAssertEqual(try MailService.shared.mailboxID(from: "V10:12").description, "V10:12")
        XCTAssertThrowsError(try MailService.shared.mailboxID(from: "12"))
        XCTAssertEqual(
            String(
                describing: MailToolError(underlying: Envelope.Message.FetchRequest.ValidationError.limitOutOfRange)
            ),
            "Invalid argument: limit must be 1 through 100"
        )
        XCTAssertTrue(MailToolError(underlying: Envelope.MailError.databaseBusy).localizedDescription.contains("iMCP"))
    }

    func testAToolErrorLeavesOutPathsAndUnrecognizedText() throws {
        func text(_ underlying: any Error) throws -> String? {
            let result = try CallTool.Result(toolError: MailToolError(underlying: underlying))
            guard case .text(let text, _, _) = result.content.first else { return nil }
            return text
        }
        let path = "/Users/example/private.emlx"
        XCTAssertEqual(
            try text(Envelope.MailError.notContained(URL(fileURLWithPath: path))),
            "Error: An item in the Mail store is outside the Mail folder, so iMCP didn't read it."
        )
        XCTAssertEqual(
            try text(
                NSError(domain: "ExampleError", code: 7, userInfo: [NSLocalizedDescriptionKey: "Can't open \(path)."])
            ),
            "Error: iMCP couldn't read Mail (ExampleError 7)."
        )

        // The messages of iMCP and Envelope that hold no private data stay.
        XCTAssertEqual(
            try text(MailError.accessExpired),
            "Error: Mail folder access has expired. Switch Mail off and on to select the folder again."
        )
        for error: any Error in [Envelope.MailError.messageNotFound, Envelope.EmlxError.encryptedMessage] {
            XCTAssertEqual(try text(error), "Error: \(error.localizedDescription)")
        }
    }

    func testSearchPageValueWithoutCount() {
        let value = Envelope.Store.SearchResult.pageValue(records: [], nextCursor: nil, indexedMessageCount: nil)
        let localIndex = value.objectValue?["localIndex"]?.objectValue
        XCTAssertEqual(localIndex?["indexedMessageCount"], .null)
        XCTAssertEqual(localIndex?["syncStatus"], "unknown")
        XCTAssertTrue(localIndex?["description"]?.stringValue?.contains("could not be counted") ?? false)
        XCTAssertEqual(value.objectValue?["itemListElement"], .array([]))
        XCTAssertEqual(value.objectValue?["nextCursor"], .null)
    }

    func testSearchPageValueWithCount() {
        let value = Envelope.Store.SearchResult.pageValue(records: [], nextCursor: nil, indexedMessageCount: 42)
        let localIndex = value.objectValue?["localIndex"]?.objectValue
        XCTAssertEqual(localIndex?["indexedMessageCount"], .int(42))
        XCTAssertTrue(localIndex?["description"]?.stringValue?.contains("before search filters") ?? false)
    }

    func testCompositionEncodingAndFailure() throws {
        let composition = MailComposition(
            to: "a@example.com,b@example.com",
            cc: "c@example.com",
            bcc: "d@example.com",
            subject: "A & B?#% café",
            body: "one\ntwo &+?#%"
        )
        let url = try composition.url
        XCTAssertTrue(url.absoluteString.hasPrefix("mailto:a%40example.com,b%40example.com?cc=c%40example.com&bcc="))
        XCTAssertTrue(url.absoluteString.contains("subject=A%20%26%20B%3F%23%25%20caf%C3%A9"))
        XCTAssertTrue(url.absoluteString.contains("body=one%0D%0Atwo%20%26%2B%3F%23%25"))
        XCTAssertThrowsError(try MailComposition(to: "a@example.com\r\nBcc: x@example.com").url)
        XCTAssertThrowsError(try MailComposition(subject: "Hi\nBcc: x").url)
        XCTAssertThrowsError(try composition.open(using: { _ in false })) { error in
            XCTAssertEqual(error as? MailError, .composeFailed)
            XCTAssertEqual(
                String(describing: error),
                "The default email app could not open the compose URL."
            )
        }
        var opened: URL?
        try composition.open {
            opened = $0; return true
        }
        XCTAssertEqual(opened, url)
        XCTAssertEqual(try MailComposition().url.absoluteString, "mailto:")
    }
}

/// Tests that run the Mail tools against a synthetic Mail folder.
final class MailIndexTests: XCTestCase {
    private var fixture: MailFixture!
    private var service: MailService!

    override func setUpWithError() throws {
        fixture = try MailFixture()
        service = MailService(mailDirectoryURL: fixture.root)
    }

    override func tearDown() {
        service = nil
        fixture = nil
    }

    func testMailboxesListReadsTheIndexAndAccountMap() async throws {
        let result = try await call("mail_mailboxes_list")
        let mailboxes = try XCTUnwrap(result.objectValue?["itemListElement"]?.arrayValue)
        XCTAssertEqual(mailboxes.compactMap { $0.objectValue?["@id"]?.stringValue }, ["V10:2", "V10:1"])
        XCTAssertEqual(mailboxes.compactMap { $0.objectValue?["name"]?.stringValue }, ["Archive", "INBOX"])
        let account = try XCTUnwrap(mailboxes.first?.objectValue?["account"]?.objectValue)
        XCTAssertEqual(account["@id"], .string(MailFixture.accountID))
        XCTAssertEqual(account["email"], "alice@example.com")
    }

    func testSearchReturnsNewestFirstWithUnixEpochDates() async throws {
        let result = try await call("mail_messages_search")
        XCTAssertEqual(rowIDs(result), [3, 2, 1, 4])
        XCTAssertEqual(result.objectValue?["nextCursor"], .null)
        XCTAssertEqual(result.objectValue?["localIndex"]?.objectValue?["indexedMessageCount"], 4)

        let newest = try XCTUnwrap(result.objectValue?["itemListElement"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(newest["@id"], "V10:1:3")
        XCTAssertEqual(newest["mailbox"], "V10:1")
        XCTAssertEqual(newest["subject"], "Budget follow-up")
        XCTAssertEqual(newest["sender"]?.objectValue?["email"], "alice@example.com")
        // The index stores seconds since 1970, so another epoch would shift this date by years.
        XCTAssertEqual(newest["dateReceived"], "2026-01-16T09:00:00Z")
        XCTAssertEqual(newest["isRead"], false)
    }

    func testSearchFiltersCombine() async throws {
        let alice = try await call("mail_messages_search", ["sender": "ALICE", "subject": "budget"])
        XCTAssertEqual(rowIDs(alice), [3, 1])

        let unread = try await call("mail_messages_search", ["isRead": false])
        XCTAssertEqual(rowIDs(unread), [3, 1])

        let archive = try await call("mail_messages_search", ["mailbox": "V10:2"])
        XCTAssertEqual(rowIDs(archive), [4])
        XCTAssertEqual(archive.objectValue?["localIndex"]?.objectValue?["indexedMessageCount"], 1)

        do {
            _ = try await call("mail_messages_search", ["mailbox": "V10:99"])
            XCTFail("A mailbox that is not in the index must fail.")
        } catch {
            XCTAssertTrue(String(describing: error).contains("mailbox does not exist in the local index"))
        }
    }

    func testSearchDateRangeIncludesStartAndExcludesEnd() async throws {
        let day = try await call(
            "mail_messages_search",
            ["start": "2026-01-15T00:00:00Z", "end": "2026-01-16T00:00:00Z"]
        )
        XCTAssertEqual(rowIDs(day), [2, 1])

        let bounds = try await call(
            "mail_messages_search",
            ["start": "2026-01-15T09:00:00Z", "end": "2026-01-15T12:00:00Z"]
        )
        XCTAssertEqual(rowIDs(bounds), [1])

        let offset = try await call(
            "mail_messages_search",
            ["start": "2026-01-15T10:00:00+01:00", "end": "2026-01-15T13:00:00+01:00"]
        )
        XCTAssertEqual(rowIDs(offset), [1])

        do {
            _ = try await call("mail_messages_search", ["start": "2026-01-16", "end": "2026-01-15T00:00:00Z"])
            XCTFail("A start date after the end date must fail.")
        } catch {
            XCTAssertEqual(String(describing: error), "Invalid argument: start must be before end")
        }
    }

    func testDateOnlyRangeIncludesTheWholeLocalDay() async throws {
        let calendar = Calendar.current
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 15)))
        let expected = MailFixture.rows
            .filter { calendar.isDate($0.date, inSameDayAs: day) }
            .sorted { $0.date > $1.date }
            .map(\.rowID)

        let result = try await call("mail_messages_search", ["start": "2026-01-15", "end": "2026-01-15"])
        XCTAssertEqual(rowIDs(result), expected)
    }

    func testCursorPagesStayStableWhenMailArrives() async throws {
        let first = try await call("mail_messages_search", ["limit": 3])
        XCTAssertEqual(rowIDs(first), [3, 2, 1])
        let cursor = try XCTUnwrap(first.objectValue?["nextCursor"]?.stringValue)

        // Automatic checkpoints are off, so the new row is only in the write-ahead log.
        try fixture.insert(
            MailFixture.Row(
                rowID: 5,
                mailbox: 1,
                subject: "New arrival",
                sender: "dave@example.com",
                date: MailFixture.date("2026-01-17T09:00:00Z"),
                isRead: false
            )
        )

        let second = try await call("mail_messages_search", ["limit": 3, "cursor": .string(cursor)])
        XCTAssertEqual(rowIDs(second), [4])
        XCTAssertEqual(second.objectValue?["nextCursor"], .null)

        let fresh = try await call("mail_messages_search", ["limit": 3])
        XCTAssertEqual(rowIDs(fresh), [5, 3, 2])

        do {
            _ = try await call("mail_messages_search", ["cursor": "not a cursor"])
            XCTFail("A malformed cursor must fail.")
        } catch {
            XCTAssertTrue(String(describing: error).contains("cursor must be a nextCursor value"))
        }
    }

    func testReadReturnsTheMessageContent() async throws {
        try fixture.writeMessage(
            rowID: 1,
            mime: """
                Message-ID: <message-1@example.com>
                From: alice@example.com
                Subject: Quarterly budget
                MIME-Version: 1.0
                Content-Type: multipart/mixed; boundary=b

                --b
                Content-Type: text/plain; charset=utf-8

                The draft budget is attached.
                --b
                Content-Type: text/csv
                Content-Disposition: attachment; filename="budget.csv"

                item,amount
                --b--
                """
        )

        let search = try await call("mail_messages_search", ["subject": "quarterly"])
        let id = try XCTUnwrap(
            search.objectValue?["itemListElement"]?.arrayValue?.first?.objectValue?["@id"]?.stringValue
        )
        XCTAssertEqual(id, "V10:1:1")

        let result = try await call("mail_messages_read", ["id": .string(id)])
        let content = try XCTUnwrap(result.objectValue)
        XCTAssertEqual(content["@id"], "V10:1:1")
        XCTAssertEqual(content["text"], "The draft budget is attached.")
        XCTAssertEqual(content["encodingFormat"], "text/plain")
        XCTAssertEqual(
            content["attachment"]?.arrayValue,
            [["name": "budget.csv", "encodingFormat": "text/csv", "isStoredSeparately": false]]
        )
        let headers = try XCTUnwrap(content["headers"]?.arrayValue)
        XCTAssertTrue(headers.contains(["name": "Subject", "value": "Quarterly budget"]))
    }

    func testReadReturnsTheTextOfAPartialMessage() async throws {
        // Mail leaves the body of each part that it stores separately empty,
        // and records the original length in X-Apple-Content-Length.
        try fixture.writeMessage(
            rowID: 1,
            mime: """
                Message-ID: <message-1@example.com>
                Subject: Quarterly budget
                MIME-Version: 1.0
                Content-Type: multipart/mixed; boundary=b

                --b
                Content-Type: multipart/related; boundary=r

                --r
                Content-Type: text/html; charset=utf-8

                <p>The draft budget is attached.</p><img src="cid:logo">
                --r
                Content-Type: image/png
                Content-Disposition: inline
                Content-Transfer-Encoding: base64
                Content-ID: <logo>
                X-Apple-Content-Length: 2978

                --r--

                --b
                Content-Type: application/pdf; name=budget.pdf
                Content-Disposition: attachment; filename=budget.pdf
                Content-Transfer-Encoding: base64
                X-Apple-Content-Length: 59336

                --b--
                """,
            isPartial: true
        )

        let result = try await call("mail_messages_read", ["id": "V10:1:1"])
        let content = try XCTUnwrap(result.objectValue)
        XCTAssertEqual(content["text"], #"<p>The draft budget is attached.</p><img src="cid:logo">"#)
        XCTAssertEqual(content["encodingFormat"], "text/html")
        XCTAssertEqual(
            content["attachment"]?.arrayValue,
            [
                ["name": .null, "encodingFormat": "image/png", "isStoredSeparately": true],
                ["name": "budget.pdf", "encodingFormat": "application/pdf", "isStoredSeparately": true],
            ]
        )
    }

    func testReadFailsForAnotherMessageOrAMissingFile() async throws {
        // The file's Message-ID does not match the index row for message 2.
        try fixture.writeMessage(rowID: 2, mime: "Message-ID: <someone-else@example.com>\n\nBody")
        do {
            _ = try await call("mail_messages_read", ["id": "V10:1:2"])
            XCTFail("A file for another message must fail.")
        } catch {
            XCTAssertTrue(error is MailToolError)
        }

        do {
            _ = try await call("mail_messages_read", ["id": "V10:1:3"])
            XCTFail("A message without a file must fail.")
        } catch {
            XCTAssertTrue(error is MailToolError)
        }
    }

    func testQueuedOperationsRespectRevokedPermissions() throws {
        let suite = "MailTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "mailEnabled")
        defaults.set(true, forKey: MailService.automationKey)
        try MailAutomation.checkAccess(for: "moveMessage", defaults: defaults)
        defaults.set(try JSONEncoder().encode(["mail_messages_move"]), forKey: "disabledTools")
        XCTAssertThrowsError(try MailAutomation.checkAccess(for: "moveMessage", defaults: defaults))
        try MailAutomation.checkAccess(for: "updateMessage", defaults: defaults)
        defaults.set(false, forKey: "isEnabled")
        XCTAssertThrowsError(try MailAutomation.checkAccess(for: "updateMessage", defaults: defaults))
    }

    func testAutomationRequiresSeparateOptIn() async throws {
        let off = MailService(automationEnabled: { false })
        for name in ["mail_messages_move", "mail_messages_update", "mail_senders_list"] {
            XCTAssertFalse(off.isToolListed(name))
            let result = try await off.call(tool: name, with: [:])
            XCTAssertNil(result)
        }
        let compose = try XCTUnwrap(off.tools.first { $0.name == "mail_compose" })
        XCTAssertFalse(try compose.definitionJSON().contains("replyTo"))
        do {
            _ = try await compose(["replyTo": "V10:1:1"])
            XCTFail("Must not fall back to mailto")
        } catch { XCTAssertEqual(error as? MailActionError, .disabled) }
    }

    func testAutomationCompilesAndContainsNoSendOrDeleteCommand() throws {
        let script = try XCTUnwrap(NSAppleScript(source: MailAutomation.source))
        var error: NSDictionary?
        XCTAssertTrue(script.compileAndReturnError(&error), "\(String(describing: error))")
        XCTAssertFalse(MailAutomation.source.contains("set content of draftRef to"))
        XCTAssertTrue(MailAutomation.source.contains("set character 1 of content of draftRef"))
        for forbidden in ["send ", "delete ", "do shell script", "System Events", "run script"] {
            XCTAssertFalse(MailAutomation.source.contains(forbidden))
        }
    }

    func testSubmissionDateNameMIMEAndQuoteWhitespace() throws {
        let wire = """
            Message-ID: <incoming@example.org>
            From: Person <author@example.org>
            Date: Sun, 13 Dec 2026 12:00:00 +0000

            First

            Last


            """
        let data = Data(wire.utf8)
        let content = try Envelope.Content(emlx: Data("\(data.count)\n".utf8) + data)
        let german = try MailMIME.original(
            content,
            author: "author@example.org",
            replyDestination: "author@example.org",
            locale: Locale(identifier: "de_DE")
        )
        let english = try MailMIME.original(
            content,
            author: "author@example.org",
            replyDestination: "author@example.org",
            locale: Locale(identifier: "en_US")
        )
        XCTAssertTrue(try XCTUnwrap(german.attribution).contains(".12.2026 um "))
        XCTAssertTrue(try XCTUnwrap(english.attribution).contains("Person <author@example.org> wrote:"))
        let text = try MailMIME.alternatives(body: "Reply", original: german)
        XCTAssertTrue(text.plain.hasSuffix("> First\r\n> \r\n> Last"))
        XCTAssertTrue(text.html.contains(#"<meta charset="utf-8">"#))
        func make(_ name: String) throws -> Data {
            try MailMIME.render(
                from: "me@example.org",
                to: "other@example.org",
                subject: "Re: Test",
                body: "Reply",
                original: german,
                id: UUID(),
                displayName: name
            )
        }
        XCTAssertThrowsError(try make("A\r\nBcc: other@example.org"))
        let matching = try MailMIME.render(
            from: "me@example.org",
            to: "author@example.org",
            subject: "Re: Test",
            body: "Reply",
            original: german,
            id: UUID()
        )
        let copy = try Envelope.Content(emlx: Data("\(matching.count)\n".utf8) + matching)
        XCTAssertEqual(copy.headers.first { $0.name == "To" }?.value, "Person <author@example.org>")
        XCTAssertTrue(text.html.contains("Person &lt;author@example.org&gt;"))
        let preview = try make("Tést Person")
        let bytes = try MailMIME.stamped(preview, now: Date(timeIntervalSince1970: 0))
        XCTAssertNotEqual(bytes, preview)
        XCTAssertEqual(try MailMIME.stamped(bytes, now: Date(timeIntervalSince1970: 0)), bytes)
        let parsed = try Envelope.Content(emlx: Data("\(bytes.count)\n".utf8) + bytes)
        XCTAssertEqual(parsed.headers.first { $0.name == "From" }?.value, "Tést Person <me@example.org>")
        XCTAssertEqual(parsed.headers.first { $0.name == "To" }?.value, "other@example.org")
        let rendered = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(rendered.contains("Content-Type: text/html; charset=utf-8"))
        XCTAssertTrue(rendered.contains("Content-Type: text/plain; charset=utf-8"))
        XCTAssertEqual(rendered.components(separatedBy: "Content-Transfer-Encoding: base64").count, 3)
        XCTAssertEqual(MailMIME.normalized(parsed.body), MailMIME.normalized(text.plain))
    }

    func testSenderReportsDistinctSMTPAndIMAPStatusForProfile() async throws {
        let remote = RemoteMail()
        remote.authorize(.init(id: "paired", name: "test", issuedAt: Date(), isTrusted: true), mode: .unrestricted)
        let account = RemoteMail.SMTPAccount(
            sender: "me@example.org",
            host: "smtp.example.org",
            port: 587,
            username: "test",
            password: "synthetic",
            imap: .init(host: "imap.example.org", fileSent: true, markAnswered: true)
        )
        try remote.configure(account, aliases: ["other@example.org"], for: "paired")
        let service = MailService(remote: remote, automationEnabled: { true }) { _ in ["other@example.org"] }
        try await ToolCallContext.$trustedRecordID.withValue("paired") {
            let grant = try remote.access()
            remote.recordAuthentication("authenticated", sender: account.sender, grant: grant, imap: true)
            let result = try await service.call(tool: "mail_senders_list", with: ["includeTransport": true])
            let details = try XCTUnwrap(result?.arrayValue?.first?.objectValue)
            XCTAssertEqual(details["lastSMTPAuthResult"], "untested")
            XCTAssertEqual(details["lastIMAPAuthResult"], "authenticated")
            remote.recordAuthentication("succeeded", sender: account.sender, grant: grant)
            XCTAssertEqual(remote.imapStatus("other@example.org"), "authenticated")
        }
        XCTAssertNil(remote.imapStatus(account.sender))
    }

    func testRemoteSMTPFailedLoginAllowsNewPreviewWithIdenticalContent() async throws {
        let suite = "MailTests-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let remote = RemoteMail(
            attempts: MailAttempts(suite: suite),
            smtp: { account, draft, bytes in
                if account.password == "bad" { throw AutomaticMailError.authenticationFailed }
                XCTAssertTrue(
                    String(decoding: bytes, as: UTF8.self).contains(
                        "Message-ID: <\(draft.outgoingUUID.uuidString)@example.org>"
                    )
                )
            }
        )
        let service = MailService(remote: remote, automationEnabled: { true }) { _ in
            ["me@example.org", "other@example.org"]
        }
        let account = { (password: String) in
            RemoteMail.SMTPAccount(
                sender: "me@example.org",
                host: "smtp.example.org",
                port: 587,
                username: "test",
                password: password
            )
        }
        let client = ClientRecord(id: "paired", name: "test", issuedAt: Date(), isTrusted: true)
        remote.authorize(client, mode: .unrestricted)
        try remote.configure(account("bad"), for: "paired")
        XCTAssertNil(remote.routes())
        try await ToolCallContext.$trustedRecordID.withValue("paired") {
            let args: [String: Value] = [
                "to": "new@example.org", "body": "Hello!", "subject": "Test",
                "sender": "me@example.org",
            ]
            let session = try await service.call(tool: "mail_session_info", with: [:])
            XCTAssertEqual(session?.objectValue?["smtpConfigured"], true)
            let plain = try await service.call(tool: "mail_senders_list", with: [:])
            XCTAssertEqual(plain?.arrayValue?.first, "me@example.org")
            var mismatch = args
            mismatch["transport"] = "appleMail"
            do {
                _ = try await service.call(tool: "mail_remote_prepare", with: mismatch)
                XCTFail("Wrong transport accepted")
            } catch { XCTAssertTrue(String(describing: error).contains("transport")) }
            mismatch["transport"] = "smtp"
            let first = try await service.call(tool: "mail_remote_prepare", with: mismatch)
            let old = try XCTUnwrap(first?.objectValue?["draftID"])
            do {
                _ = try await service.call(tool: "mail_remote_send", with: ["draftID": old])
                XCTFail("Bad login")
            } catch { XCTAssertEqual(error as? AutomaticMailError, .authenticationFailed) }
            let details = try await service.call(tool: "mail_senders_list", with: ["includeTransport": true])
            XCTAssertEqual(details?.arrayValue?.first?.objectValue?["lastAuthResult"], "failedOrUnavailable")
            XCTAssertEqual(details?.arrayValue?.last?.objectValue?["transport"], "unavailable")
            do {
                _ = try await service.call(tool: "mail_remote_send", with: ["draftID": old])
                XCTFail("Reused token")
            } catch { XCTAssertEqual(error as? AutomaticMailError, .remoteExpired) }
            remote.removeAccount("me@example.org")
            remote.authorize(client, mode: .unrestricted)
            try remote.configure(account("good"), for: "paired")
            XCTAssertEqual(remote.routes()?["me@example.org"], "untested")
            let next = try await service.call(tool: "mail_remote_prepare", with: args)
            let fresh = try XCTUnwrap(next?.objectValue?["draftID"])
            XCTAssertNotEqual(fresh, old)
            let sent = try await service.call(tool: "mail_remote_send", with: ["draftID": fresh])
            XCTAssertEqual(sent?.objectValue?["status"], "acceptedBySMTP")
            XCTAssertNotEqual(
                sent?.objectValue?["messageID"],
                .string(try XCTUnwrap(fresh.stringValue) + "@example.org")
            )
            XCTAssertEqual(sent?.objectValue?["messageID"], next?.objectValue?["messageID"])
            XCTAssertEqual(sent?.objectValue?["sentCopyFiledByIMCP"], false)
            XCTAssertEqual(remote.routes()?["me@example.org"], "succeeded")
        }
    }

    func testSMTPReleasePreservesRateLimitAndAmbiguousDeliveryLock() async throws {
        for failure in [
            AutomaticMailError.connectionFailed, .transportConfiguration, .authenticationFailed,
            .unknown, .smtpRejected,
        ] {
            let suite = "MailTests-\(UUID().uuidString)"
            defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
            let attempts = MailAttempts(suite: suite)
            let id = UUID()
            let data = Data([42])
            try await attempts.reserve(id, fingerprint: data)
            await attempts.recordFailure(failure, id: id)
            let reopened = MailAttempts(suite: suite)
            do {
                try await reopened.reserve(id, fingerprint: Data([2]))
                XCTFail("ID reused")
            } catch { XCTAssertEqual(error as? AutomaticMailError, .duplicate) }
            if failure == .unknown || failure == .smtpRejected {
                do {
                    try await reopened.reserve(UUID(), fingerprint: data)
                    XCTFail("Duplicate submission")
                } catch { XCTAssertEqual(error as? AutomaticMailError, .duplicate) }
            } else {
                try await reopened.reserve(UUID(), fingerprint: data)
                do {
                    try await reopened.reserve(UUID(), fingerprint: Data([3]))
                    XCTFail("Rate limit bypass")
                } catch { XCTAssertEqual(error as? AutomaticMailError, .limit) }
            }
        }
    }

    func testRemoteSMTPUsesPreparedBytesForUnknownRecipientAndNeverOpensMail() async throws {
        let suite = "MailTests-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let accepted = expectation(description: "One transport invocation")
        accepted.assertForOverFulfill = true
        let remote = RemoteMail(
            attempts: MailAttempts(suite: suite),
            smtp: { account, draft, bytes in
                XCTAssertEqual(account.endpoint, "smtps://mail.example.org:465")
                XCTAssertEqual(draft.recipient, "new-contact@example.org")
                let parsed = try Envelope.Content(emlx: Data("\(bytes.count)\n".utf8) + bytes)
                XCTAssertEqual(MailMIME.normalized(parsed.body), draft.body)
                XCTAssertEqual(parsed.headers.first { $0.name == "In-Reply-To" }?.value, "<message-1@example.com>")
                XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("fixture-password"))
                accepted.fulfill()
            }
        )
        remote.authorize(.init(id: "paired", name: "test", issuedAt: Date(), isTrusted: true), mode: .unrestricted)
        let account = RemoteMail.SMTPAccount(
            sender: "me@example.org",
            host: "mail.example.org",
            port: 465,
            username: "test",
            password: "fixture-password",
            useAccountName: true
        )
        try remote.configure(account, aliases: ["info@example.org"], for: "paired")
        try ToolCallContext.$trustedRecordID.withValue("paired") {
            let grant = try remote.access()
            let alias = try XCTUnwrap(remote.smtpAccount("INFO@example.org", grant: grant))
            XCTAssertEqual(alias.sender, "info@example.org")
            XCTAssertEqual(alias.username, account.username)
            let other = RemoteMail.SMTPAccount(
                sender: "new@example.org",
                host: account.host,
                port: 587,
                username: "other",
                password: "synthetic"
            )
            XCTAssertThrowsError(try remote.configure(other, aliases: ["INFO@example.org"], for: "paired"))
            XCTAssertThrowsError(try remote.configure(other, aliases: ["invalid"], for: "paired"))
            XCTAssertEqual(remote.senders, ["info@example.org", "me@example.org"])
            try remote.check(grant)
            remote.recordAuthentication("succeeded", sender: alias.sender, grant: grant)
            XCTAssertEqual(remote.routes()?["me@example.org"], "succeeded")
            remote.removeAccount(alias.sender)
            XCTAssertThrowsError(try remote.check(grant))
            XCTAssertTrue(remote.enabled)
        }
        try fixture.writeMessage(
            rowID: 1,
            mime: """
                Message-ID: <message-1@example.com>
                Subject: Hello

                Original
                """
        )
        let service = MailService(mailDirectoryURL: fixture.root, remote: remote, automationEnabled: { true }) { call in
            switch call.name {
            case "remoteDisplayName": return ["Test Sender"]
            case "remoteRecipients", "remoteIdentities": return ["me@example.org"]
            case "remoteDestination": return ["new-contact@example.org", "new-contact@example.org"]
            default: XCTFail(call.name); return []
            }
        }
        try await ToolCallContext.$trustedRecordID.withValue("paired") {
            let args: [String: Value] = ["replyTo": "V10:1:1", "messageID": "message-1@example.com", "body": "Hello"]
            let preview = try await service.call(tool: "mail_remote_prepare", with: args)
            XCTAssertEqual(preview?.objectValue?["senderName"], "Test Sender")
            XCTAssertEqual(preview?.objectValue?["from"], "Test Sender <me@example.org>")
            XCTAssertEqual(preview?.objectValue?["sentCopyPlan"], "disabled")
            XCTAssertNil(preview?.objectValue?["fileSentViaIMAP"])
            XCTAssertEqual(preview?.objectValue?["transport"], "smtp")
            let token = try XCTUnwrap(preview?.objectValue?["draftID"])
            let status = try await service.call(tool: "mail_remote_send", with: ["draftID": token])
            XCTAssertEqual(status?.objectValue?["status"], "acceptedBySMTP")
            let second = try await service.call(tool: "mail_remote_prepare", with: args)
            let stale = try XCTUnwrap(second?.objectValue?["draftID"])
            try fixture.writeMessage(rowID: 1, mime: "Message-ID: <message-1@example.com>\nSubject: Hello\n\nChanged")
            do {
                _ = try await service.call(tool: "mail_remote_send", with: ["draftID": stale])
                XCTFail("Changed source reached SMTP")
            } catch { XCTAssertEqual(error as? MailActionError, .stale) }
            let grant = try remote.access()
            XCTAssertThrowsError(try remote.smtpAccount("other@example.org", grant: grant))
            remote.removeAccount(account.sender)
            XCTAssertFalse(remote.enabled)
            XCTAssertThrowsError(try remote.check(grant))
        }
        await fulfillment(of: [accepted], timeout: 1)
    }

    func testSavedProfilesCannotGrantAccessOrTransferToAnotherClient() throws {
        let remote = RemoteMail()
        let record = ClientRecord(id: "paired", name: "test", issuedAt: Date(), isTrusted: true)
        remote.authorize(record)
        try remote.configure(
            .init(
                sender: "one@example.org",
                host: "smtp.example.org",
                port: 587,
                username: "test",
                password: "synthetic"
            ),
            aliases: ["two@example.org"],
            for: record.id
        )
        let bytes = try remote.snapshot(for: record)
        remote.disable()
        XCTAssertThrowsError(try remote.restore(bytes, for: record))
        let other = ClientRecord(id: "different", name: "test", issuedAt: record.issuedAt, isTrusted: true)
        remote.authorize(other)
        XCTAssertThrowsError(try remote.restore(bytes, for: other))
        var renewed = record
        renewed.issuedAt.addTimeInterval(1)
        remote.authorize(renewed)
        XCTAssertThrowsError(try remote.restore(bytes, for: renewed))
        remote.authorize(record)
        try remote.restore(bytes, for: record)
        XCTAssertEqual(remote.senders, ["one@example.org", "two@example.org"])
        XCTAssertThrowsError(try remote.restore(bytes, for: record))
        remote.revoke(record.id)
        XCTAssertTrue(remote.senders.isEmpty)
        XCTAssertFalse(remote.enabled)
    }

    private struct Decline: OutboundConfirming {
        func confirm(_ request: OutboundConfirmationRequest) async -> OutboundConfirmationAnswer {
            XCTAssertEqual(request.details.map(\.value), ["me@example.org", "other@example.net", "Hello"])
            XCTAssertEqual(request.body, "Body")
            return .declined
        }
    }

    func testLocalConfirmationIsDefaultAndCannotBeBypassedByAnotherClient() async throws {
        let remote = RemoteMail(smtp: { _, _, _ in XCTFail("No delivery after a declined confirmation") })
        remote.authorize(.init(id: "paired", name: "test", issuedAt: Date(), isTrusted: true))
        try remote.configure(
            .init(
                sender: "me@example.org",
                host: "smtp.example.org",
                port: 587,
                username: "test",
                password: "synthetic"
            ),
            for: "paired"
        )
        let service = MailService(remote: remote, confirmer: Decline(), automationEnabled: { true }) { _ in
            ["me@example.org"]
        }
        let args: [String: Value] = [
            "sender": "me@example.org", "to": "other@example.net", "subject": "Hello", "body": "Body",
        ]
        let token = try await ToolCallContext.$trustedRecordID.withValue("paired") {
            let result = try await service.call(tool: "mail_remote_prepare", with: args)
            XCTAssertEqual(result?.objectValue?["requiresMacConfirmation"], true)
            return try XCTUnwrap(result?.objectValue?["draftID"])
        }
        await ToolCallContext.$trustedRecordID.withValue("another") {
            do {
                _ = try await service.call(tool: "mail_remote_send", with: ["draftID": token])
                XCTFail("Must reject another client")
            } catch { XCTAssertEqual(error as? AutomaticMailError, .remoteDenied) }
        }
        await ToolCallContext.$trustedRecordID.withValue("paired") {
            do {
                _ = try await service.call(tool: "mail_remote_send", with: ["draftID": token])
                XCTFail("Must honor the Mac prompt")
            } catch { XCTAssertEqual(error as? OutboundConfirmationError, .declined(action: "Send Email")) }
        }
    }

    func testWireRoundTripThreeReplies() throws {
        var original: MailMIME.Original?
        var chain = [String]()
        for n in 0 ... 3 {
            let from = n.isMultiple(of: 2) ? "a@example.org" : "b@example.org"
            let to = n.isMultiple(of: 2) ? "b@example.org" : "a@example.org"
            let data = try MailMIME.render(
                from: from,
                to: to,
                subject: n == 0 ? "Test" : "Re: Test",
                body: "Level \(n) ä & ß",
                original: original,
                id: UUID()
            )
            let parsed = try Envelope.Content(emlx: Data("\(data.count)\n".utf8) + data)
            let wire = String(decoding: data, as: UTF8.self)
            let encoded = try XCTUnwrap(wire.components(separatedBy: "Content-Transfer-Encoding: base64\r\n\r\n").last)
            let payload = try XCTUnwrap(encoded.components(separatedBy: "\r\n--").first)
            let decoded = try XCTUnwrap(Data(base64Encoded: payload, options: .ignoreUnknownCharacters))
            let html = String(decoding: decoded, as: UTF8.self)
            XCTAssertTrue(parsed.body.hasPrefix("Level \(n) ä & ß"))
            XCTAssertEqual(html.components(separatedBy: "<blockquote").count, n + 1)
            XCTAssertTrue(html.components(separatedBy: "<blockquote")[0].contains("Level \(n) ä &amp; ß"))
            for k in 0 ... n {
                let prefix = k == 0 ? "" : String(repeating: ">", count: k) + " "
                XCTAssertTrue(
                    MailMIME.normalized(parsed.body).components(separatedBy: "\n").contains(
                        prefix + "Level \(n-k) ä & ß"
                    ),
                    parsed.body
                )
            }
            XCTAssertEqual(parsed.headers.first { $0.name == "In-Reply-To" }?.value, chain.last)
            let refs = parsed.headers.first { $0.name == "References" }?.value ?? ""
            XCTAssertEqual(refs.split(whereSeparator: { $0.isWhitespace }).map(String.init), chain)
            chain.append("<\(try XCTUnwrap(parsed.messageID))>")
            original = try MailMIME.original(parsed, author: from)
        }
    }

    func testFlowedTextQuoteDepthAndSignature() throws {
        var original = MailMIME.Original(
            messageID: "one@test.test",
            references: [],
            author: "one@test.test",
            content: "One \r\ntwo\r\n> Older \r\n> words\r\n>> Deep \r\n> Back\r\n-- \r\nName\r\n > literal",
            isHTML: false,
            flowedDeleteSpace: false
        )
        XCTAssertEqual(try MailMIME.originalLines(original).map(\.depth), [1, 2, 3, 2, 1, 1, 1])
        XCTAssertEqual(
            try MailMIME.originalLines(original).map(\.text),
            ["One two", "Older words", "Deep ", "Back", "-- ", "Name", "> literal"]
        )
        original.flowedDeleteSpace = true
        XCTAssertEqual(try MailMIME.originalLines(original).first?.text, "Onetwo")
    }

    func testAmbiguousAndUnsafeQuotingIsRefused() throws {
        for text in [
            "  > Already quoted", "Hello\r\n> Old", "Hi\u{2028}> Old", String(repeating: "\n", count: 12500) + "text",
        ] {
            XCTAssertThrowsError(try MailMIME.alternatives(body: text, original: nil))
        }
        for content in [
            "<div id='divRplyFwdMsg'>Old</div>", "<div class='gmail_quote'>Old</div>",
            "<div>Hidden&#x202e; text</div>", "<div hidden='hidden'>Hidden</div>",
        ] {
            let original = MailMIME.Original(
                messageID: "a@test.test",
                references: [],
                author: "one@test.test",
                content: content,
                isHTML: true
            )
            XCTAssertThrowsError(try MailMIME.alternatives(body: "New", original: original), content)
        }
    }

    func testNestedHTMLDoesNotCountLiteralMarkersTwice() throws {
        let original = MailMIME.Original(
            messageID: "a@test.test",
            references: [],
            author: "one@test.test",
            content:
                "<div>First</div><div style='display: none'>hidden</div><blockquote>&gt; symbol</blockquote><div>Back</div>",
            isHTML: true
        )
        let rows = try MailMIME.originalLines(original)
        XCTAssertEqual(rows.map(\.depth), [1, 2, 1])
        XCTAssertEqual(rows.map(\.text), ["First", "> symbol", "Back"])
    }

    func testLowerDailyLimitSurvivesAccountChanges() async throws {
        let suite = "MailTests-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let remote = RemoteMail(attempts: MailAttempts(suite: suite))
        remote.authorize(.init(id: "paired", name: "test", issuedAt: Date(), isTrusted: true), dailyLimit: 1)
        try remote.configure(
            .init(
                sender: "one@example.org",
                host: "smtp.example.org",
                port: 587,
                username: "test",
                password: "synthetic"
            ),
            for: "paired"
        )
        XCTAssertEqual(remote.dailyLimit, 1)
        try await remote.attempts.reserve(UUID(), fingerprint: Data([1]), dailyLimit: remote.dailyLimit)
        do {
            try await remote.attempts.reserve(UUID(), fingerprint: Data([2]), dailyLimit: remote.dailyLimit)
            XCTFail("Daily limit")
        } catch { XCTAssertEqual(error as? AutomaticMailError, .limit) }
    }

    func testRemoteRevocationAndExpiry() throws {
        let remote = RemoteMail()
        let record = ClientRecord(id: "client", name: "test", issuedAt: Date(), isTrusted: true)
        remote.authorize(record)
        try ToolCallContext.$trustedRecordID.withValue(record.id) {
            let grant = try remote.access()
            let draft = RemoteMail.Draft(
                sender: "a@example.org",
                recipient: "b@example.org",
                subject: "Hello",
                body: "World",
                original: nil,
                messageID: nil,
                author: nil
            )
            let now = ContinuousClock.now
            try remote.insert(draft, grant: grant, now: now)
            XCTAssertThrowsError(try remote.take(draft.id, grant: grant, now: now.advanced(by: .seconds(600))))
            remote.disable()
            remote.authorize(record)
            XCTAssertThrowsError(try remote.check(grant))
        }
    }

    func testNewTextPrecedesNestedQuotesInBothAlternatives() throws {
        for (text, html) in [
            ("Earlier\n> Older\n>> Oldest\nEarlier again", false),
            (
                "<html><body>Earlier<blockquote>Older<blockquote>Oldest</blockquote></blockquote>Earlier again</body></html>",
                true
            ),
        ] {
            let original = MailMIME.Original(
                messageID: "parent@example.org",
                references: ["<root@example.org>"],
                author: "person@example.org",
                content: text,
                isHTML: html
            )
            let result = try MailMIME.alternatives(body: "New <text>\n2 & 3", original: original)
            XCTAssertTrue(result.plain.hasPrefix("New <text>\r\n2 & 3\r\n\r\nperson@example.org wrote:"))
            XCTAssertTrue(
                result.plain.hasSuffix("> Earlier\r\n>> Older\r\n>>> Oldest\r\n> Earlier again"),
                result.plain
            )
            let first = try XCTUnwrap(result.html.range(of: "<blockquote"))
            XCTAssertTrue(result.html[..<first.lowerBound].contains("New &lt;text&gt;"))
            XCTAssertTrue(result.html[..<first.lowerBound].contains("2 &amp; 3"))
            XCTAssertEqual(result.html.components(separatedBy: "<blockquote").count, 4)
            XCTAssertEqual(result.html.components(separatedBy: "</blockquote>").count, 4)
            XCTAssertFalse(result.html[first.lowerBound...].contains("New &lt;text&gt;"))
        }
    }

    func testMIMERejectsInjectedHeadersAndLinksNeverBecomeActiveMarkup() throws {
        let original = MailMIME.Original(
            messageID: "parent@example.org",
            references: [],
            author: "person@example.org",
            content:
                "<html><body><a href='https://example.org'>Text</a><script>hidden</script><img src='http://example.org'></body></html>",
            isHTML: true
        )
        let text = try MailMIME.alternatives(body: "<blockquote>Hi", original: original)
        XCTAssertFalse(text.html.contains("href"))
        XCTAssertFalse(text.html.contains("hidden"))
        XCTAssertFalse(text.html.contains("<img"))
        XCTAssertTrue(text.html.contains("&lt;blockquote&gt;"))
        XCTAssertThrowsError(
            try MailMIME.render(
                from: "team@example.org",
                to: "other@example.org",
                subject: "hello\r\nBcc: other@example.org",
                body: "test",
                original: nil,
                id: UUID()
            )
        )
        for invalid in ["to@example.org,foo@example.org", "foo@example.com\nBcc:x", "name <foo@example.com>", "a@*"] {
            XCTAssertThrowsError(try MailPolicy.address(invalid))
        }
    }

    func testAutomaticAttemptLimitsPersistAcrossRecreation() async throws {
        let suite = "MailTests-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let attempts = MailAttempts(suite: suite)
        let now = Date()
        try await attempts.reserve(UUID(), fingerprint: Data([1]), now: now)
        try await attempts.reserve(UUID(), fingerprint: Data([2]), now: now)
        do {
            try await MailAttempts(suite: suite).reserve(UUID(), fingerprint: Data([1]), now: now)
            XCTFail("Duplicate content")
        } catch { XCTAssertEqual(error as? AutomaticMailError, .duplicate) }
        do {
            try await attempts.reserve(UUID(), fingerprint: Data([3]), now: now)
            XCTFail("Burst")
        } catch { XCTAssertEqual(error as? AutomaticMailError, .limit) }
        try await attempts.reserve(UUID(), fingerprint: Data([3]), now: now.addingTimeInterval(61))
    }

    func testReplyFromAnotherAccountIsRejectedBeforeOpeningMail() async throws {
        service = MailService(mailDirectoryURL: fixture.root, automationEnabled: { true }) { call in
            switch call.name {
            case "originalSenders", "originalRecipients": return ["recipient@example.org"]
            default: XCTFail(call.name); return []
            }
        }
        do {
            _ = try await call(
                "mail_compose",
                ["replyTo": "V10:1:1", "messageID": "message-1@example.com", "sender": "other@example.net"]
            )
            XCTFail("Expected a sender restriction")
        } catch {
            XCTAssertEqual(error as? MailActionError, .replySender)
        }
    }

    func testUnreadableNativeQuoteRequiresManualCompletion() async throws {
        service = MailService(mailDirectoryURL: fixture.root, automationEnabled: { true }) { call in
            switch call.name {
            case "originalSenders", "originalRecipients": return ["me@example.org"]
            case "openReply": return ["reviewRequired"]
            default: XCTFail(call.name); return []
            }
        }
        let result = try await call(
            "mail_compose",
            ["replyTo": "V10:1:1", "messageID": "message-1@example.com", "body": "Hello"]
        )
        XCTAssertEqual(result.objectValue?["status"], "reviewRequired")
        XCTAssertEqual(result.objectValue?["bodyInserted"], false)
        XCTAssertEqual(result.objectValue?["sent"], false)
    }

    func testReplyFromAnAliasUsesOnlyThatRecipient() async throws {
        service = MailService(mailDirectoryURL: fixture.root, automationEnabled: { true }) { call in
            switch call.name {
            case "originalSenders": return ["primary@example.com", "alias@other.test"]
            case "originalRecipients": return ["Alias@other.test", "somebody@outside.test"]
            case "openReply":
                XCTAssertEqual(
                    call.parameters,
                    [
                        .string(MailFixture.accountID), .strings(["INBOX"]), .string("1"),
                        .string("message-1@example.com"), .string("alias@other.test"), .string("Thank you.\nBest"),
                    ]
                )
                return ["draft"]
            default: XCTFail(call.name); return []
            }
        }
        let draft = try await call(
            "mail_compose",
            [
                "replyTo": "V10:1:1", "messageID": "<message-1@example.com>", "body": "Thank you.\nBest",
            ]
        )
        XCTAssertEqual(draft.objectValue?["sender"], "alias@other.test")
        XCTAssertEqual(draft.objectValue?["sent"], false)
    }

    func testNoGuessingBetweenAccountsOrAliases() throws {
        let configured = ["one@example.org", "two@elsewhere.test"]
        func pick(_ requested: String?, _ recipients: [String]) throws -> String {
            try MailAutomation.sender(requested, recipients: recipients, configured: configured)
        }
        XCTAssertThrowsError(try pick(nil, []))
        XCTAssertThrowsError(try pick(nil, configured))
        XCTAssertThrowsError(try pick("unknown@example.org", []))
        XCTAssertThrowsError(try pick(configured[1], [configured[0]]))
        XCTAssertEqual(try pick(configured[1], configured), configured[1])
        XCTAssertEqual(try pick(configured[1], []), configured[1])
        XCTAssertThrowsError(try MailAutomation.addresses("one@example.org\nBcc: other@example.org"))
        XCTAssertThrowsError(try MailAutomation.addresses("a@b,"))
    }

    func testInvalidWritesNeverReachMail() async throws {
        service = MailService(mailDirectoryURL: fixture.root, automationEnabled: { true }) { _ in
            XCTFail("Unexpected Mail access")
            return []
        }
        let target: [String: Value] = ["id": "V10:1:1", "messageID": "message-1@example.com"]
        for (tool, args): (String, [String: Value]) in [
            ("mail_messages_move", ["destination": "delete"]),
            ("mail_messages_move", ["destination": "archive", "id": "V10:2:1"]),
            ("mail_messages_move", ["destination": "junk", "messageID": "stale@example.com"]),
            ("mail_messages_update", [:]),
            ("mail_messages_update", ["isRead": "false"]),
            ("mail_messages_update", ["flagColor": "pink"]),
            ("mail_messages_update", ["flagColor": "blue", "isFlagged": false]),
        ] {
            do {
                _ = try await call(tool, target.merging(args) { _, value in value })
                XCTFail("Invalid request")
            } catch {}
        }
    }

    func testMovesAndFlagChangesUseFixedHandlers() async throws {
        service = MailService(mailDirectoryURL: fixture.root, automationEnabled: { true }) { call in
            XCTAssertEqual(
                Array(call.parameters.prefix(4)),
                [
                    .string(MailFixture.accountID), .strings(["INBOX"]), .string("1"), .string("message-1@example.com"),
                ]
            )
            if call.name == "moveMessage" {
                XCTAssertEqual(call.parameters.last, .string("archive"))
                return ["moved"]
            }
            XCTAssertEqual(call.name, "updateMessage")
            XCTAssertEqual(
                Array(call.parameters.dropFirst(4)),
                [
                    .boolean(true), .boolean(false), .boolean(true), .boolean(true), .string("2"),
                ]
            )
            return ["updated"]
        }
        _ = try await call(
            "mail_messages_move",
            [
                "id": "V10:1:1", "messageID": "message-1@example.com", "destination": "archive",
            ]
        )
        _ = try await call(
            "mail_messages_update",
            [
                "id": "V10:1:1", "messageID": "message-1@example.com", "flagColor": "yellow", "isRead": false,
            ]
        )
    }

    private func call(_ tool: String, _ arguments: [String: Value] = [:]) async throws -> Value {
        let result = try await service.call(tool: tool, with: arguments)
        return try XCTUnwrap(result, "No tool is named \(tool).")
    }

    /// Returns the message row identifiers of a search result, in order.
    private func rowIDs(_ result: Value) -> [Int64] {
        (result.objectValue?["itemListElement"]?.arrayValue ?? []).compactMap {
            $0.objectValue?["@id"]?.stringValue.flatMap(Envelope.Message.Identifier.init)?.rowID
        }
    }
}

/// A synthetic Mail folder with one store, `V10`, one account, and two mailboxes.
///
/// The index uses WAL journal mode with automatic checkpoints off,
/// so rows stay in the write-ahead log while the writer connection is open.
/// As in Mail's index, `date_received` holds seconds since 1970.
/// Deinitialization closes the writer and removes the folder.
private final class MailFixture {
    struct Failure: Error {
        let message: String
    }

    /// A message row in the synthetic index.
    struct Row {
        let rowID: Int64
        let mailbox: Int64
        let subject: String
        let sender: String
        let date: Date
        let isRead: Bool
    }

    static let accountID = "0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"

    /// The messages in the index. Mailbox 1 is the inbox and mailbox 2 is the archive.
    static let rows = [
        Row(
            rowID: 1,
            mailbox: 1,
            subject: "Quarterly budget",
            sender: "alice@example.com",
            date: date("2026-01-15T09:00:00Z"),
            isRead: false
        ),
        Row(
            rowID: 2,
            mailbox: 1,
            subject: "Lunch plans",
            sender: "bob@example.com",
            date: date("2026-01-15T12:00:00Z"),
            isRead: true
        ),
        Row(
            rowID: 3,
            mailbox: 1,
            subject: "Budget follow-up",
            sender: "alice@example.com",
            date: date("2026-01-16T09:00:00Z"),
            isRead: false
        ),
        Row(
            rowID: 4,
            mailbox: 2,
            subject: "Old receipt",
            sender: "carol@example.com",
            date: date("2025-12-01T00:00:00Z"),
            isRead: true
        ),
    ]

    /// The Mail folder.
    let root: URL
    private var writer: OpaquePointer?

    /// The store directory.
    var version: URL { root.appendingPathComponent("V10") }
    /// The `.mbox` folder of the inbox, which Mail names after the account UUID.
    var inbox: URL { version.appendingPathComponent("\(Self.accountID)/INBOX.mbox") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let mailData = version.appendingPathComponent("MailData")
        try FileManager.default.createDirectory(
            at: mailData.appendingPathComponent("Signatures"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: inbox.appendingPathComponent("Data/Messages"),
            withIntermediateDirectories: true
        )
        let accounts = [Self.accountID: ["AccountURL": "imap://alice%40example.com@imap.example.com"]]
        try PropertyListSerialization.data(fromPropertyList: accounts, format: .xml, options: 0)
            .write(to: mailData.appendingPathComponent("Signatures/AccountsMap.plist"))

        guard sqlite3_open(mailData.appendingPathComponent("Envelope Index").path, &writer) == SQLITE_OK else {
            throw Failure(message: "The index could not be created.")
        }
        try execute(
            """
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            CREATE TABLE messages (ROWID INTEGER PRIMARY KEY, mailbox INTEGER, subject INTEGER, sender INTEGER, date_received INTEGER, read INTEGER, message_id TEXT);
            CREATE TABLE mailboxes (ROWID INTEGER PRIMARY KEY, url TEXT);
            CREATE TABLE subjects (ROWID INTEGER PRIMARY KEY, subject TEXT);
            CREATE TABLE addresses (ROWID INTEGER PRIMARY KEY, address TEXT);
            CREATE TABLE labels (message_id INTEGER, mailbox_id INTEGER);
            INSERT INTO mailboxes VALUES (1, 'imap://\(Self.accountID)/INBOX'), (2, 'imap://\(Self.accountID)/Archive');
            """
        )
        for row in Self.rows {
            try insert(row)
        }
    }

    deinit {
        sqlite3_close(writer)
        try? FileManager.default.removeItem(at: root)
    }

    /// Adds a message through the writer connection, with its own subject and address rows.
    func insert(_ row: Row) throws {
        try execute(
            """
            INSERT INTO subjects VALUES (\(row.rowID), '\(row.subject)');
            INSERT INTO addresses VALUES (\(row.rowID), '\(row.sender)');
            INSERT INTO messages VALUES (\(row.rowID), \(row.mailbox), \(row.rowID), \(row.rowID), \
            \(Int(row.date.timeIntervalSince1970)), \(row.isRead ? 1 : 0), 'message-\(row.rowID)@example.com');
            """
        )
    }

    /// Writes the `.emlx` file of an inbox message: a byte count, the MIME message, and a property list.
    /// - Parameter isPartial: Whether to write a `.partial.emlx` file, as Mail does
    ///   when it stores some parts of the message in separate files.
    func writeMessage(rowID: Int64, mime: String, isPartial: Bool = false) throws {
        let payload = Data(mime.utf8)
        let data = Data("\(payload.count)\n".utf8) + payload + Data("\n<plist version=\"1.0\"><dict/></plist>\n".utf8)
        let name = isPartial ? "\(rowID).partial.emlx" : "\(rowID).emlx"
        try data.write(to: inbox.appendingPathComponent("Data/Messages/\(name)"))
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else {
            throw Failure(message: String(cString: sqlite3_errmsg(writer)))
        }
    }

    /// Returns the date for an ISO 8601 timestamp with a time zone.
    static func date(_ string: String) -> Date {
        ISO8601DateFormatter().date(from: string) ?? .distantPast
    }
}

final class RemoteMailboxTests: XCTestCase {
    private actor Script: MailIMAP.Wire {
        private var reply: Data
        private(set) var writes: [Data] = []

        init(_ text: String) {
            reply = Data(("* OK ready\n" + text + "\n").replacingOccurrences(of: "\n", with: "\r\n").utf8)
        }

        func write(_ data: Data) { writes.append(data) }

        func read() throws -> Data {
            guard !reply.isEmpty else { throw MailIMAP.Failure.disconnected }
            let chunk = Data(reply.prefix(7))
            reply.removeFirst(chunk.count)
            return chunk
        }
    }

    private let account = RemoteMail.SMTPAccount(
        sender: "sender@example.org",
        host: "smtp.example.org",
        port: 587,
        username: "test",
        password: "synthetic"
    )
    private let draft = RemoteMail.Draft(
        sender: "sender@example.org",
        recipient: "other@example.org",
        subject: "Reply",
        body: "Text",
        original: [
            .string("account"), .strings(["INBOX"]), .string("7"),
            .string("source@example.org"),
        ],
        messageID: "source@example.org",
        author: "other@example.org"
    )
    private let message = Data("Subject: Reply\r\n\r\nText ä\r\n".utf8)
    private let listing =
        "M1 OK in\n* LIST (\\HasNoChildren \\Sent) \"/\" \"Sent Messages\"\nM2 OK listed\nM3 OK open\n"
    private let none = "* SEARCH\nM4 OK none\n* SEARCH\nM5 OK none\n+ go\n"

    private func run(
        _ replies: String,
        sent: Bool = false,
        answered: Bool = false,
        allow: Bool = true
    ) async -> (MailIMAP.Outcome, [String]) {
        let wire = Script(replies)
        var imap = MailIMAP(wire: wire, allowed: { allow })
        let settings = MailIMAP.Settings(host: "imap.example.org", fileSent: sent, markAnswered: answered)
        let result = await imap.run(settings: settings, account: account, draft: draft, bytes: message)
        return (result, await wire.writes.map { String(decoding: $0, as: UTF8.self) })
    }

    func testPreflightPreservesBothSkippedActionsInReceipt() async throws {
        let suite = "MailTests-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let remote = RemoteMail(attempts: MailAttempts(suite: suite), smtp: { _, _, _ in })
        let fixture = try MailFixture()
        try fixture.writeMessage(
            rowID: 1,
            mime: "Message-ID: <message-1@example.com>\nFrom: Alice <alice@example.com>\nSubject: Hello\n\nOriginal"
        )
        let service = MailService(mailDirectoryURL: fixture.root, remote: remote, automationEnabled: { true }) { call in
            switch call.name {
            case "remoteRecipients", "remoteIdentities": return ["sender@example.org"]
            case "remoteDestination": return ["alice@example.com", "alice@example.com"]
            default: XCTFail(call.name); return []
            }
        }
        var profile = account
        profile.imap = .init(host: "imap.example.org", fileSent: true, markAnswered: true)
        let client = ClientRecord(id: "paired", name: "test", issuedAt: Date(), isTrusted: true)
        remote.authorize(client, mode: .repliesOnly)
        try remote.configure(profile, for: client.id)
        XCTAssertEqual(remote.mode, .repliesOnly)
        try await ToolCallContext.$trustedRecordID.withValue(client.id) {
            var reply = try await service.preparedMail(
                ["replyTo": "V10:1:1", "messageID": "message-1@example.com", "body": "Hello"],
                grant: remote.access()
            )
            reply.sentCopyPlan = .attemptAfterAcceptance
            reply.answeredPlan = .attemptAfterAcceptance
            reply.applyPreflight(
                .init(
                    sent: "notFiled",
                    answered: "notMarked",
                    sentReason: "login.authenticationFailed",
                    answeredReason: "login.skippedAfterRejection"
                )
            )
            XCTAssertFalse(reply.fileSent)
            XCTAssertFalse(reply.markAnswered)
            try remote.insert(reply, grant: remote.access())
            let result = try await service.call(
                tool: "mail_remote_send",
                with: ["draftID": .string(reply.id.uuidString)]
            )
            let receipt = try XCTUnwrap(result?.objectValue)
            XCTAssertEqual(receipt["status"], "acceptedBySMTP")
            XCTAssertEqual(receipt["retrySend"], false)
            XCTAssertEqual(receipt["sentCopyStatus"], "skippedAfterFailedCheck")
            XCTAssertEqual(receipt["sentCopyReason"], "login.authenticationFailed")
            XCTAssertEqual(receipt["answeredStatus"], "skippedAfterFailedCheck")
            XCTAssertEqual(receipt["answeredReason"], "login.skippedAfterRejection")
        }
    }

    func testPreflightKeepsIndependentPostSubmissionResults() {
        var reply = draft
        reply.sentCopyPlan = .attemptAfterAcceptance
        reply.answeredPlan = .attemptAfterAcceptance
        reply.applyPreflight(.init(sent: "matchingIDFound", answered: "verified"))
        XCTAssertFalse(reply.fileSent)
        XCTAssertTrue(reply.markAnswered)
        XCTAssertTrue(reply.checkSent)
        let marked = reply.reconcile(.init(sent: "matchingIDFound", verification: "verified", answered: "marked"))
        XCTAssertEqual(marked.sent, "matchingIDFound")
        XCTAssertEqual(marked.verification, "verified")
        XCTAssertEqual(marked.answered, "marked")

        var other = draft
        other.sentCopyPlan = .attemptAfterAcceptance
        other.answeredPlan = .attemptAfterAcceptance
        other.applyPreflight(.init(sent: "readable", answered: "verified", flagAllowed: false))
        XCTAssertTrue(other.fileSent)
        XCTAssertFalse(other.markAnswered)
        let filed = other.reconcile(.init(sent: "unconfirmed", sentReason: "append.disconnected"))
        XCTAssertEqual(filed.sent, "unconfirmed")
        XCTAssertEqual(filed.sentReason, "append.disconnected")
        XCTAssertEqual(filed.answered, "deniedByACL")
        XCTAssertEqual(other.reconcile(.init(sent: "notAuthorized")).sent, "notAuthorized")
    }

    func testRestrictedRepliesRejectNewMailAndRedirects() throws {
        let mode = RemoteMail.DeliveryMode.repliesOnly
        try mode.validate(author: draft.author, recipient: draft.recipient)
        XCTAssertThrowsError(try mode.validate(author: nil, recipient: draft.recipient))
        XCTAssertThrowsError(try mode.validate(author: draft.author, recipient: "redirect@example.org"))
        try RemoteMail.DeliveryMode.unrestricted.validate(author: nil, recipient: draft.recipient)
    }

    private func replyService(
        _ fixture: MailFixture,
        remote: RemoteMail,
        recipients: [String],
        aliases: [String] = []
    ) -> MailService {
        let identities = [account.sender] + aliases
        return MailService(mailDirectoryURL: fixture.root, remote: remote, automationEnabled: { true }) { call in
            switch call.name {
            case "remoteRecipients": return recipients
            case "remoteIdentities": return identities
            case "remoteDestination": return ["alice@example.com", "alice@example.com"]
            default: XCTFail(call.name); return []
            }
        }
    }

    func testUnattendedRepliesCannotSubstituteThePrimaryAddress() async throws {
        let fixture = try MailFixture()
        try fixture.writeMessage(
            rowID: 1,
            mime: "Message-ID: <message-1@example.com>\nFrom: Alice <alice@example.com>\nSubject: Hello\n\nOriginal"
        )
        let remote = RemoteMail(smtp: { _, _, _ in XCTFail("Unexpected submission") })
        let client = ClientRecord(id: "paired", name: "test", issuedAt: Date(), isTrusted: true)
        let args: [String: Value] = [
            "replyTo": "V10:1:1", "messageID": "message-1@example.com", "body": "Hello",
            "sender": .string(account.sender),
        ]
        try await ToolCallContext.$trustedRecordID.withValue(client.id) {
            for mode in [RemoteMail.DeliveryMode.repliesOnly, .unrestricted, .confirm] {
                remote.authorize(client, mode: mode)
                try remote.configure(account, for: client.id)
                for recipients in [["relay@example.net"], ["sender+tag@example.org"], []] {
                    let service = replyService(fixture, remote: remote, recipients: recipients)
                    do {
                        let preview = try await service.call(tool: "mail_remote_prepare", with: args)
                        XCTAssertEqual(mode, .confirm)
                        XCTAssertEqual(preview?.objectValue?["requiresMacConfirmation"], true)
                    } catch MailError.invalidArgument(let message) {
                        XCTAssertNotEqual(mode, .confirm)
                        XCTAssertTrue(message.contains("To or Cc"))
                        XCTAssertFalse(message.contains(account.sender))
                    }
                }
            }
        }
    }

    func testUnattendedReplyPreservesThePlusAddressAndRechecksItBeforeSending() async throws {
        let fixture = try MailFixture()
        try fixture.writeMessage(
            rowID: 1,
            mime: "Message-ID: <message-1@example.com>\nFrom: Alice <alice@example.com>\nSubject: Hello\n\nOriginal"
        )
        let remote = RemoteMail(smtp: { _, _, _ in XCTFail("Unexpected submission") })
        let client = ClientRecord(id: "paired", name: "test", issuedAt: Date(), isTrusted: true)
        let alias = "sender+tag@example.org"
        remote.authorize(client, mode: .repliesOnly)
        try remote.configure(account, aliases: [alias], for: client.id)
        try await ToolCallContext.$trustedRecordID.withValue(client.id) {
            let args: [String: Value] = ["replyTo": "V10:1:1", "messageID": "message-1@example.com", "body": "Hello"]
            let original = replyService(
                fixture,
                remote: remote,
                recipients: ["other@example.net", alias.uppercased()],
                aliases: [alias]
            )
            let preview = try await original.call(tool: "mail_remote_prepare", with: args)
            XCTAssertEqual(preview?.objectValue?["from"], .string(alias))
            let token = try XCTUnwrap(preview?.objectValue?["draftID"])
            let changed = replyService(fixture, remote: remote, recipients: ["other@example.net"], aliases: [alias])
            do {
                _ = try await changed.call(tool: "mail_remote_send", with: ["draftID": token])
                XCTFail("The alias was no longer a recipient")
            } catch MailError.invalidArgument(let message) {
                XCTAssertTrue(message.contains("To or Cc"))
            }
            do {
                _ = try await original.call(tool: "mail_remote_send", with: ["draftID": token])
                XCTFail("The failed preview was reused")
            } catch { XCTAssertEqual(error as? AutomaticMailError, .remoteExpired) }
        }
    }

    func testRestrictedPreviewRejectsConflictingSourcesAndModeOverrides() async throws {
        let fixture = try MailFixture()
        let remote = RemoteMail(smtp: { _, _, _ in XCTFail("Unexpected submission") })
        let client = ClientRecord(id: "paired", name: "test", issuedAt: Date(), isTrusted: true)
        remote.authorize(client, mode: .repliesOnly)
        try remote.configure(account, for: client.id)
        let service = MailService(mailDirectoryURL: fixture.root, remote: remote, automationEnabled: { true }) { call in
            switch call.name {
            case "remoteRecipients", "remoteIdentities": return ["sender@example.org"]
            case "remoteDestination": return ["alice@example.com", "alice@example.com"]
            default: XCTFail(call.name); return []
            }
        }
        try await ToolCallContext.$trustedRecordID.withValue(client.id) {
            let args: [String: Value] = ["replyTo": "V10:1:1", "messageID": "message-1@example.com", "body": "Hello"]
            let prefix = "Message-ID: <message-1@example.com>\nSubject: Hello\n"
            for fields in [
                "", "From: bob@example.com\n", "From: alice@example.com, bob@example.com\n",
                "From: alice@example.com\nReply-To: bob@example.com\n",
            ] {
                try fixture.writeMessage(rowID: 1, mime: prefix + fields + "\nOriginal")
                do {
                    _ = try await service.call(tool: "mail_remote_prepare", with: args)
                    XCTFail("Ambiguous or missing author accepted")
                } catch { XCTAssertEqual(error as? MailActionError, .stale) }
            }
            try fixture.writeMessage(rowID: 1, mime: prefix + "From: alice@example.com\n\nOriginal")
            let preview = try await service.call(tool: "mail_remote_prepare", with: args)
            let token = try XCTUnwrap(preview?.objectValue?["draftID"])
            var override = args
            override["mode"] = "unrestricted"
            do {
                _ = try await service.call(tool: "mail_remote_prepare", with: override)
                XCTFail("Mode accepted in prepare")
            } catch { XCTAssertEqual(error as? AutomaticMailError, .invalid) }
            do {
                _ = try await service.call(tool: "mail_remote_send", with: ["draftID": token, "mode": "unrestricted"])
                XCTFail("Mode accepted in send")
            } catch { XCTAssertEqual(error as? AutomaticMailError, .invalid) }
            XCTAssertEqual(remote.mode, .repliesOnly)
        }
    }

    func testReplyDigestIncludesSelectedMediaType() throws {
        let metadata = [["Content-Type", "multipart/mixed"]]
        var first = draft
        first.sourceID = "V10:1:1"
        first.sourceDigest = try MailSubmission.replyDigest(mediaType: "text/plain", body: "Same", metadata: metadata)
        var second = first
        try first.validateReply(second)
        second.sourceDigest = try MailSubmission.replyDigest(mediaType: "text/html", body: "Same", metadata: metadata)
        XCTAssertNotEqual(first.sourceDigest, second.sourceDigest)
        XCTAssertThrowsError(try first.validateReply(second))
    }

    func testSingleAuthorMailbox() {
        let address = "alice@example.com"
        XCTAssertTrue(MailPolicy.matchesMailbox(address, address: address))
        XCTAssertTrue(MailPolicy.matchesMailbox("\"Doe, Alice\" <alice@example.com>", address: address))
        XCTAssertFalse(MailPolicy.matchesMailbox(nil, address: address))
        for field in ["bob@example.com", "bob@example.com, Alice <alice@example.com>", "A <b@c> <alice@example.com>"] {
            XCTAssertFalse(MailPolicy.matchesMailbox(field, address: address))
        }
    }

    func testVerificationOnlyStopsAfterRejectedLogin() {
        var reply = draft
        reply.sentCopyPlan = .verifyOnly
        reply.applyPreflight(.init(session: "loginRejected", sent: "notFiled", sentReason: "login.rejected"))
        XCTAssertFalse(reply.checkSent)
        XCTAssertEqual(reply.reconcile(.init()).sentReason, "login.rejected")
    }

    private func sentHeader(_ flags: String, tag: Int) -> String {
        let id = MailMIME.outgoingID(from: draft.sender, id: draft.outgoingUUID)
        let header = "Message-ID: <\(id)>\n\n"
        return "* 1 FETCH (UID 7 FLAGS (\(flags)) BODY[HEADER.FIELDS (MESSAGE-ID)] {\(header.utf8.count + 2)}\n"
            + header + ")\nM\(tag) OK fetched"
    }

    func testReadOnlyFolderVerifiesDelayedProviderCopy() async {
        var reply = draft
        reply.sentCopyPlan = .attemptAfterAcceptance
        reply.applyPreflight(.init(sent: "readable", insertAllowed: false))
        XCTAssertTrue(reply.checkSent)
        XCTAssertFalse(reply.fileSent)
        let wire = Script(
            listing + "* SEARCH\nM4 OK none\n* SEARCH\nM5 OK none\n* SEARCH 7\nM6 OK found\n"
                + sentHeader("\\Seen", tag: 7)
        )
        let settings = MailIMAP.Settings(
            host: "imap.example.org",
            fileSent: reply.fileSent,
            markAnswered: false,
            verifySent: reply.checkSent
        )
        let result = await MailIMAP.perform(
            settings: settings,
            account: account,
            draft: reply,
            bytes: message,
            allowed: { true },
            connect: { _, _ in wire }
        )
        XCTAssertEqual(reply.reconcile(result).sent, "matchingIDFound")
        XCTAssertEqual(result.verification, "verified")
        let commands = await wire.writes.map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(commands.filter { $0.contains("UID FETCH") }.count, 1)
        XCTAssertFalse(commands.contains { $0.contains(" APPEND ") })
    }

    func testInterruptedReadBackDoesNotReportMissingCopy() async {
        let wire = Script(listing + "* SEARCH\nM4 OK none\n* SEARCH\nM5 OK none\n* SEARCH 7\nM6 OK found")
        var client = MailIMAP(wire: wire, allowed: { true })
        let settings = MailIMAP.Settings(
            host: "imap.example.org",
            fileSent: false,
            markAnswered: false,
            verifySent: true
        )
        let result = await client.run(settings: settings, account: account, draft: draft, bytes: message)
        XCTAssertEqual(result.sentCount, 1)
        XCTAssertEqual(result.sent, "verificationUnconfirmed")
        XCTAssertEqual(result.verification, "unconfirmed")
    }

    func testMissingFlagsCannotVerifySentCopy() async {
        let rows = listing + "* SEARCH 7\nM4 OK found\n* SEARCH 7\nM5 OK found\n"
        let header = sentHeader("", tag: 6).replacingOccurrences(of: " FLAGS ()", with: "")
        let (result, _) = await run(rows + header, sent: true)
        XCTAssertEqual(result.sent, "verificationUnconfirmed")
        XCTAssertEqual(result.verification, "unconfirmed")
    }

    func testDeletedSentCopyIsNotVerifiedOrReplaced() async {
        let rows = listing + "* SEARCH 7\nM4 OK found\n* SEARCH 7\nM5 OK found\n"
        let (result, commands) = await run(rows + sentHeader("\\Seen \\Deleted", tag: 6), sent: true)
        XCTAssertEqual(result.verification, "markedDeleted")
        XCTAssertFalse(commands.contains { $0.contains(" APPEND ") })
    }

    func testSuccessfulAppendIsReadBackOnce() async {
        let rows = listing + none + "M6 OK stored\n* SEARCH 7\nM7 OK found\n"
        let (result, commands) = await run(rows + sentHeader("", tag: 8), sent: true)
        XCTAssertEqual(result.sent, "appended")
        XCTAssertEqual(result.verification, "verified")
        XCTAssertEqual(commands.filter { $0.contains(" APPEND ") }.count, 1)
        XCTAssertEqual(commands.filter { $0.contains("UID FETCH") }.count, 1)
    }

    func testReadOnlySentVerificationRequiresOneExactHeader() async {
        let id = MailMIME.outgoingID(from: draft.sender, id: draft.outgoingUUID)
        for (actual, status) in [(id, "verified"), ("wrong@example.org", "headerMismatch")] {
            let header = "Message-ID: <\(actual)>\n\n"
            let wire = Script(
                listing + "* SEARCH 7\nM4 OK found\n* SEARCH 7\nM5 OK found\n"
                    + "* 1 FETCH (UID 7 FLAGS () BODY[HEADER.FIELDS (MESSAGE-ID)] {\(header.utf8.count + 2)}\n"
                    + header + ")\nM6 OK fetched"
            )
            var client = MailIMAP(wire: wire, allowed: { true })
            let settings = MailIMAP.Settings(
                host: "imap.example.org",
                fileSent: false,
                markAnswered: false,
                verifySent: true
            )
            let result = await client.run(settings: settings, account: account, draft: draft, bytes: message)
            XCTAssertEqual(result.verification, status)
            let commands = await wire.writes.map { String(decoding: $0, as: UTF8.self) }
            XCTAssertTrue(commands.last?.contains("BODY.PEEK") == true)
            XCTAssertFalse(commands.contains { $0.contains(" APPEND ") })
        }
    }

    func testVerifyOnlyNeverAppendsMissingCopy() async {
        let wire = Script(listing + "* SEARCH\nM4 OK none\n* SEARCH\nM5 OK none\n* SEARCH\nM6 OK none")
        let settings = MailIMAP.Settings(
            host: "imap.example.org",
            fileSent: false,
            markAnswered: false,
            verifySent: true
        )
        let result = await MailIMAP.perform(
            settings: settings,
            account: account,
            draft: draft,
            bytes: message,
            allowed: { true },
            connect: { _, _ in wire }
        )
        XCTAssertEqual(result.verification, "notFound")
        let commands = await wire.writes.map { String(decoding: $0, as: UTF8.self) }
        XCTAssertFalse(commands.contains { $0.contains(" APPEND ") })
    }

    func testAmbiguousSentReadBackNeverAppends() async {
        let (result, commands) = await run(listing + "* SEARCH 7 8\nM4 OK found\n* SEARCH 7 8\nM5 OK found", sent: true)
        XCTAssertEqual(result.verification, "ambiguous")
        XCTAssertFalse(commands.contains { $0.contains(" APPEND ") })
    }

    func testIMAPAppendOnlyAfterTwoEmptySearchesAndContinuation() async {
        let (result, commands) = await run(listing + none + "M6 OK stored\n* SEARCH 77\nM7 OK counted", sent: true)
        XCTAssertEqual(result.sent, "appended")
        XCTAssertEqual(result.sentCount, 1)
        XCTAssertEqual(result.sentFolderName, "Sent Messages")
        XCTAssertEqual(commands.count, 9)
        XCTAssertEqual(result.verification, "unconfirmed")
        XCTAssertTrue(commands.contains("M3 EXAMINE \"Sent Messages\"\r\n"))
        XCTAssertTrue(commands.contains("M6 APPEND \"Sent Messages\" (\\Seen) {\(message.count)}\r\n"))
        XCTAssertTrue(commands.contains(String(decoding: message, as: UTF8.self) + "\r\n"))
    }

    func testReadOnlyRightsAndFolderMetadata() async {
        for rights in ["li", "lr"] {
            let input =
                "M1 OK [CAPABILITY IMAP4rev1 ACL] in\n"
                + "* LIST (\\Sent) \"/\" \"Sent Messages\"\nM2 OK listed\n"
                + "* MYRIGHTS \"Sent Messages\" \(rights)\nM3 OK rights\nM4 OK open\n* SEARCH\nM5 OK done"
            let wire = Script(input)
            var imap = MailIMAP(wire: wire, allowed: { true })
            let settings = MailIMAP.Settings(host: "imap.example.org", fileSent: true, markAnswered: false)
            let result = await imap.run(settings: settings, account: account, draft: draft, bytes: nil)
            XCTAssertEqual(result.sent, "readable")
            XCTAssertEqual(result.sentFolderSource, "specialUseAttribute")
            XCTAssertEqual(result.insertAllowed, rights == "li")
            let commands = await wire.writes.map { String(decoding: $0, as: UTF8.self) }
            XCTAssertFalse(commands.contains { $0.contains(" APPEND ") || $0.contains(" STORE ") })
        }
        XCTAssertEqual(MailIMAP.displayFolder("B&APw-ro"), "Büro")
    }

    func testAlreadyAnsweredDoesNotWriteFlags() async {
        let input = fetch("source@example.org").replacingOccurrences(
            of: "UID 42 BODY",
            with: "UID 42 FLAGS (\\Seen \\Answered) BODY"
        )
        let (result, commands) = await run(input, answered: true)
        XCTAssertEqual(result.wasAnswered, true)
        XCTAssertEqual(result.answered, "alreadyMarked")
        XCTAssertFalse(commands.contains { $0.contains(" STORE ") })
    }

    func testExplicitUnansweredFlagThenVerifiedChange() async {
        let input = fetch("source@example.org").replacingOccurrences(
            of: "UID 42 BODY",
            with: "UID 42 FLAGS (\\Seen) BODY"
        )
        let (result, commands) = await run(input + "M5 OK stored\n* SEARCH 42\nM6 OK confirmed", answered: true)
        XCTAssertEqual(result.wasAnswered, false)
        XCTAssertEqual(result.answered, "marked")
        XCTAssertEqual(commands.filter { $0.contains(" STORE ") }.count, 1)
    }

    func testCountFailureCannotUndoAnAcknowledgedAppend() async {
        let (result, commands) = await run(listing + none + "M6 OK stored\nM7 NO count unavailable", sent: true)
        XCTAssertEqual(result.sent, "appended")
        XCTAssertNil(result.sentCount)
        XCTAssertEqual(commands.filter { $0.contains(" APPEND ") }.count, 1)
    }

    func testIMAPNoRetryWhenAppendAcknowledgmentLost() async {
        let (result, commands) = await run(listing + none, sent: true, answered: true)
        XCTAssertEqual(result.sent, "unconfirmed")
        XCTAssertEqual(commands.filter { $0.contains(" APPEND ") }.count, 1)
        XCTAssertEqual(commands.count, 7)
    }

    func testIMAPExistingDelayedOrAmbiguousCopyIsNeverAppended() async {
        for suffix in ["* SEARCH 12\nM4 OK found", "* SEARCH\nM4 OK none\n* SEARCH 12 13\nM5 OK found"] {
            let (result, commands) = await run(listing + suffix, sent: true)
            XCTAssertEqual(result.sent, "verificationUnconfirmed")
            XCTAssertEqual(result.verification, "unconfirmed")
            XCTAssertFalse(commands.contains { $0.contains(" APPEND ") })
        }
        let (unknown, commands) = await run("M1 OK in\nM2 OK none", sent: true)
        XCTAssertEqual(unknown.sent, "noUniqueSentFolder")
        XCTAssertEqual(commands.count, 2)
    }

    private func fetch(_ id: String, uid: Int = 42) -> String {
        let header = "Message-ID: <\(id)>\n\n"
        return "M1 OK in\nM2 OK open\n* SEARCH 42\nM3 OK found\n"
            + "* 7 FETCH (UID \(uid) BODY[HEADER.FIELDS (MESSAGE-ID)] {\(header.utf8.count + 2)}\n"
            + header + ")\nM4 OK header\n"
    }

    func testIMAPAnswerRequiresExactHeaderAndVerifiesFlag() async {
        for flags in [" 42", ""] {
            let (result, commands) = await run(
                fetch("source@example.org") + "M5 OK stored\n* SEARCH\(flags)\nM6 OK confirmed",
                answered: true
            )
            XCTAssertTrue(commands.contains("M5 UID STORE 42 +FLAGS.SILENT (\\Answered)\r\n"))
            XCTAssertEqual(result.answered, flags.isEmpty ? "unconfirmed" : "marked")
        }
        for response in [
            fetch("wrong@example.org"), fetch("source@example.org", uid: 43),
            "M1 OK in\nM2 OK selected\n* SEARCH 42 43\nM3 OK found",
        ] {
            let (result, commands) = await run(response, answered: true)
            XCTAssertNotEqual(result.answered, "marked")
            XCTAssertFalse(commands.contains { $0.contains(" STORE ") })
        }
    }

    func testIMAPNestedUnicodeMailboxAndServerDelimiter() async throws {
        XCTAssertEqual(try MailIMAP.mailboxName("A & B"), "A &- B")
        XCTAssertEqual(try MailIMAP.mailboxName("台北/日本語"), "&U,BTFw-/&ZeVnLIqe-")
        let nested = RemoteMail.Draft(
            sender: draft.sender,
            recipient: draft.recipient,
            subject: draft.subject,
            body: draft.body,
            original: [
                .string("account"), .strings(["Inbox", "Büro"]),
                .string("7"), .string("source@example.org"),
            ],
            messageID: draft.messageID,
            author: draft.author
        )
        let wire = Script("M1 OK in\n* LIST (\\Noselect) \".\" \"\"\nM2 OK listed\nM3 OK open\n* SEARCH\nM4 OK none")
        var imap = MailIMAP(wire: wire, allowed: { true })
        let result = await imap.run(
            settings: .init(host: "imap.example.org", fileSent: false, markAnswered: true),
            account: account,
            draft: nested,
            bytes: message
        )
        let commands = await wire.writes.map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(commands.dropFirst(2).first, "M3 SELECT \"Inbox.B&APw-ro\"\r\n")
        XCTAssertEqual(result.answered, "noUniqueMatch")
    }

    func testIMAPSentAndAnsweredAreIndependentAfterSubmission() async throws {
        let wire = Script(
            "M1 OK in\nM2 NO cannot open folder\nM3 OK inbox\n"
                + "* SEARCH 42\nM4 OK found\n* 7 FETCH (BODY[HEADER.FIELDS (MESSAGE-ID)] {36}\n"
                + "Message-ID: <source@example.org>\n\n UID 42)\nM5 OK header\n"
                + "M6 OK stored\n* SEARCH 42\nM7 OK verified"
        )
        var imap = MailIMAP(wire: wire, allowed: { true })
        let settings = MailIMAP.Settings(
            host: "imap.example.org",
            fileSent: true,
            markAnswered: true,
            sentFolder: "Sent",
            username: "separate"
        )
        let result = await imap.run(settings: settings, account: account, draft: draft, bytes: message)
        let commands = await wire.writes.map { String(decoding: $0, as: UTF8.self) }
        XCTAssertTrue(commands.first?.hasPrefix("M1 LOGIN \"separate\" ") == true)
        XCTAssertEqual(result.sent, "rejected")
        XCTAssertEqual(result.answered, "marked")
    }

    func testSentSearchExplicitCountAndMissingResultFallback() async {
        let start =
            "M1 OK [CAPABILITY IMAP4rev1 ESEARCH] in\n"
            + "* LIST (\\Sent) \"/\" Sent\nM2 OK listed\n* 2 EXISTS\nM3 OK opened\n"
        let counts =
            "* ESEARCH (TAG \"M4\") UID COUNT 0\nM4 OK none\n"
            + "* ESEARCH (TAG \"M5\") UID COUNT 0\nM5 OK none\n+ go\nM6 OK stored"
        let (filed, writes) = await run(start + counts, sent: true)
        XCTAssertEqual(filed.sent, "appended")
        XCTAssertTrue(writes.contains { $0.contains("RETURN (COUNT)") })
        let classic = listing.replacingOccurrences(of: "M3 OK", with: "* 2 EXISTS\nM3 OK")
        let (fallback, commands) = await run(
            classic + "M4 OK none\n* SEARCH 12 13\nM5 OK checked\n"
                + "* SEARCH 14\nM6 OK now-present",
            sent: true
        )
        XCTAssertEqual(fallback.sent, "verificationUnconfirmed")
        XCTAssertTrue(commands.contains { $0.contains("SEARCH NOT HEADER") })
        XCTAssertFalse(commands.contains { $0.contains(" APPEND ") })
    }

    func testNoAppendAfterAmbiguousOrUnrelatedSearch() async {
        for suffix in [
            "M4 OK missing", "* ESEARCH (TAG \"wrong\") UID COUNT 0\nM4 OK done",
            "* SEARCH malformed\nM4 OK done",
        ] {
            let (result, writes) = await run(listing + suffix, sent: true)
            XCTAssertEqual(result.sent, "notFiled")
            XCTAssertTrue(result.sentReason?.hasPrefix("searchSent.") == true)
            XCTAssertFalse(writes.contains { $0.contains(" APPEND ") })
        }
    }

    func testRejectedLoginIsNotRetriedForTheOtherOperation() async {
        let wire = Script("M1 NO [UNAVAILABLE] private server detail")
        let settings = MailIMAP.Settings(host: "imap.example.org", fileSent: true, markAnswered: true)
        let result = await MailIMAP.perform(
            settings: settings,
            account: account,
            draft: draft,
            bytes: nil,
            allowed: { true },
            connect: { _, _ in wire }
        )
        XCTAssertEqual(result.sentReason, "login.unavailable")
        XCTAssertEqual(result.answeredReason, "login.skippedAfterRejection")
        let writes = await wire.writes
        XCTAssertEqual(writes.count, 1)
    }

    func testIMAPPreflightHandlesLiteralNamesWithoutWrites() async {
        let copy = Script(
            "M1 OK [CAPABILITY IMAP4rev1 SPECIAL-USE] in\n"
                + "* LIST (\\Drafts) \"/\" {6}\nDrafts\n"
                + "* LIST (\\Sent) \"/\" {13}\nSent Messages\nM2 OK listed\n"
                + "M3 OK opened\n* SEARCH\nM4 OK none"
        )
        let original = Script(fetch("source@example.org"))
        let settings = MailIMAP.Settings(host: "imap.example.org", fileSent: true, markAnswered: true)
        let result = await MailIMAP.perform(
            settings: settings,
            account: account,
            draft: draft,
            bytes: nil,
            allowed: { true },
            connect: { _, sent in sent ? copy : original }
        )
        XCTAssertEqual(result.sent, "readable")
        XCTAssertEqual(result.answered, "verified")
        let sentCommands = await copy.writes.map { String(decoding: $0, as: UTF8.self) }
        let sourceCommands = await original.writes.map { String(decoding: $0, as: UTF8.self) }
        XCTAssertTrue(sentCommands.contains("M2 LIST (SPECIAL-USE) \"\" \"*\"\r\n"))
        XCTAssertTrue(sentCommands.contains("M3 EXAMINE \"Sent Messages\"\r\n"))
        XCTAssertTrue(sourceCommands.contains("M2 EXAMINE \"INBOX\"\r\n"))
        for command in sentCommands + sourceCommands {
            XCTAssertFalse(command.contains(" STORE ") || command.contains(" APPEND ") || command.contains(" SELECT "))
        }
    }

    func testIMAPBrokenListDoesNotInterruptFlagUpdate() async {
        let copy = Script("M1 OK authenticated\n* LIST (\\Sent) \"/\" {1000000}\n")
        let original = Script(fetch("source@example.org") + "M5 OK stored\n* SEARCH 42\nM6 OK confirmed")
        let settings = MailIMAP.Settings(host: "imap.example.org", fileSent: true, markAnswered: true)
        let result = await MailIMAP.perform(
            settings: settings,
            account: account,
            draft: draft,
            bytes: message,
            allowed: { true },
            connect: { _, sent in sent ? copy : original }
        )
        XCTAssertEqual(result.sentReason, "sentFolder.invalid")
        XCTAssertEqual(result.answered, "marked")
        XCTAssertNil(result.answeredReason)
    }

    func testIMAPReportsAppendRejectionWithoutServerText() async {
        let (result, _) = await run(listing + none + "M6 NO sensitive server detail", sent: true)
        XCTAssertEqual(result.sent, "rejected")
        XCTAssertEqual(result.sentReason, "append.rejected")
    }

    func testIMAPProfileValidationNamesTheFieldWithoutEchoingCredentials() throws {
        func validate(_ password: String = "test-only", user: String = "", folder: String = "") throws {
            let profile = RemoteMail.SMTPAccount(
                sender: "sender@example.org",
                host: "smtp.example.org",
                port: 587,
                username: "sender@example.org",
                password: password,
                imap: .init(
                    host: "imap.example.org",
                    fileSent: true,
                    markAnswered: true,
                    sentFolder: folder,
                    username: user
                )
            )
            try profile.validate()
        }
        try validate("abcd-efgh-ijkl-mnop")
        for value in ["test–only", "test‑only", "test-only\n", "test\u{200B}only", "test\u{00A0}only"] {
            XCTAssertThrowsError(try validate(value)) {
                XCTAssertEqual($0 as? RemoteMail.ProfileError, .password)
                XCTAssertFalse($0.localizedDescription.contains(value))
            }
        }
        XCTAssertThrowsError(try validate(user: "user\t")) {
            XCTAssertEqual($0 as? RemoteMail.ProfileError, .username)
        }
        XCTAssertThrowsError(try validate(folder: "Sent\n")) {
            XCTAssertEqual($0 as? RemoteMail.ProfileError, .folder)
        }
    }

    func testIMAPRevocationAndLoginFailure() async {
        XCTAssertThrowsError(try MailIMAP.quoted("Inbox\r\nM1 NOOP"))
        let (_, blocked) = await run("", sent: true, allow: false)
        XCTAssertTrue(blocked.isEmpty)
        let (result, commands) = await run("M1 NO denied", sent: true, answered: true)
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(result.sent, "notFiled")
        XCTAssertEqual(result.answered, "notMarked")
    }
}
