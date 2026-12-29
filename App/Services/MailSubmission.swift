import CryptoKit
import Envelope
import Foundation
import MailSMTP

enum MailSubmission {
    static func replyDigest(mediaType: String, body: String, metadata: [[String]]) throws -> Data {
        let snapshot = [[mediaType, body]] + metadata
        return Data(SHA256.hash(data: try JSONEncoder().encode(snapshot)))
    }

    static func sendSMTP(
        endpoint: String,
        username: String,
        password: String,
        sender: String,
        recipient: String,
        data: Data
    ) throws {
        try Task.checkCancellation()
        let accepted = data.withUnsafeBytes { buffer in
            mailSubmit(
                endpoint,
                username,
                password,
                sender,
                recipient,
                buffer.bindMemory(to: UInt8.self).baseAddress,
                buffer.count
            )
        }
        switch accepted {
        case MailAccepted.rawValue: return
        case MailAuthenticationFailed.rawValue: throw AutomaticMailError.authenticationFailed
        case MailConfigurationFailed.rawValue: throw AutomaticMailError.transportConfiguration
        case MailRejected.rawValue: throw AutomaticMailError.smtpRejected
        case MailConnectionFailed.rawValue: throw AutomaticMailError.connectionFailed
        default: throw AutomaticMailError.unknown
        }
    }
}

