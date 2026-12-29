import AppKit
import Foundation
import MCP

/// Finder tags on items in the shared folders.
///
/// Finder keeps an item's tags in the `com.apple.metadata:_kMDItemUserTags` extended attribute, a property list of
/// strings such as `"Work\n5"`: the tag's name, a newline, and its color number. It also keeps the first colored
/// tag's color in the label bits of `com.apple.FinderInfo`, which older software reads. Both are read and written
/// through a descriptor opened inside the shared folder, like every other Files change.
enum FilesTags {
    static let tagsAttribute = "com.apple.metadata:_kMDItemUserTags"
    static let finderInfoAttribute = "com.apple.FinderInfo"

    /// Finder's color numbers, in order: 0 is no color.
    static let colorNames = ["none", "gray", "green", "purple", "blue", "yellow", "red", "orange"]

    struct Tag: Sendable, Equatable {
        var name: String
        var color: Int

        var value: Value { ["name": .string(name), "color": .string(FilesTags.colorNames[color])] }
    }

    enum Mode: String, CaseIterable, Sendable {
        case add, replace, remove
    }

    /// A tag that a client asked for, with the color it named, if any.
    struct Request: Sendable, Equatable {
        var name: String
        var color: Int?
    }

    /// Looks up the colors that the person gave tags in Finder, by name. Names without a color are left out.
    typealias Catalog = @Sendable ([String]) async -> [String: Int]

    // MARK: - Encoding

    /// The tags in the attribute's data. Data that isn't a list of strings throws rather than reading as no tags,
    /// so that a change never replaces tags it couldn't read.
    static func decode(_ data: Data, displayPath: String) throws -> [Tag] {
        guard let strings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else {
            throw FilesError.invalidArgument(
                "The Finder tags of \"\(displayPath)\" can't be read, so they were left alone"
            )
        }
        return strings.compactMap { entry in
            let parts = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            guard !name.isEmpty else { return nil }
            let color = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            return Tag(name: name, color: (0 ..< colorNames.count).contains(color) ? color : 0)
        }
    }

