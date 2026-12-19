import Foundation
import Network

/// Optional post-submission work. Only local account settings supply the endpoint
/// and credentials. This component cannot submit or retry an SMTP transaction.
struct MailIMAP {
    struct Settings: Sendable, Codable {
        let host: String
        let fileSent: Bool
        let markAnswered: Bool
        var sentFolder = ""
        var username = ""
        // Absent in older saved profiles. Filing always implies verification.
        var verifySent: Bool?
        var checkSent: Bool { fileSent || verifySent == true }
    }

    struct Outcome: Sendable {
        var session = "disabled"
        var sent = "disabled"
        var verification = "notChecked"
        var answered = "disabled"
        var sentReason: String?
        var answeredReason: String?
        var sentFolderName: String?
        var sentFolderSource: String?
        var sentCount: Int?
        var insertAllowed: Bool?
        var flagAllowed: Bool?
        var wasAnswered: Bool?
        var rejectedLogin = false
    }

    enum Failure: String, Error {
        case invalid, disconnected, rejected, ambiguous, revoked, missingSentFolder, multipleSentFolders
        case missingSearchResult, invalidSearchResult, inconsistentSearchCount, changedMailbox
        case authenticationFailed, unavailable, privacyRequired, authorizationFailed
    }

    private var stage = "greeting"
    private func reason(_ error: Error) -> String {
        let cause = (error as? Failure)?.rawValue ?? (error is CancellationError ? "cancelled" : "connectionError")
        return stage + "." + cause
    }

    protocol Wire: Sendable {
        func write(_ data: Data) async throws
        func read() async throws -> Data
    }

    /// One TLS connection with a fixed deadline. Never reconnect between a UID
    /// search and a write, and never retry APPEND if its acknowledgment is lost.
    final class TLS: Wire {
        let connection: NWConnection
        init(host: String) {
            let connection = NWConnection(host: NWEndpoint.Host(host), port: 993, using: .tls)
            self.connection = connection
            let queue = DispatchQueue(label: "Mail.IMAP")
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 20) { [weak connection] in connection?.cancel() }
        }

