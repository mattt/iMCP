import Foundation
import MCP

/// One shared folder, as the roots tool reports it.
struct FilesRootStatus: Sendable, Equatable {
    enum State: String, Sendable {
        /// The folder resolved and can be used.
        case available
        /// The grant no longer resolves, so the person has to add the folder again.
        case needsReAdd = "needs-re-add"
    }

    var name: String
    var path: String?
    var state: State
}

/// Where the Files tools get the folders that the person shared.
///
/// The app reads them from the bookmarks that it stores; tests use fixed folders.
protocol FilesRootProviding: Sendable {
    func statuses() -> [FilesRootStatus]
    /// Runs `body` while the folders are open for access, and closes them afterwards.
    func withAccess<T>(_ body: (FilesAccess) throws -> T) throws -> T
}

/// The tools that read, search, and change the folders that the person shared.
///
/// The tools that change files are the service's write tools:
/// `ServiceWrites` lists them only while "Allow tools that make changes" is on, and each checks the setting again when it runs.
enum FilesTools {
    static let readToolNames: Set<String> = [
        "files_roots", "files_list", "files_stat", "files_read", "files_search", "files_tags",
    ]
    static let writeToolNames: Set<String> = [
        "files_write", "files_append", "files_mkdir", "files_move", "files_trash", "files_set_tags",
    ]

    /// Throws unless `isEnabled`, so that a tool changes nothing while "Allow tools that make changes" is off.
    /// `ServiceWrites` refuses the call first; this keeps the tools safe where they are called directly.
    static func requireEnabled(_ isEnabled: Bool, tool: String) throws {
        guard isEnabled else { throw WritesDisabledError(tool: tool) }
    }

    // MARK: - Arguments

    static func requiredString(_ name: String, in arguments: [String: Value]) throws -> String {
        guard let value = try string(name, in: arguments), !value.isEmpty else {
            throw FilesError.invalidArgument("\(name) is required")
        }
        return value
    }

    static func string(_ name: String, in arguments: [String: Value]) throws -> String? {
        guard let value = arguments[name], !value.isNull else { return nil }
        guard let string = value.stringValue else { throw FilesError.invalidArgument("\(name) must be a string") }
        return string
    }

    static func bool(_ name: String, in arguments: [String: Value]) throws -> Bool? {
        guard let value = arguments[name], !value.isNull else { return nil }
        guard let bool = value.boolValue else { throw FilesError.invalidArgument("\(name) must be true or false") }
        return bool
    }

    static func int(_ name: String, in arguments: [String: Value], default fallback: Int, range: ClosedRange<Int>)
        throws -> Int
    {
        guard let value = arguments[name], !value.isNull else { return fallback }
        guard let int = value.intValue else { throw FilesError.invalidArgument("\(name) must be an integer") }
        guard range.contains(int) else {
            throw FilesError.invalidArgument("\(name) must be \(range.lowerBound) through \(range.upperBound)")
        }
        return int
    }

    /// How long a search may run, in seconds, kept within its limits.
    static func timeBudget(in arguments: [String: Value]) throws -> Double {
        guard let value = arguments["timeBudgetSeconds"], !value.isNull else { return FilesLimits.defaultSearchSeconds }
        guard let number = value.doubleValue ?? value.intValue.map(Double.init) else {
            throw FilesError.invalidArgument("timeBudgetSeconds must be a number")
        }
        return min(max(number, 1), FilesLimits.maximumSearchSeconds)
    }

    /// The precondition that a write passes, from its two optional arguments.
    static func precondition(in arguments: [String: Value]) throws -> FilesOperations.Precondition {
        var precondition = FilesOperations.Precondition()
        if let text = try string("expectedModified", in: arguments) {
            guard let date = FilesDate.parse(text) else {
                throw FilesError.invalidArgument(
                    "expectedModified must be a date like \"2026-11-16T09:30:00.250Z\", as files_stat returns it"
                )
            }
            precondition.modified = date
        }
        if let hash = try string("expectedSha256", in: arguments) {
            precondition.sha256 = hash.lowercased()
        }
        return precondition
    }

