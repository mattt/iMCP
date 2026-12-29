import Envelope
import Foundation

enum MailActionError: LocalizedError, CustomStringConvertible, Equatable {
    case disabled, denied, stale, mailbox, sender, replySender, uncertain, incompleteDraft, quoteSettings

    var description: String {
        switch self {
        case .disabled: return "Enable Apple Mail automation in iMCP's Mail settings."
        case .denied: return "Allow iMCP to control Mail in System Settings > Privacy & Security > Automation."
        case .stale: return "Cannot verify the original message in this account and mailbox. Refresh the search."
        case .mailbox: return "No unique destination in the original account. Check Mail's mailbox settings."
        case .sender: return "Choose one enabled sender address from mail_senders_list. No default was substituted."
        case .replySender:
            return
                "Choose a sender from the account that received the original. If To or Cc matches an address on that account, use a matching address."
        case .uncertain: return "Mail could not confirm the change. Check Mail before retrying."
        case .quoteSettings:
            return "Enable quoting all original text in Mail's Composing settings to create a threaded reply."
        case .incompleteDraft:
            return
                "Mail could not verify the draft's sender, text or quote. Inspect the draft in Mail. Nothing was sent."
        }
    }

    var errorDescription: String? { description }
}

enum MailAutomation {
    static let colors = ["red", "orange", "yellow", "green", "blue", "purple", "gray"]

    /// Recheck switches immediately before the script runs, including after any queue delay.
    static func checkAccess(for handler: String, defaults: UserDefaults = .standard) throws {
        let tool: String
        switch handler {
        case "senders": tool = "mail_senders_list"
        case "submitRemote": tool = "mail_remote_send"
        case "remoteDisplayName", "remoteDestination", "remoteSenders", "remoteRecipients", "remoteIdentities":
            tool = "mail_remote_prepare"
        case "moveMessage": tool = "mail_messages_move"
        case "updateMessage": tool = "mail_messages_update"
        default: tool = "mail_compose"
        }
        let disabled = try JSONDecoder().decode(
            Set<String>.self,
            from: defaults.data(forKey: "disabledTools") ?? Data("[]".utf8)
        )
        guard defaults.object(forKey: "isEnabled") as? Bool ?? true,
            defaults.bool(forKey: "mailEnabled"), defaults.bool(forKey: MailService.automationKey),
            !disabled.contains(tool), handler == "senders" || MailService.shared.areWritesEnabled(defaults: defaults)
        else { throw MailActionError.disabled }
    }

    static func run(_ call: NSAppleScript.Subroutine) async throws -> [String] {
        do {
            let result = try await NSAppleScript.execute(source, calling: call) {
                try checkAccess(for: call.name)
            }
            guard result.descriptorType == typeAEList else { throw MailActionError.uncertain }
            return try (0 ..< result.numberOfItems).map {
                guard let value = result.atIndex($0 + 1)?.stringValue else { throw MailActionError.uncertain }
                return value
            }
        } catch let error as NSAppleScript.ExecutionError {
            switch error.number {
            case Int(errAEEventNotPermitted): throw MailActionError.denied
            case 12001: throw MailActionError.stale
            case 12002: throw MailActionError.mailbox
            case 12003: throw call.name == "openReply" ? MailActionError.replySender : MailActionError.sender
            case 12004: throw MailActionError.incompleteDraft
            case 12008: throw MailActionError.quoteSettings
            default: throw MailActionError.uncertain
            }
        }
    }

    /// The RFC header identifies the original, whereas the numeric row is only local to this store.
    static func target(_ record: Envelope.Message, expected: String) throws -> [NSAppleScript.Subroutine.Parameter] {
        guard let raw = record.mailboxURL, let url = URL(string: raw), !url.isFileURL,
            let host = url.host, UUID(uuidString: host) != nil,
            !url.path.isEmpty, expected.contains("@"), expected.utf8.count <= 998,
            !expected.unicodeScalars.contains(
                where: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains
            )
        else { throw MailActionError.stale }
        let path = url.path.split(separator: "/").map(String.init)
        guard !path.isEmpty, !path.contains("."), !path.contains("..") else { throw MailActionError.stale }
        return [.string(host), .strings(path), .string(String(record.id.rowID)), .string(expected)]
    }