extension MailService {
    var prepareRemoteTool: Tool {
        Tool(
            name: "mail_remote_prepare",
            description:
                "Prepare a remote email in memory for exactly one recipient. CC and BCC are not supported. For a reply pass replyTo and messageID. Show the complete preview including actual recipient, sender, subject and quote to the user. Ask for explicit approval in chat. Does not open Mail drafts or send.",
            inputSchema: .object(
                properties: [
                    "checkIMAP": .boolean(
                        description:
                            "Opt in to a read-only check of configured folders and source ID. Does not verify write permission."
                    ),
                    "transport": .string(
                        description: "Require this transport or fail without a preview.",
                        enum: ["smtp"]
                    ),
                    "to": .string(description: "One plain recipient for a new message"),
                    "sender": .string(
                        description:
                            "Enabled sender. Omit for an unambiguous reply. Without Mac confirmation, a reply must use an original To or Cc address."
                    ),
                    "subject": .string(description: "New message only"),
                    "body": .string(description: "New text only"),
                    "replyTo": .string(description: "Original @id from mail_messages_search"),
                    "messageID": .string(description: "Original RFC Message-ID for a reply"),
                ],
                required: ["body"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Prepare Remote Mail",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: true
            )
        ) { args in
            guard self.automationEnabled() else { throw MailActionError.disabled }
            let grant = try self.remote.access()
            var inputs = args
            let check = try inputs.bool("checkIMAP") ?? false
            inputs.removeValue(forKey: "checkIMAP")
            var draft = try await self.preparedMail(inputs, grant: grant)
            var output: [String: Value] = [
                "draftID": .string(draft.id.uuidString), "sender": .string(draft.sender),
                "to": .string(draft.recipient),
                "subject": .string(draft.subject), "text": .string(draft.body), "sent": false,
                "requiresMacConfirmation": .bool(!grant.unattended),
                "status": "preview", "expiresInSeconds": 600,
                "transport": "smtp",
            ]

            output["messageID"] = .string(MailMIME.outgoingID(from: draft.sender, id: draft.outgoingUUID))
            output["recipientName"] = draft.recipientName.map(Value.string) ?? .null
            output["senderName"] = draft.displayName.map(Value.string) ?? .null
            if draft.displayName == nil {
                output["senderNameReason"] = .string(
                    draft.nameUnavailable
                        ? "Mail returned no usable name. Set Display name in the local SMTP profile."
                        : "Address only. Set Display name in the local SMTP profile to include a name."
                )
            }
            output["from"] = .string(draft.displayName.map { $0 + " <" + draft.sender + ">" } ?? draft.sender)
            output["charset"] = "utf-8"
            output["contentTransferEncoding"] = "base64"
            output["contentType"] = "multipart/alternative"
            if check {
                let account = try self.remote.smtpAccount(draft.sender, grant: grant)
                guard account.imap != nil else {
                    throw MailError.invalidArgument("No IMAP profile for this sender.")
                }
                let result = await self.mailboxActions(account, draft, nil, grant)
                draft.applyPreflight(result)
                output["imapCheck"] = result.previewStatus
            }
            output["sentCopyPlan"] = .string(draft.sentCopyPlan.rawValue)
            output["answeredPlan"] = .string(draft.answeredPlan.rawValue)
            try self.remote.insert(draft, grant: grant)
            if let author = draft.author {
                output["originalAuthor"] = .string(author)
                output["replyToDiffersFromAuthor"] = .bool(author != draft.recipient)
            }
            return Value.object(output)
        }
    }

    func preparedMail(_ args: [String: Value], grant: RemoteMail.Grant) async throws -> RemoteMail.Draft {
        guard
            Set(args.keys).isSubset(of: ["sender", "to", "subject", "body", "replyTo", "messageID", "transport"]),
            let body = try args.string("body")
        else { throw AutomaticMailError.invalid }
        let requested = try args.string("sender")
        var sourceDigest: Data?
        var target: [NSAppleScript.Subroutine.Parameter]?
        var original: MailMIME.Original?
        let sender: String
        let recipient: String
        let subject: String
        if let reply = try args.string("replyTo") {
            guard args["subject"] == nil, args["to"] == nil, let id = Envelope.Message.Identifier(reply),
                let expected = try args.string("messageID")
            else { throw AutomaticMailError.invalid }
            let params = try await mailTarget(args, key: "replyTo")
            let recipients = try await runMailScript(.init("remoteRecipients", params))
            let identities = try await runMailScript(.init("remoteIdentities", params))
            do {
                sender = try MailAutomation.sender(
                    requested,
                    recipients: recipients,
                    configured: identities,
                    requireRecipientMatch: grant.unattended
                )
            } catch {
                guard grant.unattended else { throw MailActionError.replySender }
                throw MailError.invalidArgument(
                    "A reply without Mac confirmation needs a sending identity matching an original To or Cc address. Open the original in Mail and check From. Do not retry as a new message."
                )
            }
            let addresses = try await runMailScript(.init("remoteDestination", params))
            guard addresses.count == 2 else { throw MailActionError.stale }
            let author = try MailPolicy.address(addresses[0])
            recipient = try MailPolicy.address(addresses[1])
            let content = try await withStore { store in try await store.content(for: id) }
            guard let header = content.messageID,
                header == expected.trimmingCharacters(in: CharacterSet(charactersIn: "<>")),
                !content.body.isEmpty
            else { throw AutomaticMailError.quote }
            for name in ["message-id", "from", "reply-to", "subject"] {
                guard content.headers.filter({ $0.name.lowercased() == name }).count <= 1 else {
                    throw AutomaticMailError.quote
                }
            }
            if grant.mode == .repliesOnly {
                let record = try await withStore { store in try await store.record(for: id) }
                let from = content.headers.first { $0.name.lowercased() == "from" }?.value
                let replyTo = content.headers.first { $0.name.lowercased() == "reply-to" }?.value
                guard record.sender == author, MailPolicy.matchesMailbox(from, address: author),
                    replyTo == nil || MailPolicy.matchesMailbox(replyTo, address: author)
                else { throw MailActionError.stale }
            }
            let title = content.headers.first { $0.name.lowercased() == "subject" }?.value ?? ""
            subject = title.lowercased().hasPrefix("re:") ? title : "Re: " + title
            original = try MailMIME.original(content, author: author, replyDestination: recipient)
            guard params.count == 4, case .string(let account) = params[0],
                case .strings(let path) = params[1], case .string(let row) = params[2]
            else { throw MailActionError.stale }
            let headers = content.headers.map { [$0.name, $0.value] }
            sourceDigest = try MailSubmission.replyDigest(
                mediaType: content.mediaType,
                body: content.body,
                metadata: [[account, row], path, recipients.sorted(), identities.sorted()] + headers
            )
            target = params
        } else {
            guard args["messageID"] == nil, let requested, let to = try args.string("to"),
                let title = try args.string("subject")
            else { throw AutomaticMailError.invalid }
            sender = try await MailAutomation.sender(
                requested,
                recipients: [],
                configured: runMailScript(.init("remoteSenders", []))
            )
            subject = title
            recipient = try MailPolicy.address(to)
        }
        try grant.mode.validate(author: original?.author, recipient: recipient)
        _ = try MailPolicy.address(sender)
        guard !subject.isEmpty, subject.utf8.count <= 900,
            !subject.unicodeScalars.contains(where: {
                $0.properties.isBidiControl || CharacterSet.controlCharacters.union(.newlines).contains($0)
            })
        else { throw AutomaticMailError.invalid }
        let text = try MailMIME.alternatives(body: body, original: original)
        let plain = MailMIME.normalized(text.plain)
        guard plain.utf8.count <= 256 * 1024 else { throw AutomaticMailError.invalid }
        var draft = RemoteMail.Draft(
            sender: sender,
            recipient: recipient,
            subject: subject,
            body: plain,
            original: target,
            messageID: original?.messageID,
            author: original?.author
        )
        draft.sourceID = try args.string("replyTo")
        draft.sourceDigest = sourceDigest
        if original != nil { draft.replyText = body }
        let profile = try remote.smtpAccount(sender, grant: grant)
        if let required = try args.string("transport"), required != "smtp" {
            throw MailError.invalidArgument("Requested transport unavailable for this sender. No preview created.")
        }
        if let imap = profile.imap, areWritesEnabled() {
            if imap.checkSent { draft.sentCopyPlan = .verifyOnly }
            if imap.fileSent { draft.sentCopyPlan = .attemptAfterAcceptance }
            if imap.markAnswered && original != nil { draft.answeredPlan = .attemptAfterAcceptance }
        }
        if !profile.customName.isEmpty {
            draft.displayName = profile.customName
        } else if profile.useAccountName {
            let names = try await runMailScript(.init("remoteDisplayName", [.string(sender)]))
            if names.count == 1, let name = names.first?.trimmingCharacters(in: .whitespaces),
                !name.isEmpty, name.count <= 150, !name.contains(where: { "<>@".contains($0) })
            {
                draft.displayName = name
            } else {
                draft.nameUnavailable = true
            }
        }
        draft.recipientName = original?.name(for: recipient)
        draft.wireMessage = try MailMIME.render(
            from: sender,
            to: recipient,
            subject: subject,
            body: body,
            original: original,
            id: draft.outgoingUUID,
            displayName: draft.displayName
        )
        return draft
    }

    var sendRemoteTool: Tool { remoteAction(send: true) }
    var discardRemoteTool: Tool { remoteAction(send: false) }

    private func mailboxActions(
        _ account: RemoteMail.SMTPAccount,
        _ draft: RemoteMail.Draft,
        _ bytes: Data?,
        _ grant: RemoteMail.Grant
    ) async -> MailIMAP.Outcome {
        guard var settings = account.imap else { return .init() }
        let allowed: @Sendable () -> Bool = {
            self.automationEnabled() && self.areWritesEnabled()
                && (try? self.remote.check(grant)) != nil
                && (try? MailAutomation.checkAccess(for: bytes == nil ? "remoteIdentities" : "submitRemote")) != nil
        }
        guard (draft.checkSent || draft.markAnswered) && allowed() else {
            return .init(
                sent: settings.checkSent ? "notAuthorized" : "disabled",
                answered: settings.markAnswered && draft.messageID != nil ? "notAuthorized" : "disabled"
            )
        }
        settings = .init(
            host: settings.host,
            fileSent: draft.fileSent,
            markAnswered: draft.markAnswered,
            sentFolder: settings.sentFolder,
            username: settings.username,
            verifySent: draft.checkSent
        )
        let outcome = await MailIMAP.perform(
            settings: settings,
            account: account,
            draft: draft,
            bytes: bytes,
            allowed: allowed
        )
        if outcome.session != "disabled" {
            remote.recordAuthentication(outcome.session, sender: draft.sender, grant: grant, imap: true)
        }
        return outcome
    }

    private func remoteAction(send: Bool) -> Tool {
        Tool(
            name: send ? "mail_remote_send" : "mail_draft_discard",
            description: send
                ? "Submit one unchanged mail_remote_prepare preview through SMTP. Check requiresMacConfirmation in the preview. Only after explicit user approval in chat. Never retry automatically or convert a blocked reply into a new message. Only sentCopyVerification=verified confirms a copy in Sent. SMTP acceptance stands even if IMAP filing or marking fails."
                : "Discard one in-memory mail_remote_prepare preview. Never deletes messages or saved drafts in Apple Mail.",
            inputSchema: .object(
                properties: ["draftID": .string()],
                required: ["draftID"],
                additionalProperties: false
            ),
            annotations: .init(
                title: send ? "Send Remote Mail" : "Discard Remote Preview",
                readOnlyHint: false,
                destructiveHint: true,
                idempotentHint: false,
                openWorldHint: send
            )
        ) { args in
            guard self.automationEnabled(), args.count == 1,
                let token = try args.string("draftID").flatMap(UUID.init(uuidString:))
            else { throw AutomaticMailError.invalid }
            let grant = try self.remote.access()
            let draft = try self.remote.take(token, grant: grant)
            if !send { return Value.object(["status": "discarded", "sent": false]) }
            if !grant.unattended {
                guard let confirmer = self.confirmer else { throw AutomaticMailError.remoteDenied }
                let request = OutboundConfirmationRequest(
                    action: "Send Email",
                    clientName: ToolCallContext.clientName,
                    details: [
                        .init(label: "From", value: draft.sender, isIdentifier: true),
                        .init(label: "To", value: draft.recipient, isIdentifier: true),
                        .init(label: "Subject", value: draft.subject, maxLength: 900),
                    ],
                    body: draft.body
                )
                try await confirmer.approve(request) {}
            }
            // The one-use preview is consumed even if revalidation fails.
            // Re-read the source, but only submit the original frozen MIME bytes.
            try grant.mode.validate(author: draft.author, recipient: draft.recipient)
            if let messageID = draft.messageID {
                guard let source = draft.sourceID, let body = draft.replyText else { throw MailActionError.stale }
                let current = try await self.preparedMail(
                    [
                        "replyTo": .string(source), "messageID": .string(messageID),
                        "sender": .string(draft.sender), "body": .string(body),
                    ],
                    grant: grant
                )
                try draft.validateReply(current)
            } else if grant.mode == .repliesOnly {
                throw MailActionError.stale
            }
            guard draft.expires > .now else { throw AutomaticMailError.remoteExpired }
            try self.remote.check(grant)
            let fingerprint = try JSONEncoder().encode([
                draft.sender.lowercased(), draft.recipient, draft.subject, draft.body, draft.messageID ?? "",
            ])
            try Task.checkCancellation()
            try await self.remote.attempts.reserve(token, fingerprint: fingerprint, dailyLimit: grant.dailyLimit)
            if let bytes = draft.wireMessage {
                guard self.automationEnabled() else { throw AutomaticMailError.remoteDenied }
                let account = try self.remote.smtpAccount(draft.sender, grant: grant)
                try Task.checkCancellation()
                let submitted = try MailMIME.stamped(bytes)
                do {
                    try self.remote.check(grant)
                    try self.remote.smtp(account, draft, submitted)
                } catch let error as AutomaticMailError {
                    if error == .authenticationFailed {
                        self.remote.recordAuthentication("failedOrUnavailable", sender: draft.sender, grant: grant)
                    }
                    await self.remote.attempts.recordFailure(error, id: token)
                    throw error
                }
                let acceptedAt = ISO8601DateFormatter().string(from: Date())
                self.remote.recordAuthentication("succeeded", sender: draft.sender, grant: grant)
                let actions = await self.mailboxActions(account, draft, submitted, grant)
                let post = draft.reconcile(actions)
                let filed: Value = post.sent == "unconfirmed" ? .null : .bool(post.sent == "appended")
                var receipt = post.receipt
                receipt["status"] = "acceptedBySMTP"
                receipt["draftID"] = .string(token.uuidString)
                receipt["messageID"] = .string(MailMIME.outgoingID(from: draft.sender, id: draft.outgoingUUID))
                receipt["acceptedAt"] = .string(acceptedAt)
                receipt["transport"] = "smtp"
                receipt["smtpAuthResult"] = "succeeded"
                receipt["sentCopyPlan"] = .string(draft.sentCopyPlan.rawValue)
                receipt["sentCopyFiledByIMCP"] = filed
                receipt["providerSentCopy"] = "unknown"
                receipt["retrySend"] = false
                return Value.object(receipt)
            }
            throw AutomaticMailError.missingAccount
        }
    }
}

extension RemoteMail.Draft {
    mutating func applyPreflight(_ check: MailIMAP.Outcome) {
        if checkSent && (check.rejectedLogin || check.session == "loginRejected") {
            sentCopyPlan = .skippedAfterFailedCheck
            sentSkipReason = check.sentReason ?? check.answeredReason ?? check.session
        } else if fileSent {
            if check.sent != "readable" && check.sent != "matchingIDFound" {
                sentCopyPlan = .skippedAfterFailedCheck
                sentSkipReason = check.sentReason ?? check.sent
            } else if check.insertAllowed == false {
                sentCopyPlan = .deniedByACL
            } else if check.sent == "matchingIDFound" {
                sentCopyPlan = .alreadyPresent
            }
        }
        if markAnswered {
            if check.flagAllowed == false {
                answeredPlan = .deniedByACL
            } else if check.answered != "verified" {
                answeredPlan = .skippedAfterFailedCheck
                answeredSkipReason = check.answeredReason ?? check.answered
            }
        }
    }