        func write(_ data: Data) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(
                    content: data,
                    completion: .contentProcessed { error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                    }
                )
            }
        }

        func read() async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                    guard let data, !data.isEmpty else {
                        continuation.resume(throwing: Failure.disconnected)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
        }
    }

    let wire: any Wire
    let allowed: @Sendable () -> Bool
    private var buffer = Data()
    private var remaining = 512 * 1024
    private var sequence = 0
    private var acl = false
    private var sentName: String?
    private var sentSource: String?
    private var sentCount: Int?
    private var insertAllowed: Bool?
    private var flagAllowed: Bool?
    private var wasAnswered: Bool?
    private var specialUse = false
    private var extendedSearch = false
    private var exists: Int?
    private var revision = 0

    init(wire: any Wire, allowed: @escaping @Sendable () -> Bool) {
        self.wire = wire
        self.allowed = allowed
    }

    static func quoted(_ text: String) throws -> String {
        guard !text.isEmpty, text.utf8.count <= 1024,
            text.utf8.allSatisfy({ (32 ... 126).contains($0) })
        else { throw Failure.invalid }
        return "\""
            + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private mutating func receive() async throws {
        try Task.checkCancellation()
        let chunk = try await wire.read()
        guard !chunk.isEmpty, chunk.count <= remaining else { throw Failure.invalid }
        remaining -= chunk.count
        buffer.append(chunk)
    }

    private mutating func line() async throws -> String {
        let newline = Data("\r\n".utf8)
        while true {
            if let range = buffer.range(of: newline) {
                guard let value = String(data: buffer[..<range.lowerBound], encoding: .utf8),
                    !value.contains("\r"), !value.contains("\n")
                else { throw Failure.invalid }
                buffer.removeSubrange(..<range.upperBound)
                return value
            }
            guard buffer.count < 65536 else { throw Failure.invalid }
            try await receive()
        }
    }

    private func send(_ bytes: Data) async throws {
        try Task.checkCancellation()
        guard allowed() else { throw Failure.revoked }
        try await wire.write(bytes)
    }

    struct Response {
        var lines: [String] = []
        var headers: [(String, Data)] = []
    }

    @discardableResult
    private mutating func command(_ text: String, append: Data? = nil) async throws -> Response {
        sequence += 1
        let tag = "M\(sequence)"
        try await send(Data("\(tag) \(text)\r\n".utf8))
        var sent = false
        var response = Response()
        while true {
            let row = try await line()
            if text.hasPrefix("LOGIN "), row.uppercased().contains("CAPABILITY ") {
                let capabilities = row.uppercased().split(whereSeparator: { $0 == " " || $0 == "]" })
                acl = capabilities.contains("ACL")
                specialUse = capabilities.contains("SPECIAL-USE")
                extendedSearch = capabilities.contains("ESEARCH") || capabilities.contains("IMAP4REV2")
            }
            if row.hasPrefix(tag + " ") {
                let status = row.split(separator: " ").dropFirst().first?.uppercased()
                if status == "NO" || status == "BAD" {
                    if stage == "login" {
                        switch row.uppercased().split(separator: " ").dropFirst(2).first {
                        case "[AUTHENTICATIONFAILED]": throw Failure.authenticationFailed
                        case "[UNAVAILABLE]": throw Failure.unavailable
                        case "[PRIVACYREQUIRED]": throw Failure.privacyRequired
                        case "[AUTHORIZATIONFAILED]": throw Failure.authorizationFailed
                        default: break
                        }
                    }
                    throw Failure.rejected
                }
                guard status == "OK", append == nil || sent else { throw Failure.invalid }
                return response
            }
            if row == "+" || row.hasPrefix("+ ") {
                guard let append, !sent else { throw Failure.invalid }
                sent = true
                try await send(append + Data("\r\n".utf8))
                continue
            }
            guard row.hasPrefix("* "), !row.uppercased().hasPrefix("* BYE") else { throw Failure.invalid }
            let tokens = row.uppercased().split(separator: " ", maxSplits: 3)
            if tokens.count == 3 && (tokens[2] == "EXISTS" || tokens[2] == "EXPUNGE") {
                revision += 1
                exists = tokens[2] == "EXISTS" ? Int(tokens[1]) : nil
            }
            // Consume literals by octet count, including unrelated LIST entries.
            // A mailbox name or message header must never be treated as a tagged reply.
            if row.hasSuffix("}") {
                let listing = text.hasPrefix("LIST ") && row.uppercased().hasPrefix("* LIST (")
                guard listing || text.hasPrefix("UID FETCH "), let start = row.lastIndex(of: "{"),
                    let count = Int(row[row.index(after: start)...].dropLast()),
                    (0 ... 8192).contains(count)
                else { throw Failure.invalid }
                while buffer.count < count { try await receive() }
                let data = Data(buffer.prefix(count))
                buffer.removeFirst(count)
                let tail = try await line()
                if listing {
                    guard tail.isEmpty || tail.hasPrefix(" ("), !tail.contains("{"),
                        let name = String(data: data, encoding: .utf8)
                    else { throw Failure.invalid }
                    // Store the name as a quoted token. Skip unrepresentable names on
                    // unrelated folders without losing synchronization.
                    let token = (try? Self.quoted(name)) ?? ""
                    response.lines.append(String(row[..<start]) + token)
                    continue
                }
                guard tail.hasSuffix(")"), !tail.contains("{") else { throw Failure.invalid }
                response.headers.append((String(row[..<start]) + tail, data))
            } else {
                response.lines.append(row)
            }
        }
    }

    private static func classic(_ rows: [String]) throws -> [UInt32] {
        let results = rows.map { $0.uppercased().split(whereSeparator: { $0 == " " || $0 == "\t" }) }
            .filter { $0.prefix(2).elementsEqual(["*", "SEARCH"]) }
        guard !results.isEmpty else { throw Failure.missingSearchResult }
        return try results.flatMap { row in
            try row.dropFirst(2).map {
                guard let uid = UInt32($0), uid > 0 else { throw Failure.invalidSearchResult }
                return uid
            }
        }
    }

    private mutating func search(_ condition: String) async throws -> [UInt32] {
        try Self.classic(try await command("UID SEARCH " + condition).lines)
    }

    /// Request a count for Sent so a zero result is explicit. Never turn a
    /// missing or unrelated response into permission to append a second copy.
    private mutating func matchingCount(_ condition: String) async throws -> Int {
        let before = revision
        let rows: [String]
        if extendedSearch {
            do {
                rows = try await command("UID SEARCH RETURN (COUNT) " + condition).lines
            } catch Failure.rejected {
                extendedSearch = false
                return try await matchingCount(condition)
            }
        } else {
            rows = try await command("UID SEARCH " + condition).lines
        }
        let extended = rows.filter { $0.uppercased().hasPrefix("* ESEARCH ") }
        if !extended.isEmpty {
            guard extended.count == 1, let row = extended.first else { throw Failure.invalidSearchResult }
            let tokens = row.split(separator: " ").dropFirst(2)
            var reply = Array(tokens)
            if reply.first?.uppercased() == "(TAG" {
                guard reply.count >= 2, reply[1] == "\"M\(sequence)\")" else { throw Failure.invalidSearchResult }
                reply.removeFirst(2)
            }
            guard reply.first?.uppercased() == "UID" else { throw Failure.invalidSearchResult }
            if reply.count == 1 && !extendedSearch { return 0 }
            guard reply.count == 3, reply[1].uppercased() == "COUNT", let count = UInt32(reply[2])
            else { throw Failure.invalidSearchResult }
            return Int(count)
        }
        do {
            return try Set(Self.classic(rows)).count
        } catch Failure.missingSearchResult {
            // Some rev1 servers omit the empty SEARCH line. Independently
            // prove absence using the complement against a stable EXISTS count.
            guard before == revision, let count = exists, (0 ... 8192).contains(count)
            else { throw Failure.missingSearchResult }
            if count == 0 { return 0 }
            let excluded = try await search("NOT " + condition)
            guard revision == before else { throw Failure.changedMailbox }
            guard excluded.count == count, Set(excluded).count == count else { throw Failure.inconsistentSearchCount }
            return 0
        }
    }

    /// IMAP4rev1 modified UTF-7. Encode Mail's Unicode path components once.
    /// LIST responses already contain server wire names and must not be re-encoded.
    static func mailboxName(_ name: String) throws -> String {
        guard !name.isEmpty, name.utf8.count <= 1024,
            !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw Failure.invalid }
        var result = ""
        var pending = Data()
        func flush() {
            if pending.isEmpty { return }
            let value = pending.base64EncodedString().replacingOccurrences(of: "/", with: ",")
                .replacingOccurrences(of: "=", with: "")
            result += "&" + value + "-"
            pending.removeAll(keepingCapacity: true)
        }
        for unit in name.utf16 {
            if (32 ... 126).contains(unit) {
                flush()
                if unit == 38 { result += "&-" } else { result.unicodeScalars.append(UnicodeScalar(UInt8(unit))) }
            } else {
                pending.append(UInt8(unit >> 8))
                pending.append(UInt8(truncatingIfNeeded: unit))
            }
        }
        flush()
        return result
    }

    private mutating func sourceFolder(_ path: [String]) async throws -> String {
        guard let first = path.first else { throw Failure.invalid }
        if path.count == 1 { return try Self.mailboxName(first) }
        let rows = try await command("LIST \"\" \"\"").lines.filter { $0.uppercased().hasPrefix("* LIST (") }
        guard rows.count == 1, let end = rows[0].firstIndex(of: ")"),
            let delimiter = rows[0][rows[0].index(after: end)...].split(separator: " ").first,
            delimiter.count == 3, delimiter.first == "\"", delimiter.last == "\""
        else { throw Failure.ambiguous }
        let separator = String(delimiter.dropFirst().dropLast())
        let parts = try path.map(Self.mailboxName)
        guard !parts.contains(where: { $0.contains(separator) }) else { throw Failure.ambiguous }
        return parts.joined(separator: separator)
    }

    /// MYRIGHTS is advisory. It never writes to the selected mailbox.
    private mutating func right(_ right: Character, box: String) async throws -> Bool? {
        guard acl else { return nil }
        let rows: [String]
        do { rows = try await command("MYRIGHTS " + box).lines } catch Failure.rejected { return nil }
        let reports = rows.filter { $0.uppercased().hasPrefix("* MYRIGHTS ") }
        guard reports.count == 1, let report = reports.first,
            let space = report.lastIndex(of: " ")
        else { return nil }
        let target = String(report[..<space].dropFirst(11))
        guard target == box || (try? Self.quoted(target)) == box else { return nil }
        let rights = report[report.index(after: space)...].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return rights.contains(right)
    }

    private mutating func folder(_ settings: Settings) async throws -> String {
        if !settings.sentFolder.isEmpty {
            sentSource = "configured"
            return try Self.mailboxName(settings.sentFolder)
        }
        sentSource = "specialUseAttribute"
        if specialUse {
            do {
                let rows = try await command("LIST (SPECIAL-USE) \"\" \"*\"").lines
                return try Self.sentName(rows)
            } catch Failure.rejected {
                // Older servers can still include the role on an ordinary LIST.
            } catch Failure.missingSentFolder {
                // Try one plain LIST. Never guess a localized mailbox name.
            }
        }
        return try Self.sentName(try await command("LIST \"\" \"*\"").lines)
    }

    static func displayFolder(_ wire: String) -> String {
        var rest = wire[...]
        var decoded = ""
        while let start = rest.firstIndex(of: "&") {
            decoded += rest[..<start]
            rest = rest[rest.index(after: start)...]
            guard let end = rest.firstIndex(of: "-") else { return wire }
            var part = rest[..<end].replacingOccurrences(of: ",", with: "/")
            rest = rest[rest.index(after: end)...]
            if part.isEmpty { decoded += "&"; continue }
            part += String(repeating: "=", count: (4 - part.count % 4) % 4)
            guard let bytes = Data(base64Encoded: part),
                let text = String(data: bytes, encoding: .utf16BigEndian)
            else { return wire }
            decoded += text
        }
        decoded += rest
        return (try? mailboxName(decoded)) == wire ? decoded : wire
    }

    private static func sentName(_ rows: [String]) throws -> String {
        var found: [String] = []
        for row in rows where row.uppercased().hasPrefix("* LIST (") {
            guard let end = row.firstIndex(of: ")") else { throw Failure.invalid }
            let flags = row[..<end].dropFirst(8).uppercased().split(separator: " ")
            guard flags.contains("\\SENT"), !flags.contains("\\NOSELECT") else { continue }
            let parts = row[row.index(after: end)...].split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { throw Failure.invalid }
            let token = parts[1]
            var name = ""
            if token.first == "\"" {
                var escaped = false
                var closed = false
                for c in token.dropFirst() {
                    if escaped {
                        name.append(c); escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == "\"" {
                        closed = true; break
                    } else {
                        name.append(c)
                    }
                }
                guard closed else { throw Failure.invalid }
            } else {
                name = String(token.prefix { $0 != " " })
            }
            guard !name.isEmpty else { throw Failure.invalid }
            if !found.contains(name) { found.append(name) }
        }
        guard !found.isEmpty else { throw Failure.missingSentFolder }
        guard found.count == 1 else { throw Failure.multipleSentFolders }
        return found[0]
    }

    private mutating func file(_ bytes: Data?, id: String, settings: Settings) async throws -> String {
        stage = "sentFolder"
        let resolved = try await folder(settings)
        sentName = settings.sentFolder.isEmpty ? Self.displayFolder(resolved) : settings.sentFolder
        let box = try Self.quoted(resolved)
        if bytes == nil {
            stage = "sentRights"
            insertAllowed = try await right("i", box: box)
        }
        stage = "examineSent"
        try await command("EXAMINE " + box)
        stage = "searchSent"
        let query = "HEADER Message-ID " + (try Self.quoted("<\(id)>"))
        sentCount = try await matchingCount(query)
        if sentCount != 0 { return "matchingIDFound" }
        guard let bytes else { return "readable" }
        // Some providers file a copy shortly after SMTP acceptance.
        try await Task.sleep(for: .seconds(1))
        sentCount = try await matchingCount(query)
        if sentCount != 0 { return "matchingIDFound" }
        guard settings.fileSent else { return "notFound" }
        sentCount = nil
        stage = "append"
        try await command("APPEND \(box) (\\Seen) {\(bytes.count)}", append: bytes)
        return "appended"
    }

    private mutating func verifiedHeader(_ uid: UInt32, id: String) async throws -> String? {
        let fetch = try await command("UID FETCH \(uid) (UID FLAGS BODY.PEEK[HEADER.FIELDS (MESSAGE-ID)])")
        guard fetch.headers.count == 1, let (row, bytes) = fetch.headers.first,
            row.uppercased().contains("BODY[HEADER.FIELDS (MESSAGE-ID)]"),
            row.uppercased().range(of: "(?:\\(| )UID \(uid)(?: |\\))", options: .regularExpression) != nil,
            let header = String(data: bytes, encoding: .utf8)
        else { return nil }
        let fields = header.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", maxSplits: 1)
        guard fields.count == 2, fields[0].lowercased() == "message-id",
            fields[1].trimmingCharacters(in: .whitespaces) == "<\(id)>"
        else { return nil }
        return row
    }

    private mutating func verifySent(_ id: String) async throws -> String {
        stage = "verifySent"
        let ids = try await search("HEADER Message-ID " + Self.quoted("<\(id)>"))
        sentCount = ids.count
        guard let uid = ids.first else { return "notFound" }
        guard ids.count == 1 else { return "ambiguous" }
        guard let row = try await verifiedHeader(uid, id: id) else { return "headerMismatch" }
        let upper = row.uppercased()
        guard let range = upper.range(of: #"FLAGS \([^)]*\)"#, options: .regularExpression) else {
            return "unconfirmed"
        }
        let flags = upper[range].dropFirst(7).dropLast().split(separator: " ")
        return flags.contains("\\DELETED") ? "markedDeleted" : "verified"
    }

    private mutating func answer(_ id: String, folder: String, readOnly: Bool) async throws -> String {
        if readOnly {
            stage = "originalRights"
            flagAllowed = try await right("w", box: Self.quoted(folder))
        }
        stage = "openOriginal"
        try await command((readOnly ? "EXAMINE " : "SELECT ") + Self.quoted(folder))
        stage = "searchOriginal"
        let ids = try await search("HEADER Message-ID " + Self.quoted("<\(id)>"))
        guard ids.count == 1, let uid = ids.first else { return "noUniqueMatch" }
        stage = "verifyOriginal"
        guard let row = try await verifiedHeader(uid, id: id) else { return "unverified" }
        let upper = row.uppercased()
        if let range = upper.range(of: #"FLAGS \([^)]*\)"#, options: .regularExpression) {
            wasAnswered = upper[range].dropFirst(7).dropLast().split(separator: " ").contains("\\ANSWERED")
        }
        if readOnly { return "verified" }
        if wasAnswered == true { return "alreadyMarked" }
        stage = "storeAnswered"
        try await command("UID STORE \(uid) +FLAGS.SILENT (\\Answered)")
        stage = "verifyAnswered"
        return try await search("UID \(uid) ANSWERED") == [uid] ? "marked" : "unconfirmed"
    }

    mutating func run(
        settings: Settings,
        account: RemoteMail.SMTPAccount,
        draft: RemoteMail.Draft,
        bytes: Data?
    ) async -> Outcome {
        var result = Outcome(
            session: "connectionFailed",
            sent: settings.checkSent ? "notFiled" : "disabled",
            answered: draft.messageID == nil ? "notApplicable" : (settings.markAnswered ? "notMarked" : "disabled")
        )
        do {
            guard try await line().uppercased().hasPrefix("* OK ") else { throw Failure.invalid }
            stage = "login"
            result.session = "loginUnconfirmed"
            let login = settings.username.isEmpty ? account.username : settings.username
            do {
                try await command("LOGIN " + Self.quoted(login) + " " + Self.quoted(account.password))
            } catch let error as Failure {
                switch error {
                case .authenticationFailed, .authorizationFailed, .unavailable, .privacyRequired, .rejected:
                    result.session = "loginRejected"
                    result.rejectedLogin = true
                default: break
                }
                throw error
            }
            result.session = "authenticated"
            if settings.checkSent {
                let id = MailMIME.outgoingID(from: draft.sender, id: draft.outgoingUUID)
                do {
                    result.sent = try await file(bytes, id: id, settings: settings)
                    if bytes != nil {
                        // A failed read-back never changes the APPEND result or triggers another write.
                        do {
                            result.verification = try await verifySent(id)
                            if result.sent != "appended" {
                                switch result.verification {
                                case "verified": result.sent = "matchingIDFound"
                                case "unconfirmed": result.sent = "verificationUnconfirmed"
                                default: result.sent = result.verification
                                }
                            }
                        } catch {
                            result.verification = "unconfirmed"
                            if result.sent != "appended" { result.sent = "verificationUnconfirmed" }
                            result.sentReason = reason(error)
                            result.sentCount = sentCount
                            result.sentFolderName = sentName
                            result.sentFolderSource = sentSource
                            return result
                        }
                    }
                } catch {
                    result.sentReason = reason(error)
                    switch error {
                    case Failure.missingSentFolder, Failure.multipleSentFolders: result.sent = "noUniqueSentFolder"
                    case Failure.rejected: result.sent = "rejected"
                    default:
                        result.sent = stage == "append" ? "unconfirmed" : "notFiled"
                        return result  // Never continue on a potentially desynchronized connection.
                    }
                }
            }
            if settings.markAnswered, let id = draft.messageID {
                guard let original = draft.original, original.count == 4, case .strings(let path) = original[1] else {
                    result.answeredReason = "sourceFolder.missing"
                    return result
                }
                stage = "sourceFolder"
                let name = try await sourceFolder(path)
                result.answered = try await answer(id, folder: name, readOnly: bytes == nil)
                switch result.answered {
                case "noUniqueMatch": result.answeredReason = "searchOriginal.missingOrAmbiguous"
                case "unverified": result.answeredReason = "verifyOriginal.headerMismatch"
                case "unconfirmed": result.answeredReason = "verifyAnswered.flagNotConfirmed"
                default: break
                }
            }
        } catch {
            if settings.checkSent && result.session != "authenticated" { result.sentReason = reason(error) }
            if settings.markAnswered && draft.messageID != nil {
                result.answeredReason = reason(error)
                if stage == "storeAnswered" || stage == "verifyAnswered" { result.answered = "unconfirmed" }
            }
        }
        result.sentFolderName = sentName
        result.sentFolderSource = sentSource
        result.sentCount = sentCount
        result.insertAllowed = insertAllowed
        result.flagAllowed = flagAllowed
        result.wasAnswered = wasAnswered
        return result
    }

    /// Keep the two protocol streams independent. A failed LIST, a timed-out
    /// APPEND or an invalid literal cannot poison the original-message session.
    static func perform(
        settings: Settings,
        account: RemoteMail.SMTPAccount,
        draft: RemoteMail.Draft,
        bytes: Data?,
        allowed: @escaping @Sendable () -> Bool,
        connect: @escaping @Sendable (String, Bool) -> any Wire = { host, _ in TLS(host: host) }
    ) async -> Outcome {
        @Sendable func one(sent: Bool) async -> Outcome {
            guard sent ? settings.checkSent : (settings.markAnswered && draft.messageID != nil) else {
                return .init(answered: draft.messageID == nil ? "notApplicable" : "disabled")
            }
            guard allowed(), !Task.isCancelled else {
                return .init(sent: sent ? "notAuthorized" : "disabled", answered: sent ? "disabled" : "notAuthorized")
            }
            let wire = connect(settings.host, sent)
            defer { (wire as? TLS)?.connection.cancel() }
            var client = MailIMAP(wire: wire, allowed: allowed)
            let options = Settings(
                host: settings.host,
                fileSent: sent && settings.fileSent,
                markAnswered: !sent,
                sentFolder: settings.sentFolder,
                username: settings.username,
                verifySent: sent
            )
            return await client.run(settings: options, account: account, draft: draft, bytes: bytes)
        }
        // Avoid racing two logins with the same credential. Never automatically
        // repeat a rejected login, even for the other action.
        let a = await one(sent: true)
        if a.session == "loginRejected", settings.markAnswered, draft.messageID != nil {
            return Outcome(
                session: a.session,
                sent: a.sent,
                answered: "notMarked",
                sentReason: a.sentReason,
                answeredReason: "login.skippedAfterRejection",
                rejectedLogin: true
            )
        }
        let b = await one(sent: false)
        let sessions = Set([a.session, b.session]).subtracting(["disabled"])
        return Outcome(
            session: sessions.count > 1 ? "mixed" : (sessions.first ?? "disabled"),
            sent: a.sent,
            verification: a.verification,
            answered: b.answered,
            sentReason: a.sentReason,
            answeredReason: b.answeredReason,
            sentFolderName: a.sentFolderName,
            sentFolderSource: a.sentFolderSource,
            sentCount: a.sentCount,
            insertAllowed: a.insertAllowed,
            flagAllowed: b.flagAllowed,
            wasAnswered: b.wasAnswered,
            rejectedLogin: a.rejectedLogin || b.rejectedLogin
        )
    }
}