    /// Use a configured identity, never the default account. Ambiguity needs an explicit choice.
    static func sender(
        _ requested: String?,
        recipients: [String],
        configured: [String],
        requireRecipientMatch: Bool = false
    ) throws -> String {
        let delivered = Set(recipients.map { $0.lowercased() })
        let matches = configured.filter { delivered.contains($0.lowercased()) }
        let allowed = matches.isEmpty && !requireRecipientMatch ? configured : matches
        let addresses =
            requested.map { choice in
                allowed.filter { $0.caseInsensitiveCompare(choice) == .orderedSame }
            } ?? matches
        guard addresses.count == 1, let address = addresses.first, try Self.addresses(address) == [address] else {
            throw MailActionError.sender
        }
        return address
    }

    static func addresses(_ input: String?) throws -> [String] {
        guard let input, !input.isEmpty else { return [] }
        return try input.split(separator: ",", omittingEmptySubsequences: false).map { item in
            let address = item.trimmingCharacters(in: .whitespaces)
            let parts = address.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts.contains(""), address.utf8.count <= 254,
                !address.unicodeScalars.contains(where: {
                    $0.properties.isWhitespace || $0.properties.isBidiControl
                        || CharacterSet.controlCharacters.contains($0)
                        || "<>():;\"".unicodeScalars.contains($0)
                })
            else { throw MailError.invalidArgument("Use plain email addresses separated by commas.") }
            return address
        }
    }
}

extension MailService {
    var sendersTool: Tool {
        Tool(
            name: "mail_senders_list",
            description:
                "List sender addresses reported by enabled accounts in Apple Mail, including available aliases. With includeTransport, return address, remote transport and last observed login result per sender. This does not test credentials.",
            inputSchema: .object(properties: ["includeTransport": .boolean()], additionalProperties: false),
            annotations: .init(title: "List Mail Senders", readOnlyHint: true, openWorldHint: false)
        ) { args in
            let details = try args.bool("includeTransport") ?? false
            let senders = try await self.runMailScript(.init("senders", []))
            guard details else { return Value.array(senders.map { .string($0) }) }
            let routes = self.remote.routes()
            return Value.array(
                senders.map { address in
                    let auth = routes?[address.lowercased()]
                    let route = auth != nil ? "smtp" : "unavailable"
                    return .object([
                        "address": .string(address), "transport": .string(route),
                        "lastAuthResult": auth.map { .string($0) } ?? .null,
                        "lastSMTPAuthResult": auth.map(Value.string) ?? .null,
                        "lastIMAPAuthResult": self.remote.imapStatus(address).map(Value.string) ?? .null,
                        "authScope": auth == nil ? .null : "SMTP login since local profile setup",
                    ])
                }
            )
        }
    }

