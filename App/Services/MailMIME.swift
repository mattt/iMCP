import Foundation
import Envelope

/// Produce both alternatives from the same quote levels. The reply never inherits
/// attributes from an editable Mail window. No original HTML enters the outgoing message.
struct MailMIME {
    struct Original: Sendable {
        let messageID: String
        let references: [String]
        let author: String
        let content: String
        let isHTML: Bool
        var flowedDeleteSpace: Bool?
        var attribution: String?
        var authorName: String?

        func name(for recipient: String) -> String? {
            author.caseInsensitiveCompare(recipient) == .orderedSame ? authorName : nil
        }
    }

    /// Use the body selected by Envelope. Ignore only
    /// Mail's specific URL-share styling wrapper, never an ordinary blockquote.
    static func original(
        _ message: Envelope.Content,
        author: String,
        replyDestination: String? = nil,
        locale: Locale = Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
    ) throws -> Original {
        guard let id = message.messageID else { throw AutomaticMailError.quote }
        func unique(_ name: String) throws -> String? {
            let values = message.headers.filter { $0.name.lowercased() == name }
            guard values.count <= 1 else { throw AutomaticMailError.quote }
            return values.first?.value
        }
        let refs = try unique("references") ?? unique("in-reply-to") ?? ""
        let useHTML = message.mediaType == "text/html"
        let contentType = try unique("content-type")?.lowercased() ?? ""
        let parameters = contentType.split(separator: ";").dropFirst().map {
            $0.filter { !$0.isWhitespace && $0 != "\"" }
        }
        let flowed = !useHTML && parameters.contains("format=flowed")
        var result = Original(
            messageID: id,
            references: refs.split(whereSeparator: { $0.isWhitespace }).map(String.init),
            author: author,
            content: message.body,
            isHTML: useHTML,
            flowedDeleteSpace: flowed ? parameters.contains("delsp=yes") : nil
        )
        var label = try MailPolicy.address(author)
        if let from = try unique("from"), let start = from.lastIndex(of: "<"),
            from.hasSuffix(">"), from[from.index(after: start)...].dropLast().lowercased() == author.lowercased()
        {
            let display = String(from[..<start]).trimmingCharacters(
                in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\""))
            )
            if !display.isEmpty, display.count <= 150, safeText(display),
                !display.contains(where: { "<>\r\n".contains($0) })
            {
                // A display name is presentation only. The reply address is resolved separately.
                if !display.contains("@"), !display.contains("\t") {
                    label = display
                    if let replyDestination, replyDestination.caseInsensitiveCompare(author) == .orderedSame {
                        result.authorName = display
                        label = "\(display) <\(author)>"
                    }
                }
            }
        }
        if let raw = try unique("date"), let date = mailDate(raw) {
            let fmt = DateFormatter()
            fmt.locale = locale
            let german = locale.language.languageCode?.identifier == "de"
            fmt.dateFormat = german ? "dd.MM.yyyy" : "MMM d, yyyy"
            let day = fmt.string(from: date)
            fmt.dateFormat = "HH:mm"
            let time = fmt.string(from: date)
            result.attribution =
                locale.language.languageCode?.identifier == "de"
                ? "Am \(day) um \(time) schrieb \(label):"
                : "On \(day) at \(time), \(label) wrote:"
        } else {
            result.attribution =
                locale.language.languageCode?.identifier == "de" ? "\(label) schrieb:" : "\(label) wrote:"
        }
        return result
    }

    private static func mailDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let value = raw.components(separatedBy: " (").first ?? raw
        for pattern in [
            "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm Z",
        ] {
            formatter.dateFormat = pattern
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    struct Line: Equatable {
        var depth: Int
        var text: String
    }

    static func normalized(_ string: String) -> String {
        string.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func lines(_ string: String) -> [String] {
        normalized(string).components(separatedBy: "\n")
    }

    private static func plainLine(_ line: String, depth: Int) throws -> Line {
        var text = line[...]
        var level = depth
        while text.first == ">" {
            level += 1
            text.removeFirst()
            if text.first == " " { text.removeFirst() }
        }
        guard level <= 32 else { throw AutomaticMailError.quote }
        return Line(depth: level, text: String(text))
    }

    /// RFC 3676: count quotes before undoing space stuffing. Never join across a
    /// signature delimiter or a change of quote depth.
    private static func flowedLines(_ input: [String], deleteSpace: Bool) throws -> [Line] {
        var result: [Line] = []
        var pending: Line?
        for line in input {
            var text = line[...]
            var depth = 1
            while text.first == ">" {
                text.removeFirst()
                depth += 1
            }
            guard depth <= 32 else { throw AutomaticMailError.quote }
            if text.first == " " { text.removeFirst() }
            let signature = text == "-- "
            if let previous = pending, previous.depth != depth || signature {
                result.append(previous)
                pending = nil
            }
            if pending == nil { pending = Line(depth: depth, text: "") }
            let soft = text.last == " " && !signature
            if soft && deleteSpace { text.removeLast() }
            pending?.text.append(contentsOf: text)
            if !soft, let fixed = pending {
                result.append(fixed)
                pending = nil
            }
        }
        if let pending { result.append(pending) }
        return result
    }

    private static func safeText(_ value: String) -> Bool {
        !value.unicodeScalars.contains {
            $0.properties.isBidiControl
                || ($0.properties.generalCategory == .control && !"\t\r\n".unicodeScalars.contains($0))
                || $0 == "\u{2028}" || $0 == "\u{2029}"
        }
    }

    /// The parser runs without external entities. Drop remote content, style, scripts and markup.
    static func originalLines(_ original: Original) throws -> [Line] {
        guard original.content.utf8.count <= 512 * 1024, safeText(original.content),
            normalized(original.content).utf8.lazy.filter({ $0 == 10 }).prefix(12_000).count < 12_000
        else { throw AutomaticMailError.quote }
        if !original.isHTML {
            let input = lines(original.content)
            if let delete = original.flowedDeleteSpace { return try flowedLines(input, deleteSpace: delete) }
            return try input.map { try plainLine($0, depth: 1) }
        }
        // The MIME parser already decoded the charset. The HTML tidy parser can
        // otherwise reinterpret UTF-8 bytes as Windows-1252 on every reply.
        var source = ""
        source.reserveCapacity(original.content.utf8.count)
        for scalar in original.content.unicodeScalars {
            if scalar.isASCII { source.unicodeScalars.append(scalar) } else { source += "&#\(scalar.value);" }
        }
        guard !source.localizedCaseInsensitiveContains("<!entity"),
            let doc = try? XMLDocument(
                data: Data(source.utf8),
                options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]
            ),
            let root = doc.rootElement()
        else { throw AutomaticMailError.quote }

        var collected: [Line] = []
        var pending = ""
        var inShareWrapper = false
        func flush(_ depth: Int, force: Bool = false) throws {
            if force || !pending.isEmpty {
                guard collected.count < 12_000, safeText(pending) else { throw AutomaticMailError.quote }
                // Never count an escaped greater-than sign inside a blockquote twice.
                if inShareWrapper && depth == 1 && pending.hasPrefix(">") {
                    collected.append(try plainLine(pending, depth: depth))
                } else {
                    collected.append(Line(depth: depth, text: pending))
                }
                pending = ""
            }
        }
        func walk(_ node: XMLNode, level: Int, depth: Int) throws {
            guard level < 80, depth <= 32, collected.count <= 12_000 else { throw AutomaticMailError.quote }
            if node.kind == .text {
                let value = node.stringValue ?? ""
                if pending.isEmpty && value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
                let chunks = lines(value)
                for (i, chunk) in chunks.enumerated() {
                    if i > 0 { try flush(depth, force: true) }
                    pending += chunk
                }
                return
            }
            guard node.kind == .element else { return }
            let name = node.name?.lowercased() ?? ""
            if ["script", "style", "head", "object", "iframe", "svg", "template", "noscript"].contains(name) { return }
            if let element = node as? XMLElement {
                let style =
                    element.attribute(forName: "style")?.stringValue?.lowercased().filter { !$0.isWhitespace } ?? ""
                if element.attribute(forName: "hidden") != nil || style.contains("display:none")
                    || style.contains("visibility:hidden") || style.contains("mso-hide:all")
                {
                    return
                }
                let identity = element.attribute(forName: "id")?.stringValue?.lowercased() ?? ""
                let classes = element.attribute(forName: "class")?.stringValue?.lowercased() ?? ""
                if name != "blockquote"
                    && (identity.contains("divrplyfwdmsg") || classes.contains("yahoo_quoted")
                        || (classes.contains("gmail_quote") && element.elements(forName: "blockquote").isEmpty))
                {
                    throw AutomaticMailError.quote
                }
            }
            if name == "br" { try flush(depth, force: true); return }
            let parent = node.parent as? XMLElement
            let wrapper = parent?.attribute(forName: "class")?.stringValue == "Apple-Mail-URLShareWrapperClass"
            let style =
                (node as? XMLElement)?.attribute(forName: "style")?.stringValue?
                .lowercased().filter { !$0.isWhitespace } ?? ""
            let share = name == "blockquote" && wrapper && style.contains("border-left-style:none")
            if share && collected.count == 1 && collected.first?.text == "" { collected.removeAll() }
            let previousShare = inShareWrapper
            if share { inShareWrapper = true }
            defer { inShareWrapper = previousShare }
            let quote = name == "blockquote" && !share
            let block = quote || ["p", "div", "tr", "li", "pre", "section", "hr"].contains(name)
            if block { try flush(depth) }
            let childDepth = depth + (quote ? 1 : 0)
            for child in node.children ?? [] { try walk(child, level: level + 1, depth: childDepth) }
            if block { try flush(childDepth) }
        }
        try walk(root, level: 0, depth: 1)
        try flush(1)
        guard collected.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw AutomaticMailError.quote }
        return collected
    }

    static func alternatives(body: String, original: Original?) throws -> (plain: String, html: String) {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !body.contains("\0"), body.utf8.count <= 128 * 1024,
            safeText(body), normalized(body).utf8.lazy.filter({ $0 == 10 }).prefix(12_000).count < 12_000
        else { throw AutomaticMailError.invalid }
        let fresh = lines(body)
        // The MCP parameter contains only the new prose. Reject supplied quotation
        // markers instead of emitting a different depth in HTML and plain text.
        guard !fresh.contains(where: { $0.drop(while: { $0.isWhitespace }).first == ">" }) else {
            throw AutomaticMailError.quote
        }
        var output = fresh.map { Line(depth: 0, text: $0) }
        if let original {
            output.append(Line(depth: 0, text: ""))
            let address = try MailPolicy.address(original.author)
            output.append(Line(depth: 0, text: original.attribution ?? "\(address) wrote:"))
            var quoted = try originalLines(original)
            while let last = quoted.last, last.text.allSatisfy({ $0.isWhitespace }) { quoted.removeLast() }
            guard !quoted.isEmpty else { throw AutomaticMailError.quote }
            output += quoted
        }
        var depth = 0
        var html = "<html><head><meta charset=\"utf-8\"></head><body>"
        var plain: [String] = []
        for line in output {
            if line.depth < depth { html += String(repeating: "</blockquote>", count: depth - line.depth) }
            if line.depth > depth { html += String(repeating: "<blockquote type=\"cite\">", count: line.depth - depth) }
            depth = line.depth
            let escaped = line.text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            html += "<div style=\"white-space:pre-wrap\">" + (escaped.isEmpty ? "<br>" : escaped) + "</div>"
            plain.append((depth == 0 ? "" : String(repeating: ">", count: depth) + " ") + line.text)
        }
        html += String(repeating: "</blockquote>", count: depth) + "</body></html>"
        return (plain.joined(separator: "\r\n"), html)
    }

    private static func headerID(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        guard value.contains("@"), value.utf8.count <= 900,
            value.utf8.allSatisfy({ (33 ... 126).contains($0) && $0 != 60 && $0 != 62 })
        else { throw AutomaticMailError.quote }
        return "<\(value)>"
    }

    /// Fold UTF-8 encoded words at scalar boundaries, under RFC 2047's 75-character limit.
    private static func subjectHeader(_ subject: String) throws -> String {
        guard !subject.isEmpty, subject.utf8.count <= 998,
            !subject.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl
            })
        else { throw AutomaticMailError.invalid }
        var words = [Data()]
        for scalar in subject.unicodeScalars {
            let bytes = Data(String(scalar).utf8)
            if words[words.count - 1].count + bytes.count > 42 { words.append(Data()) }
            words[words.count - 1].append(bytes)
        }
        return words.map { "=?UTF-8?B?" + $0.base64EncodedString() + "?=" }.joined(separator: "\r\n ")
    }

    static func outgoingID(from: String, id: UUID) -> String {
        id.uuidString + "@" + String(from.split(separator: "@").last ?? "")
    }

    private static func dateField(_ now: Date) -> String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return "Date: \(date.string(from: now))"
    }

    // Only the generated top-level Date changes after review. Keep the approved body byte-identical.
    static func stamped(_ wire: Data, now: Date = Date()) throws -> Data {
        guard let header = wire.range(of: Data("\r\n\r\n".utf8)),
            let marker = wire.range(of: Data("\r\nDate: ".utf8), in: 0 ..< header.lowerBound),
            let end = wire.range(of: Data("\r\n".utf8), in: marker.upperBound ..< header.lowerBound)
        else { throw AutomaticMailError.invalid }
        var result = wire
        result.replaceSubrange((marker.lowerBound + 2) ..< end.lowerBound, with: dateField(now).utf8)
        return result
    }

    static func render(
        from: String,
        to: String,
        subject: String,
        body: String,
        original: Original?,
        id: UUID,
        displayName: String? = nil
    ) throws
        -> Data
    {
        _ = try MailPolicy.address(from)
        _ = try MailPolicy.address(to)
        let boundary = "imcp-" + UUID().uuidString
        let mailbox = try displayName.map { try subjectHeader($0) + " <\(from)>" } ?? from
        let target = try original?.name(for: to).map { try subjectHeader($0) + " <\(to)>" } ?? to
        var fields = [
            "From: \(mailbox)", "To: \(target)", dateField(Date()),
            "Message-ID: <\(outgoingID(from: from, id: id))>", "Subject: \(try subjectHeader(subject))",
        ]
        if let original {
            let parent = try headerID(original.messageID)
            var refs = try original.references.map(headerID).filter { $0 != parent }
            if refs.count > 19 { refs = [refs[0]] + refs.suffix(18) }
            fields.append("In-Reply-To: " + parent)
            fields.append("References: " + (refs + [parent]).joined(separator: "\r\n "))
        }
        fields += ["MIME-Version: 1.0", "Content-Type: multipart/alternative; boundary=\"\(boundary)\"", ""]
        let text = try alternatives(body: body, original: original)
        for (type, part) in [("plain", text.plain), ("html", text.html)] {
            fields += [
                "--" + boundary, "Content-Type: text/\(type); charset=utf-8",
                "Content-Transfer-Encoding: base64", "",
                Data(part.utf8).base64EncodedString(options: [
                    .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed,
                ]),
            ]
        }
        fields += ["--" + boundary + "--", ""]
        let bytes = Data(fields.joined(separator: "\r\n").utf8)
        guard bytes.count <= 4 * 1024 * 1024 else { throw AutomaticMailError.invalid }
        return bytes
    }
}