    /// Runs file system work off the cooperative threads, since a search can take a while.
    private static func run<T: Sendable>(
        _ provider: any FilesRootProviding,
        _ body: @escaping @Sendable (FilesAccess) throws -> T
    ) async throws -> T {
        try await Task.detached { try provider.withAccess(body) }.value
    }

    /// Runs `body` as `run` does, and lets it ask whether the caller was cancelled in the meantime.
    private static func runCancellable<T: Sendable>(
        _ provider: any FilesRootProviding,
        _ body: @escaping @Sendable (_ access: FilesAccess, _ isCancelled: () -> Bool) throws -> T
    ) async throws -> T {
        let task = Task.detached { try provider.withAccess { try body($0) { Task.isCancelled } } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - Tools

    static func tools(
        provider: any FilesRootProviding,
        isEnabled: @escaping @Sendable () -> Bool
    ) -> [Tool] {
        readTools(provider: provider, isEnabled: isEnabled) + writeTools(provider: provider, isEnabled: isEnabled)
    }

    private static let pathDescription =
        "The shared folder's name, then the path inside it, such as \"Documents/Taxes/2025.pdf\". Shared folders are listed by files_roots"

    static func readTools(provider: any FilesRootProviding, isEnabled: @escaping @Sendable () -> Bool) -> [Tool] {
        [
            Tool(
                name: "files_roots",
                description:
                    "List the folders that the person shared with iMCP, and whether each can be used. Every other Files tool takes a path that starts with one of these names. Also says whether changing files is allowed (\"Allow tools that make changes\" in Files settings).",
                inputSchema: .object(properties: [:], additionalProperties: false),
                annotations: .init(title: "List Shared Folders", readOnlyHint: true, openWorldHint: false)
            ) { _ in
                let statuses = provider.statuses()
                var folders: [Value] = []
                for status in statuses {
                    var folder: [String: Value] = [
                        "name": .string(status.name),
                        "status": .string(status.state.rawValue),
                    ]
                    if let path = status.path { folder["path"] = .string(path) }
                    folders.append(.object(folder))
                }
                return [
                    "folders": .array(folders),
                    "changesAllowed": .bool(isEnabled()),
                ] as Value
            },

            Tool(
                name: "files_list",
                description:
                    "List the files and folders directly inside a folder, sorted by name, a page at a time. Hidden files (names that start with a dot) are left out unless includeHidden is true. The result has nextOffset when there are more entries: pass it as offset to get them.",
                inputSchema: .object(
                    properties: [
                        "path": .string(description: pathDescription),
                        "glob": .string(
                            description: "Only names that match this pattern, ignoring case, such as \"*.md\""
                        ),
                        "includeHidden": .boolean(description: "Include hidden files", default: false),
                        "limit": .integer(
                            description: "Entries per page",
                            default: .int(FilesLimits.defaultListLimit),
                            minimum: 1,
                            maximum: FilesLimits.maximumListLimit
                        ),
                        "offset": .integer(description: "Entries to skip, from nextOffset", default: 0, minimum: 0),
                    ],
                    required: ["path"],
                    additionalProperties: false
                ),
                annotations: .init(title: "List Files", readOnlyHint: true, openWorldHint: false)
            ) { arguments in
                let path = try requiredString("path", in: arguments)
                let glob = try string("glob", in: arguments)
                let includeHidden = try bool("includeHidden", in: arguments) ?? false
                let limit = try int(
                    "limit",
                    in: arguments,
                    default: FilesLimits.defaultListLimit,
                    range: 1 ... FilesLimits.maximumListLimit
                )
                let offset = try int("offset", in: arguments, default: 0, range: 0 ... Int.max)
                return try await run(provider) { access in
                    try FilesOperations.list(
                        try access.resolve(path),
                        glob: glob,
                        includeHidden: includeHidden,
                        offset: offset,
                        limit: limit
                    )
                }
            },

            Tool(
                name: "files_stat",
                description:
                    "Describe a file or folder: its type, size, dates, and Finder tags. The modified date is what files_write takes as expectedModified; includeHash adds the SHA-256 that it takes as expectedSha256.",
                inputSchema: .object(
                    properties: [
                        "path": .string(description: pathDescription),
                        "includeHash": .boolean(
                            description:
                                "Include the SHA-256 of a file's content, for files up to \(FilesLimits.maximumHashBytes) bytes",
                            default: false
                        ),
                    ],
                    required: ["path"],
                    additionalProperties: false
                ),
                annotations: .init(title: "Describe File", readOnlyHint: true, openWorldHint: false)
            ) { arguments in
                let path = try requiredString("path", in: arguments)
                let includeHash = try bool("includeHash", in: arguments) ?? false
                return try await run(provider) { access in
                    try FilesOperations.stat(
                        try access.resolve(path),
                        linkItem: try access.resolve(path, followingFinalSymlink: false),
                        includeHash: includeHash
                    )
                }
            },

            Tool(
                name: "files_read",
                description:
                    "Read a file. Text comes back as text, decoded from UTF-8, UTF-16, or Windows text, up to maxBytes at a time: when truncated is true, pass nextOffset as offset for the next part. A binary file comes back as base64 if it is no larger than \(FilesLimits.maximumBinaryBytes) bytes, and is refused otherwise unless format is \"base64\", which returns it in pieces of up to \(FilesLimits.maximumBinaryBytes) bytes.",
                inputSchema: .object(
                    properties: [
                        "path": .string(description: pathDescription),
                        "format": .string(
                            description:
                                "auto reads text as text and binary as base64; text refuses a binary file; base64 returns the raw bytes",
                            default: .string(FilesOperations.ReadFormat.auto.rawValue),
                            enum: FilesOperations.ReadFormat.allCases.map { .string($0.rawValue) }
                        ),
                        "maxBytes": .integer(
                            description: "The most bytes to read in this call",
                            default: .int(FilesLimits.defaultReadBytes),
                            minimum: 1,
                            maximum: FilesLimits.maximumReadBytes
                        ),
                        "offset": .integer(
                            description: "The byte to start at, from nextOffset of a truncated read",
                            default: 0,
                            minimum: 0
                        ),
                    ],
                    required: ["path"],
                    additionalProperties: false
                ),
                annotations: .init(title: "Read File", readOnlyHint: true, openWorldHint: false)
            ) { arguments in
                let path = try requiredString("path", in: arguments)
                let formatName = try string("format", in: arguments) ?? FilesOperations.ReadFormat.auto.rawValue
                guard let format = FilesOperations.ReadFormat(rawValue: formatName) else {
                    throw FilesError.invalidArgument("format must be auto, text, or base64")
                }
                let maxBytes = try int(
                    "maxBytes",
                    in: arguments,
                    default: FilesLimits.defaultReadBytes,
                    range: 1 ... FilesLimits.maximumReadBytes
                )
                let offset = try int("offset", in: arguments, default: 0, range: 0 ... Int.max)
                return try await run(provider) { access in
                    try FilesOperations.read(
                        try access.resolve(path),
                        offset: offset,
                        maxBytes: maxBytes,
                        format: format
                    )
                }
            },

            Tool(
                name: "files_search",
                description:
                    "Search the shared folders for files by name, and optionally for text inside them. A name with * ? or [ is a glob; any other name matches a part of the file name. Content is searched in text files up to \(FilesLimits.maximumSearchFileBytes) bytes, ignoring case, and each match is a line. The search stops at limit matches or when its time budget ends, and the result says if either happened. Hidden files are left out unless includeHidden is true.",
                inputSchema: .object(
                    properties: [
                        "path": .string(
                            description:
                                "Where to search: a shared folder or a folder inside one. Leave it out to search every shared folder"
                        ),
                        "name": .string(
                            description: "A glob, or part of a file name, such as \"*.swift\" or \"invoice\""
                        ),
                        "content": .string(description: "Text to find inside files"),
                        "includeHidden": .boolean(description: "Include hidden files and folders", default: false),
                        "limit": .integer(
                            description: "The most matches to return",
                            default: .int(FilesLimits.defaultSearchLimit),
                            minimum: 1,
                            maximum: FilesLimits.maximumSearchLimit
                        ),
                        "timeBudgetSeconds": .number(
                            description: "How long to search before stopping",
                            default: .double(FilesLimits.defaultSearchSeconds),
                            minimum: 1,
                            maximum: FilesLimits.maximumSearchSeconds
                        ),
                    ],
                    additionalProperties: false
                ),
                annotations: .init(title: "Search Files", readOnlyHint: true, openWorldHint: false)
            ) { arguments in
                let path = try string("path", in: arguments)
                let name = try string("name", in: arguments)
                let content = try string("content", in: arguments)
                guard name?.isEmpty == false || content?.isEmpty == false else {
                    throw FilesError.invalidArgument("Pass name, content, or both")
                }
                let includeHidden = try bool("includeHidden", in: arguments) ?? false
                let limit = try int(
                    "limit",
                    in: arguments,
                    default: FilesLimits.defaultSearchLimit,
                    range: 1 ... FilesLimits.maximumSearchLimit
                )
                let seconds = try timeBudget(in: arguments)
                return try await run(provider) { access in
                    let scopes: [FilesAccess.Resolved]
                    if let path {
                        scopes = [try access.resolve(path)]
                    } else {
                        guard !access.roots.isEmpty else { throw FilesError.noFolders }
                        scopes = try access.roots.map { try access.resolve($0.name) }
                    }
                    return try FilesOperations.search(
                        in: scopes,
                        name: name?.isEmpty == false ? name : nil,
                        content: content?.isEmpty == false ? content : nil,
                        includeHidden: includeHidden,
                        limit: limit,
                        seconds: seconds
                    )
                }
            },
            Tool(
                name: "files_tags",
                description:
                    "Read the Finder tags on a file or folder, or on up to \(maximumTagReads) of them with paths. Each tag has its name and the color stored on the item for it (none, gray, green, purple, blue, yellow, red, or orange). Finder shows a tag in the color it has in Finder's tag list, which can differ: iCloud Drive stores every color as gray. The result also lists the names of Finder's seven color labels, in colorLabels, as the person has named them.",
                inputSchema: .object(
                    properties: [
                        "path": .string(description: pathDescription),
                        "paths": .array(
                            description: "Several paths, written the same way, instead of path",
                            items: .string(),
                            maxItems: maximumTagReads
                        ),
                    ],
                    additionalProperties: false
                ),
                annotations: .init(title: "Read Finder Tags", readOnlyHint: true, openWorldHint: false)
            ) { arguments in
                let (paths, isBatch) = try FilesTags.paths(in: arguments, maximum: maximumTagReads)
                let labels = labelsValue()
                return try await run(provider) { access in
                    guard isBatch else {
                        guard case .object(var value) = try FilesTags.read(try access.resolve(paths[0])) else {
                            return Value.null
                        }
                        value["colorLabels"] = labels
                        return .object(value)
                    }
                    var items: [Value] = []
                    var failed: [Value] = []
                    for path in paths {
                        do {
                            items.append(try FilesTags.read(try access.resolve(path)))
                        } catch {
                            failed.append(["path": .string(path), "error": .string(error.localizedDescription)])
                        }
                    }
                    return ["items": .array(items), "failed": .array(failed), "colorLabels": labels] as Value
                }
            },
        ]
    }

    static let maximumTagReads = 200
    static let maximumTagWrites = 500
    /// The most tags that one call can name.
    static let maximumTags = 100

    /// Finder's color labels by color, as the person named them.
    private static func labelsValue() -> Value {
        let labels = FilesTags.colorLabels()
        var value: [String: Value] = [:]
        for (index, color) in FilesTags.colorNames.enumerated() where index > 0 {
            value[color] = .string(labels[index])
        }
        return .object(value)
    }

    private static let settingName = "\"Allow tools that make changes\" in iMCP's Files settings"

    static func writeTools(
        provider: any FilesRootProviding,
        isEnabled: @escaping @Sendable () -> Bool
    ) -> [Tool] {
        [
            Tool(
                name: "files_write",
                description:
                    "Write a text file, up to \(FilesLimits.maximumWriteBytes) bytes, in UTF-8. A new file is created in a folder that exists. A file that already exists is replaced only if you pass expectedModified or expectedSha256 from files_stat or files_read and the file still matches, or pass overwrite true; a replaced file doesn't go to the Trash. Allowed only while \(settingName) is on.",
                inputSchema: .object(
                    properties: [
                        "path": .string(description: pathDescription),
                        "content": .string(description: "The text to write"),
                        "overwrite": .boolean(
                            description: "Replace the file if it exists, whatever it contains now",
                            default: false
                        ),
                        "expectedModified": .string(
                            description:
                                "The file's modified date as you read it. The write is refused if the file has changed since"
                        ),
                        "expectedSha256": .string(
                            description:
                                "The SHA-256 of the file's content as you read it. The write is refused if the file has changed since"
                        ),
                    ],
                    required: ["path", "content"],
                    additionalProperties: false
                ),
                annotations: .init(
                    title: "Write File",
                    readOnlyHint: false,
                    destructiveHint: true,
                    idempotentHint: true,
                    openWorldHint: false
                )
            ) { arguments in
                try requireEnabled(isEnabled(), tool: "files_write")
                let path = try requiredString("path", in: arguments)
                guard let content = try string("content", in: arguments) else {
                    throw FilesError.invalidArgument("content is required")
                }
                let overwrite = try bool("overwrite", in: arguments) ?? false
                let precondition = try precondition(in: arguments)
                return try await run(provider) { access in
                    try FilesOperations.write(
                        try access.resolve(path),
                        content: content,
                        overwrite: overwrite,
                        precondition: precondition
                    )
                }
            },

            Tool(
                name: "files_append",
                description:
                    "Add text to the end of a file, up to \(FilesLimits.maximumWriteBytes) bytes per call. The text is added in the file's own encoding (UTF-8, UTF-16, or Windows text), and refused if the encoding isn't clear or doesn't have a character. It never changes what is already in the file. Allowed only while \(settingName) is on.",
                inputSchema: .object(
                    properties: [
                        "path": .string(description: pathDescription),
                        "content": .string(description: "The text to add"),
                        "createIfMissing": .boolean(description: "Create the file if it doesn't exist", default: false),
                    ],
                    required: ["path", "content"],
                    additionalProperties: false
                ),
                annotations: .init(
                    title: "Append to File",
                    readOnlyHint: false,
                    destructiveHint: false,
                    idempotentHint: false,
                    openWorldHint: false
                )
            ) { arguments in
                try requireEnabled(isEnabled(), tool: "files_append")
                let path = try requiredString("path", in: arguments)
                guard let content = try string("content", in: arguments) else {
                    throw FilesError.invalidArgument("content is required")
                }
                let create = try bool("createIfMissing", in: arguments) ?? false
                return try await run(provider) { access in
                    try FilesOperations.append(try access.resolve(path), content: content, createIfMissing: create)
                }
            },

            Tool(
                name: "files_mkdir",
                description:
                    "Create a folder, and the folders above it that don't exist yet. It does nothing if the folder already exists. Allowed only while \(settingName) is on.",
                inputSchema: .object(
                    properties: ["path": .string(description: pathDescription)],
                    required: ["path"],
                    additionalProperties: false
                ),
                annotations: .init(
                    title: "Create Folder",
                    readOnlyHint: false,
                    destructiveHint: false,
                    idempotentHint: true,
                    openWorldHint: false
                )
            ) { arguments in
                try requireEnabled(isEnabled(), tool: "files_mkdir")
                let path = try requiredString("path", in: arguments)
                return try await run(provider) { access in
                    try FilesOperations.makeDirectory(try access.resolve(path))
                }
            },

            Tool(
                name: "files_move",
                description:
                    "Move or rename a file or folder. Both paths must be in shared folders, the folder that holds the destination must exist, and the destination must not. A symbolic link is moved itself. Allowed only while \(settingName) is on.",
                inputSchema: .object(
                    properties: [
                        "from": .string(description: pathDescription),
                        "to": .string(description: "The new path, written the same way"),
                    ],
                    required: ["from", "to"],
                    additionalProperties: false
                ),
                annotations: .init(
                    title: "Move File",
                    readOnlyHint: false,
                    destructiveHint: false,
                    idempotentHint: false,
                    openWorldHint: false
                )
            ) { arguments in
                try requireEnabled(isEnabled(), tool: "files_move")
                let from = try requiredString("from", in: arguments)
                let to = try requiredString("to", in: arguments)
                return try await run(provider) { access in
                    try FilesOperations.move(
                        try access.resolve(from, followingFinalSymlink: false),
                        to: try access.resolve(to, followingFinalSymlink: false)
                    )
                }
            },

            Tool(
                name: "files_trash",
                description:
                    "Move a file or folder to the Trash, where the person can put it back. iMCP never deletes anything for good. A symbolic link is trashed itself. Allowed only while \(settingName) is on.",
                inputSchema: .object(
                    properties: ["path": .string(description: pathDescription)],
                    required: ["path"],
                    additionalProperties: false
                ),
                annotations: .init(
                    title: "Move to Trash",
                    readOnlyHint: false,
                    destructiveHint: true,
                    idempotentHint: false,
                    openWorldHint: false
                )
            ) { arguments in
                try requireEnabled(isEnabled(), tool: "files_trash")
                let path = try requiredString("path", in: arguments)
                return try await run(provider) { access in
                    try FilesOperations.trash(try access.resolve(path, followingFinalSymlink: false))
                }
            },
            Tool(
                name: "files_set_tags",
                description:
                    "Set the Finder tags of a file or folder, or of up to \(maximumTagWrites) of them with paths, in one call. mode add (the default) adds the tags and keeps the others, replace makes them the only tags, and remove takes them off. Each tag is a name, with an optional color (none, gray, green, purple, blue, yellow, red, or orange). A tag without a color takes the color the person gave it in Finder; if it has none there, it keeps the color the item already has for it, and a tag named like one of Finder's color labels (see files_tags) takes that label's color. Items in iCloud Drive say so (iCloudDrive): iCloud stores tag colors as gray, and Finder still shows each tag in the color it has in Finder's tag list. Paths that can't be tagged are listed in failed, and the others are still tagged. An item with partial true has its new tags, but its color label didn't change: error says why, and the same call again updates it. If the call is cancelled or changes are turned off partway, it stops: stopped says why, items lists what was already done, and notAttempted lists the rest. A file with more than one hard link is refused. Allowed only while \(settingName) is on.",
                inputSchema: .object(
                    properties: [
                        "path": .string(description: pathDescription),
                        "paths": .array(
                            description: "Several paths, written the same way, instead of path",
                            items: .string(),
                            maxItems: maximumTagWrites
                        ),
                        "tags": .array(
                            description: "The tags, up to \(maximumTags). For remove, only the names matter",
                            items: .object(
                                properties: [
                                    "name": .string(description: "The tag's name, such as \"Work\" or \"Red\""),
                                    "color": .string(
                                        description:
                                            "The tag's Finder color. Leave it out to use the color the tag has in Finder",
                                        enum: FilesTags.colorNames.map { .string($0) }
                                    ),
                                ],
                                required: ["name"],
                                additionalProperties: false
                            ),
                            maxItems: maximumTags
                        ),
                        "mode": .string(
                            description:
                                "add keeps the item's other tags; replace removes them; remove takes the named tags off",
                            default: .string(FilesTags.Mode.add.rawValue),
                            enum: FilesTags.Mode.allCases.map { .string($0.rawValue) }
                        ),
                    ],
                    required: ["tags"],
                    additionalProperties: false
                ),
                annotations: .init(
                    title: "Set Finder Tags",
                    readOnlyHint: false,
                    destructiveHint: true,
                    idempotentHint: true,
                    openWorldHint: false
                )
            ) { arguments in
                try requireEnabled(isEnabled(), tool: "files_set_tags")
                try arguments.rejectUnknownKeys(allowed: ["path", "paths", "tags", "mode"])
                let (paths, isBatch) = try FilesTags.paths(in: arguments, maximum: maximumTagWrites)
                let requests = try FilesTags.requests(in: arguments, maximum: maximumTags)
                let modeName = try string("mode", in: arguments) ?? FilesTags.Mode.add.rawValue
                guard let mode = FilesTags.Mode(rawValue: modeName) else {
                    throw FilesError.invalidArgument("mode must be add, replace, or remove")
                }
                let unnamedColors = mode == .remove ? [] : requests.filter { $0.color == nil }.map(\.name)
                let catalog = await tagCatalog(unnamedColors)
                let labels = FilesTags.colorLabels()
                return try await runCancellable(provider) { access, isCancelled in
                    // The person can turn changes off, or the client can cancel, at any point in a batch.
                    func checkAllowed() throws {
                        if isCancelled() { throw CancellationError() }
                        try requireEnabled(isEnabled(), tool: "files_set_tags")
                    }
                    try checkAllowed()
                    guard isBatch else {
                        return try FilesTags.set(
                            try access.resolve(paths[0]),
                            requests: requests,
                            mode: mode,
                            catalog: catalog,
                            labels: labels,
                            checkAllowed: checkAllowed
                        )
                    }
                    var items: [Value] = []
                    var failed: [Value] = []
                    var changed = 0
                    var stopped: String?
                    for path in paths {
                        do {
                            try checkAllowed()
                            let result = try FilesTags.set(
                                try access.resolve(path),
                                requests: requests,
                                mode: mode,
                                catalog: catalog,
                                labels: labels,
                                checkAllowed: checkAllowed
                            )
                            if result.objectValue?["changed"]?.boolValue == true { changed += 1 }
                            items.append(result)
                        } catch let error where error is CancellationError || error is WritesDisabledError {
                            guard !items.isEmpty else { throw error }
                            stopped =
                                error is CancellationError ? "The call was cancelled." : error.localizedDescription
                            break
                        } catch {
                            failed.append(["path": .string(path), "error": .string(error.localizedDescription)])
                        }
                    }
                    guard !items.isEmpty else {
                        throw FilesError.invalidArgument(
                            "No path could be tagged: "
                                + failed.compactMap { $0.objectValue?["error"]?.stringValue }.prefix(3)
                                .joined(separator: "; ")
                        )
                    }
                    var result: [String: Value] = [
                        "items": .array(items),
                        "failed": .array(failed),
                        "changed": .int(changed),
                    ]
                    if let stopped {
                        result["stopped"] = .string(stopped)
                        result["notAttempted"] = .array(
                            paths.dropFirst(items.count + failed.count).map { .string($0) }
                        )
                    }
                    return Value.object(result)
                }
            },
        ]
    }

    /// Where `files_set_tags` looks up the colors the person gave tags in Finder. Tests replace it.
    nonisolated(unsafe) static var tagCatalog: FilesTags.Catalog = FilesTags.systemCatalog
}