    var updateTool: Tool {
        Tool(
            name: "mail_messages_update",
            description: "Set a message's read status or flag in Apple Mail. A color sets the flag.",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "Message @id from mail_messages_search"),
                    "messageID": .string(description: "RFC Message-ID from the original message headers"),
                    "isRead": .boolean(),
                    "isFlagged": .boolean(),
                    "flagColor": .string(enum: MailAutomation.colors.map { .string($0) }),
                ],
                required: ["id", "messageID"],
                additionalProperties: false
            ),
            annotations: .init(title: "Update Mail", readOnlyHint: false, destructiveHint: false, idempotentHint: true)
        ) { arguments in
            let read = try arguments.bool("isRead")
            let flagged = try arguments.bool("isFlagged")
            let color = try arguments.string("flagColor")
            let index = color.flatMap { MailAutomation.colors.firstIndex(of: $0) }
            guard read != nil || flagged != nil || color != nil,
                color == nil || (index != nil && flagged != false),
                Set(arguments.keys).isSubset(of: ["id", "messageID", "isRead", "isFlagged", "flagColor"])
            else { throw MailError.invalidArgument("Specify a read state, flag state or valid non-conflicting color.") }

            let target = try await self.mailTarget(arguments)
            let changes: [NSAppleScript.Subroutine.Parameter] = [
                .boolean(read != nil), .boolean(read ?? false), .boolean(flagged != nil || color != nil),
                .boolean(flagged ?? true), .string(String(index ?? -1)),
            ]
            let result = try await self.runMailScript(.init("updateMessage", target + changes))
            guard result == ["updated"] else { throw MailActionError.uncertain }
            return ["status": "updated"]
        }
    }

    var moveTool: Tool {
        Tool(
            name: "mail_messages_move",
            description:
                "Move a message within its Apple Mail account. Never permanently deletes. Search again after a move.",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "Message @id from mail_messages_search"),
                    "messageID": .string(description: "RFC Message-ID from the original message headers"),
                    "destination": .string(enum: ["archive", "trash", "junk", "inbox"]),
                ],
                required: ["id", "messageID", "destination"],
                additionalProperties: false
            ),
            annotations: .init(title: "Move Mail", readOnlyHint: false, destructiveHint: true)
        ) { arguments in
            guard let destination = try arguments.string("destination"),
                ["archive", "trash", "junk", "inbox"].contains(destination), arguments.count == 3
            else { throw MailError.invalidArgument("Choose archive, trash, junk or inbox.") }
            let target = try await self.mailTarget(arguments)
            let result = try await self.runMailScript(.init("moveMessage", target + [.string(destination)]))
            guard result == ["moved"] else { throw MailActionError.uncertain }
            return ["status": "moved", "destination": destination]
        }
    }

    func mailTarget(_ arguments: [String: Value], key: String = "id") async throws -> [NSAppleScript.Subroutine
        .Parameter]
    {
        guard let raw = try arguments.string(key), let id = Envelope.Message.Identifier(raw),
            let header = try arguments.string("messageID")
        else { throw MailError.invalidArgument("Provide the original @id and RFC messageID.") }
        let expected = header.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        let record = try await withStore { store in try await store.record(for: id) }
        if let indexed = record.messageID, indexed.contains("@"),
            indexed.trimmingCharacters(in: CharacterSet(charactersIn: "<>")) != expected
        {
            throw MailActionError.stale
        }
        return try MailAutomation.target(record, expected: expected)
    }

    func openDraft(_ composition: MailComposition, arguments: [String: Value]) async throws -> Value {
        _ = try composition.url
        let requested = try arguments.string("sender")
        let body = composition.body ?? ""
        guard body.utf8.count <= 256 * 1024, !body.contains("\0"),
            Set(arguments.keys).isSubset(of: ["to", "cc", "bcc", "subject", "body", "sender", "replyTo", "messageID"])
        else { throw MailError.invalidArgument("Check the draft fields and limit body to 256 KiB.") }
        let call: NSAppleScript.Subroutine
        let sender: String
        if arguments["replyTo"] != nil {
            guard composition.to == nil, composition.cc == nil, composition.bcc == nil, composition.subject == nil
            else { throw MailError.invalidArgument("Mail supplies the recipient and subject of a reply.") }
            let target = try await mailTarget(arguments, key: "replyTo")
            let recipients = try await runMailScript(.init("originalRecipients", target))
            let identities = try await runMailScript(.init("originalSenders", target))
            do {
                sender = try MailAutomation.sender(requested, recipients: recipients, configured: identities)
            } catch MailActionError.sender {
                throw MailActionError.replySender
            }
            call = .init("openReply", target + [.string(sender), .string(body)])
        } else {
            guard requested != nil, arguments["messageID"] == nil else { throw MailActionError.sender }
            let to = try MailAutomation.addresses(composition.to)
            let cc = try MailAutomation.addresses(composition.cc)
            let bcc = try MailAutomation.addresses(composition.bcc)
            sender = try await MailAutomation.sender(
                requested,
                recipients: [],
                configured: runMailScript(.init("senders", []))
            )
            call = .init(
                "openDraft",
                [
                    .string(sender), .strings(to), .strings(cc), .strings(bcc), .string(composition.subject ?? ""),
                    .string(body),
                ]
            )
        }
        let result = try await runMailScript(call)
        if arguments["replyTo"] != nil, result == ["reviewRequired"] {
            return [
                "status": "reviewRequired", "sender": .string(sender), "sent": false,
                "bodyInserted": false,
                "warning": "Reply opened without your text. Complete it in Mail. Do not retry.",
            ]
        }
        guard result == ["draft"] else { throw MailActionError.incompleteDraft }
        return ["status": "opened", "sender": .string(sender), "sent": false]
    }
}