    static func encode(_ tags: [Tag]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: tags.map { "\($0.name)\n\($0.color)" },
            format: .binary,
            options: 0
        )
    }

    /// FinderInfo with its label bits set to `color`, or nil if nothing needs to be stored.
    static func finderInfo(_ existing: Data?, color: Int) -> Data? {
        var bytes = [UInt8](existing ?? Data())
        guard bytes.count == 32 || (bytes.isEmpty && color != 0) else { return existing }
        if bytes.isEmpty { bytes = [UInt8](repeating: 0, count: 32) }
        bytes[9] = (bytes[9] & ~0x0E) | UInt8(color << 1)
        return bytes.allSatisfy { $0 == 0 } ? nil : Data(bytes)
    }

    // MARK: - Arguments

    static func color(named name: String) throws -> Int {
        guard let index = colorNames.firstIndex(of: name.lowercased()) else {
            throw FilesError.invalidArgument(
                "color must be one of \(colorNames.joined(separator: ", ")), not \"\(name)\""
            )
        }
        return index
    }

    /// The tags argument: an array of names, or of objects with a name and an optional color.
    /// A client that sends the array as JSON text is understood too.
    /// Names that differ only in case are one tag, which keeps the first one's place and the last color given.
    static func requests(in arguments: [String: Value], maximum: Int) throws -> [Request] {
        guard var value = arguments["tags"], !value.isNull else { throw FilesError.invalidArgument("tags is required") }
        if let text = value.stringValue, let data = text.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(Value.self, from: data), decoded.arrayValue != nil
        {
            value = decoded
        }
        guard let items = value.arrayValue else { throw FilesError.invalidArgument("tags must be an array") }
        guard items.count <= maximum else {
            throw FilesError.invalidArgument("tags must have at most \(maximum) tags")
        }
        var requests: [Request] = []
        // Where the names with the same folded form are in `requests`. Names that compare as equal always share one,
        // but a few Greek names share one without comparing as equal, so the comparison still decides.
        var indexes: [String: [Int]] = [:]
        for item in items {
            let request: Request
            if let name = item.stringValue {
                request = Request(name: name, color: nil)
            } else if let object = item.objectValue, let name = object["name"]?.stringValue {
                try object.rejectUnknownKeys(allowed: ["name", "color"])
                let color = try object.string("color").map(color(named:))
                request = Request(name: name, color: color)
            } else {
                throw FilesError.invalidArgument("each tag must be a name, or an object with a name and a color")
            }
            let name = request.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw FilesError.invalidArgument("a tag name is empty") }
            guard !name.contains(where: \.isNewline) else {
                throw FilesError.invalidArgument("the tag name \"\(name)\" has a line break")
            }
            guard name.utf8.count <= 255 else { throw FilesError.invalidArgument("a tag name is over 255 bytes") }
            let key = name.folding(options: .caseInsensitive, locale: nil)
            if let index = indexes[key]?.first(where: {
                requests[$0].name.caseInsensitiveCompare(name) == .orderedSame
            }) {
                requests[index].color = request.color ?? requests[index].color
            } else {
                indexes[key, default: []].append(requests.count)
                requests.append(Request(name: name, color: request.color))
            }
        }
        return requests
    }

    /// One path from `path`, or several from `paths`.
    static func paths(in arguments: [String: Value], maximum: Int) throws -> (paths: [String], isBatch: Bool) {
        var list = arguments["paths"]
        if let text = list?.stringValue, let data = text.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(Value.self, from: data), decoded.arrayValue != nil
        {
            list = decoded
        }
        if let list, !list.isNull {
            guard arguments["path"] == nil || arguments["path"]?.isNull == true else {
                throw FilesError.invalidArgument("Pass path or paths, not both")
            }
            guard let items = list.arrayValue else { throw FilesError.invalidArgument("paths must be an array") }
            let paths = try items.map { item -> String in
                guard let path = item.stringValue, !path.isEmpty else {
                    throw FilesError.invalidArgument("each of paths must be a path")
                }
                return path
            }
            guard (1 ... maximum).contains(paths.count) else {
                throw FilesError.invalidArgument("paths must have 1 through \(maximum) paths")
            }
            return (paths, true)
        }
        return ([try FilesTools.requiredString("path", in: arguments)], false)
    }

    // MARK: - Operations

    /// An open descriptor for an item that tags can be read from or written to: a file or a folder, never a link.
    private static func open(_ item: FilesAccess.Resolved) throws -> Int32 {
        let folder: FilesDirectory
        let descriptor: Int32
        if item.canonicalComponents.isEmpty {
            folder = try FilesDirectory.open(item.root, components: [], displayPath: item.displayPath)
            descriptor = dup(folder.fd)
        } else {
            folder = try FilesDirectory.openParent(of: item)
            guard let name = item.canonicalComponents.last else { throw FilesError.notFound(item.displayPath) }
            descriptor = openat(folder.fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard descriptor >= 0 else {
            let code = errno
            throw code == ENOENT ? FilesError.notFound(item.displayPath) : FilesError.posix(code, item.displayPath)
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.isRegularFile || info.isDirectory else {
            close(descriptor)
            throw FilesError.invalidArgument("\(item.displayPath) is not a file or folder, so it can't have tags")
        }
        return descriptor
    }

    private static func currentTags(of descriptor: Int32, displayPath: String) throws -> [Tag] {
        guard let data = try attribute(tagsAttribute, of: descriptor, displayPath: displayPath) else { return [] }
        return try decode(data, displayPath: displayPath)
    }

    private static func attribute(_ name: String, of descriptor: Int32, displayPath: String) throws -> Data? {
        let size = fgetxattr(descriptor, name, nil, 0, 0, 0)
        if size < 0 {
            if errno == ENOATTR { return nil }
            throw FilesError.posix(errno, displayPath)
        }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { fgetxattr(descriptor, name, $0.baseAddress, size, 0, 0) }
        guard read >= 0 else { throw FilesError.posix(errno, displayPath) }
        return data.prefix(read)
    }

    /// Stores an extended attribute, or removes it if there is no data, and returns 0 or the error's number.
    /// Tests replace it to make a write fail.
    nonisolated(unsafe) static var writeAttribute: (_ name: String, _ data: Data?, _ descriptor: Int32) -> Int32 = {
        name,
        data,
        descriptor in
        if let data {
            let result = data.withUnsafeBytes { fsetxattr(descriptor, name, $0.baseAddress, data.count, 0, 0) }
            return result == 0 ? 0 : errno
        }
        return fremovexattr(descriptor, name, 0) == 0 || errno == ENOATTR ? 0 : errno
    }

    private static func setAttribute(_ name: String, _ data: Data?, on descriptor: Int32, displayPath: String) throws {
        let code = writeAttribute(name, data, descriptor)
        guard code == 0 else { throw FilesError.posix(code, displayPath) }
    }

    static func tags(of item: FilesAccess.Resolved) throws -> [Tag] {
        let descriptor = try open(item)
        defer { close(descriptor) }
        return try currentTags(of: descriptor, displayPath: item.displayPath)
    }

    static func read(_ item: FilesAccess.Resolved) throws -> Value {
        ["path": .string(item.displayPath), "tags": .array(try tags(of: item).map(\.value))]
    }

    /// The tags an item ends up with, and the color each new tag takes: the one asked for, else the one the
    /// person gave the tag in Finder, else the one the item already has for it, else the color label it names.
    static func merged(
        _ current: [Tag],
        _ requests: [Request],
        mode: Mode,
        catalog: [String: Int],
        labels: [String]
    ) -> [Tag] {
        func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
        func lookup(_ table: [String: Int], _ name: String) -> Int? {
            table.first { same($0.key, name) }?.value
        }
        func resolved(_ request: Request) -> Tag {
            let existing = current.first { same($0.name, request.name) }
            let label = labels.firstIndex { same($0, request.name) }.flatMap { $0 > 0 ? $0 : nil }
            let color = request.color ?? lookup(catalog, request.name) ?? existing?.color ?? label ?? 0
            return Tag(name: existing?.name ?? request.name, color: color)
        }
        switch mode {
        case .replace:
            return requests.map(resolved)
        case .remove:
            return current.filter { tag in !requests.contains { same($0.name, tag.name) } }
        case .add:
            var tags = current
            for request in requests {
                let tag = resolved(request)
                if let index = tags.firstIndex(where: { same($0.name, tag.name) }) {
                    tags[index] = tag
                } else {
                    tags.append(tag)
                }
            }
            return tags
        }
    }

    /// Held from reading an item's tags to writing them, so that overlapping calls don't lose each other's tags.
    /// Tests hold it to make a change wait.
    static let changes = NSLock()

    /// Throws if a file has another hard link.
    /// Tags belong to the file, not to its name, so another link outside the shared folders would change too.
    private static func refuseHardLinks(_ descriptor: Int32, displayPath: String) throws {
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw FilesError.posix(errno, displayPath) }
        guard !status.isRegularFile || status.st_nlink <= 1 else { throw FilesError.hardLinked(displayPath) }
    }

    /// Changes an item's tags, and its color label to match them.
    ///
    /// The label is updated even if the tags already match, so that a call repairs one that an earlier call left
    /// behind. If the tags change and the label can't, the result has `partial` and the reason in `error`.
    ///
    /// Another change can hold the lock for a while, so `checkAllowed` runs after the wait, right before the first
    /// change, and stops the change if it throws.
    static func set(
        _ item: FilesAccess.Resolved,
        requests: [Request],
        mode: Mode,
        catalog: [String: Int],
        labels: [String],
        checkAllowed: () throws -> Void
    ) throws -> Value {
        let descriptor = try open(item)
        defer { close(descriptor) }
        try refuseHardLinks(descriptor, displayPath: item.displayPath)

        changes.lock()
        defer { changes.unlock() }
        let current = try currentTags(of: descriptor, displayPath: item.displayPath)
        let tags = merged(current, requests, mode: mode, catalog: catalog, labels: labels)
        let currentInfo = try attribute(finderInfoAttribute, of: descriptor, displayPath: item.displayPath)
        let info = finderInfo(currentInfo, color: tags.first { $0.color != 0 }?.color ?? 0)
        let tagsChange = tags != current
        let labelChanges = info != currentInfo
        if tagsChange || labelChanges {
            try checkAllowed()
            try refuseHardLinks(descriptor, displayPath: item.displayPath)
        }
        if tagsChange {
            try setAttribute(
                tagsAttribute,
                tags.isEmpty ? nil : try encode(tags),
                on: descriptor,
                displayPath: item.displayPath
            )
        }
        var labelError: (any Error)?
        if labelChanges {
            do {
                try setAttribute(finderInfoAttribute, info, on: descriptor, displayPath: item.displayPath)
            } catch {
                // Without a change to the tags, nothing changed, so this is an ordinary failure.
                guard tagsChange else { throw error }
                labelError = error
            }
        }
        var result: [String: Value] = [
            "path": .string(item.displayPath),
            "tags": .array(tags.map(\.value)),
            "changed": .bool(tagsChange || labelChanges),
        ]
        if let labelError {
            result["partial"] = true
            result["error"] = .string(
                "The tags changed, but the item's color label didn't. Make the same call again to update it. The error was: \(labelError.localizedDescription)"
            )
        }
        // iCloud Drive stores every tag's color as gray about a minute after a write. Finder still shows each tag
        // in the color it has in Finder's tag list.
        if tagsChange, tags.contains(where: { $0.color > 1 }),
            (try? item.url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
        {
            result["iCloudDrive"] = true
            result["note"] = .string(
                "This item is in iCloud Drive, which stores tag colors as gray. Finder shows each tag in the color it has in Finder's tag list."
            )
        }
        return .object(result)
    }

    // MARK: - The person's tag colors

    /// The names of the seven color labels, as Finder shows them, after the "None" entry.
    static func colorLabels() -> [String] {
        let labels = NSWorkspace.shared.fileLabels
        return labels.count == colorNames.count ? labels : colorNames.map(\.capitalized)
    }

    /// The colors the person gave these tags in Finder: the system applies Finder's tag list when a file is
    /// tagged by name. In the sandbox the list isn't readable, so tags without a color fall back to the item's
    /// own color or a matching color label.
    static let systemCatalog: Catalog = { names in localCatalog(names) }

    /// Tags a scratch file with the names and reads back the colors the system stored.
    /// Nothing in the shared folders is touched.
    static func localCatalog(_ names: [String]) -> [String: Int] {
        guard !names.isEmpty else { return [:] }
        let probe = FileManager.default.temporaryDirectory
            .appendingPathComponent("imcp-tag-colors-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: probe.path, contents: nil) else { return [:] }
        defer { try? FileManager.default.removeItem(at: probe) }
        do {
            try (probe as NSURL).setResourceValue(names, forKey: .tagNamesKey)
        } catch {
            return [:]
        }
        let descriptor = Darwin.open(probe.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return [:] }
        defer { close(descriptor) }
        guard let data = try? attribute(tagsAttribute, of: descriptor, displayPath: probe.lastPathComponent) else {
            return [:]
        }
        var colors: [String: Int] = [:]
        for tag in (try? decode(data, displayPath: probe.lastPathComponent)) ?? [] where tag.color != 0 {
            colors[tag.name] = tag.color
        }
        return colors
    }
}