    // Only actions still scheduled at submission have a new result.
    func reconcile(_ actions: MailIMAP.Outcome) -> MailIMAP.Outcome {
        var result = actions
        if sentCopyPlan != .disabled && !checkSent {
            result.sent = sentCopyPlan.rawValue
            result.sentReason = sentSkipReason
        }
        if answeredPlan != .disabled && !markAnswered {
            result.answered = answeredPlan.rawValue
            result.answeredReason = answeredSkipReason
        }
        return result
    }
}

private extension MailIMAP.Outcome {
    var previewStatus: Value {
        var fields: [String: Value] = ["readOnly": true, "writeAccessTested": false]
        fields["session"] = .string(session)
        fields["sentFolder"] = .string(sent)
        fields["sentFolderName"] = sentFolderName.map(Value.string) ?? .null
        fields["sentFolderSource"] = sentFolderSource.map(Value.string) ?? .null
        fields["appendAllowedByACL"] = insertAllowed.map(Value.bool) ?? .null
        fields["flagAllowedByACL"] = flagAllowed.map(Value.bool) ?? .null
        fields["alreadyAnswered"] = wasAnswered.map(Value.bool) ?? .null
        fields["original"] = .string(answered)
        fields["sentReason"] = sentReason.map(Value.string) ?? .null
        fields["originalReason"] = answeredReason.map(Value.string) ?? .null
        return .object(fields)
    }

    var receipt: [String: Value] {
        var fields: [String: Value] = [:]
        fields["imapSession"] = .string(session)
        fields["sentFolderName"] = sentFolderName.map(Value.string) ?? .null
        fields["sentFolderSource"] = sentFolderSource.map(Value.string) ?? .null
        fields["sentCopyMessageCount"] = sentCount.map(Value.int) ?? .null
        fields["wasAnsweredBefore"] = wasAnswered.map(Value.bool) ?? .null
        fields["sentCopyVerification"] = .string(verification)
        fields["sentCopyStatus"] = .string(sent)
        fields["answeredStatus"] = .string(answered)
        fields["sentCopyReason"] = sentReason.map(Value.string) ?? .null
        fields["answeredReason"] = answeredReason.map(Value.string) ?? .null
        return fields
    }
}