extension MailAutomation {
    static let source = """
        on senders()
            set foundAddresses to {}
            tell application "/System/Applications/Mail.app"
                repeat with acct in (every account whose enabled is true)
                    set foundAddresses to foundAddresses & (email addresses of acct)
                end repeat
            end tell
            return foundAddresses
        end senders

        on original(accountID, boxPath, rowID, expectedID)
            tell application "/System/Applications/Mail.app"
                set matches to every account whose id is accountID and enabled is true
                if (count matches) is not 1 then error number 12001
                set boxRef to item 1 of matches
                repeat with componentName in boxPath
                    set boxName to contents of componentName
                    set matches to every mailbox of boxRef whose name is boxName
                    if (count matches) is not 1 then error number 12001
                    set boxRef to item 1 of matches
                end repeat
                set localID to rowID as integer
                set matches to every message of boxRef whose id is localID
                if (count matches) is not 1 then error number 12001
                set msg to item 1 of matches
                set actualID to message id of msg
                considering case, diacriticals, punctuation, white space
                    if actualID is not expectedID and actualID is not ("<" & expectedID & ">") then error number 12001
                end considering
                if deleted status of msg then error number 12001
                return msg
            end tell
        end original

        on remoteDisplayName(fromAddress)
            tell application "/System/Applications/Mail.app"
                set namesFound to {}
                repeat with acct in (every account whose enabled is true)
                    if fromAddress is in (email addresses of acct) then
                        set accountName to full name of acct
                        if accountName is missing value then return {}
                        set end of namesFound to accountName as text
                    end if
                end repeat
                return namesFound
            end tell
        end remoteDisplayName

        on remoteSenders()
            return my senders()
        end remoteSenders

        on remoteIdentities(accountID, boxPath, rowID, expectedID)
            return my originalSenders(accountID, boxPath, rowID, expectedID)
        end remoteIdentities

        on remoteRecipients(accountID, boxPath, rowID, expectedID)
            return my originalRecipients(accountID, boxPath, rowID, expectedID)
        end remoteRecipients

        on remoteDestination(accountID, boxPath, rowID, expectedID)
            set msg to my original(accountID, boxPath, rowID, expectedID)
            tell application "/System/Applications/Mail.app"
                set authorAddress to extract address from (sender of msg)
                set replyLine to reply to of msg
                if replyLine is missing value or replyLine is "" then return {authorAddress, authorAddress}
                return {authorAddress, extract address from replyLine}
            end tell
        end remoteDestination

        on originalSenders(accountID, boxPath, rowID, expectedID)
            set msg to my original(accountID, boxPath, rowID, expectedID)
            tell application "/System/Applications/Mail.app"
                return email addresses of account of mailbox of msg
            end tell
        end originalSenders

        on originalRecipients(accountID, boxPath, rowID, expectedID)
            set msg to my original(accountID, boxPath, rowID, expectedID)
            tell application "/System/Applications/Mail.app"
                return (address of every to recipient of msg) & (address of every cc recipient of msg)
            end tell
        end originalRecipients

        on updateMessage(accountID, boxPath, rowID, expectedID, changeRead, readValue, changeFlag, flagValue, colorCode)
            set msg to my original(accountID, boxPath, rowID, expectedID)
            set idx to colorCode as integer
            tell application "/System/Applications/Mail.app"
                if changeFlag then
                    if (flagged status of msg) is not flagValue then set flagged status of msg to flagValue
                    if idx ≥ 0 then set flag index of msg to idx
                end if
                if changeRead then set read status of msg to readValue
                if changeRead and (read status of msg) is not readValue then error number 12005
                if changeFlag and (flagged status of msg) is not flagValue then error number 12005
                if idx ≥ 0 and (flag index of msg) is not idx then error number 12005
            end tell
            return {"updated"}
        end updateMessage

        on moveMessage(accountID, boxPath, rowID, expectedID, destinationName)
            set msg to my original(accountID, boxPath, rowID, expectedID)
            tell application "/System/Applications/Mail.app"
                set acct to account of mailbox of msg
                if (id of acct) is not accountID then error number 12001
                set candidates to {}
                if destinationName is "archive" then
                    -- Mail has no archive property. Only accept one recognizable archive.
                    repeat with m in (every mailbox of acct)
                        if (name of m) is in {"Archive", "Archives", "Archiv", "All Mail", "Alle Nachrichten"} then
                            set end of candidates to contents of m
                        else if (name of m) is in {"[Gmail]", "[Google Mail]"} then
                            repeat with childBox in (every mailbox of m)
                                if (name of childBox) is in {"All Mail", "Alle Nachrichten"} then set end of candidates to contents of childBox
                            end repeat
                        end if
                    end repeat
                else
                    if destinationName is "trash" then
                        set specialBox to trash mailbox
                    else if destinationName is "junk" then
                        set specialBox to junk mailbox
                    else if destinationName is "inbox" then
                        set specialBox to inbox
                    else
                        error number 12002
                    end if
                    repeat with m in (every mailbox of specialBox)
                        if (id of account of m) is accountID then set end of candidates to contents of m
                    end repeat
                end if
                if (count candidates) is not 1 then error number 12002
                set targetBox to item 1 of candidates
                if (id of account of targetBox) is not accountID then error number 12002
                set sourceBox to mailbox of msg
                if sourceBox is targetBox then error number 12002
                set localID to rowID as integer
                set originalHeader to message id of msg
                if (count (every message of targetBox whose message id is originalHeader)) > 0 then error number 12002
                set msg to my original(accountID, boxPath, rowID, expectedID)
                move msg to targetBox
                repeat 12 times
                    delay 0.25
                    if (count (every message of sourceBox whose id is localID and deleted status is false)) is 0 then
                        if (count (every message of targetBox whose message id is originalHeader)) > 0 then return {"moved"}
                    end if
                end repeat
                error number 12005
            end tell
        end moveMessage

        on checkDraft(draftRef, fromAddress, bodyText)
            tell application "/System/Applications/Mail.app"
                set sender of draftRef to fromAddress
                set visible of draftRef to true
                set actualSender to extract address from (sender of draftRef)
                if actualSender is not fromAddress then error number 12004
                if bodyText is not "" and (content of draftRef as text) does not start with bodyText then error number 12004
                return {"draft"}
            end tell
        end checkDraft

        on openDraft(fromAddress, toList, ccList, bccList, subjectText, bodyText)
            if fromAddress is not in my senders() then error number 12003
            tell application "/System/Applications/Mail.app"
                set draftRef to make new outgoing message with properties {visible:false, sender:fromAddress, subject:subjectText, content:bodyText}
                tell draftRef
                    repeat with addr in toList
                        make new to recipient at end of to recipients with properties {address:(contents of addr)}
                    end repeat
                    repeat with addr in ccList
                        make new cc recipient at end of cc recipients with properties {address:(contents of addr)}
                    end repeat
                    repeat with addr in bccList
                        make new bcc recipient at end of bcc recipients with properties {address:(contents of addr)}
                    end repeat
                end tell
            end tell
            return my checkDraft(draftRef, fromAddress, bodyText)
        end openDraft

        on openReply(accountID, boxPath, rowID, expectedID, fromAddress, bodyText)
            if fromAddress is not in my senders() then error number 12003
            set msg to my original(accountID, boxPath, rowID, expectedID)
            tell application "/System/Applications/Mail.app"
                -- Keep Mail's reply headers. Do not silently substitute a new conversation.
                if fromAddress is not in (email addresses of account of mailbox of msg) then error number 12003
                if not (quote original message and include all original message text) then error number 12008
                set draftRef to reply msg with opening window
                set sender of draftRef to fromAddress
                set actualSender to extract address from (sender of draftRef)
                if actualSender is not fromAddress then error number 12004
                set quoted to ""
                repeat 10 times
                    try
                        set quoted to content of draftRef as string
                    on error
                        return {"reviewRequired"}
                    end try
                    if (count of words of quoted) > 0 then exit repeat
                    delay 0.1
                end repeat
                -- Some versions of Mail show a rich-text quote but return no scriptable content.
                -- Do not overwrite that quote or invite the client to create another reply.
                if (count of words of quoted) is 0 then return {"reviewRequired"}
                -- Edit only the leading blank line provided by Mail. Replacing the whole
                -- text storage flattens nested quotes and may extend the first quote.
                if bodyText is not "" then
                    try
                        set initialBreak to character 1 of quoted
                        if initialBreak is not linefeed and initialBreak is not return then return {"reviewRequired"}
                        set character 1 of content of draftRef to bodyText & linefeed & initialBreak
                    on error
                        set visible of draftRef to true
                        error number 12004
                    end try
                end if
                set outcome to my checkDraft(draftRef, fromAddress, bodyText)
                considering case, diacriticals, punctuation, white space
                    if (content of draftRef as text) does not end with quoted then error number 12004
                end considering
                return outcome
            end tell
        end openReply
        """
}
