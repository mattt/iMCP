import Foundation
import MCP
import XCTest
import os

/// These tests use temporary folders only.
final class FilesTests: XCTestCase {
    private var temporary: URL!
    /// The shared folder, `<temporary>/Shared`.
    private var shared: URL!
    /// A folder next to the shared one, whose name starts with the shared folder's name.
    private var sibling: URL!
    private var access: FilesAccess!
    private var systemMoveToTrash: ((URL) throws -> URL?)?

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("imcp-files-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Resolve /var to /private/var, as the app does for a shared folder.
        temporary = URL(fileURLWithPath: try XCTUnwrap(FilesAccess.realPath(base.path)))
        shared = temporary.appendingPathComponent("Shared")
        sibling = temporary.appendingPathComponent("Shared-private")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        access = FilesAccess(roots: [FilesRoot(name: "Shared", url: shared)])
        // Items go to a Trash of the test's own, never the person's. It's named .Trash, as the real one is,
        // because the trash check looks for that name in where the item ended up.
        let trash = temporary.appendingPathComponent(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        systemMoveToTrash = FilesOperations.moveToTrash
        FilesOperations.moveToTrash = { url in
            let destination = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
    }

    override func tearDownWithError() throws {
        if let systemMoveToTrash { FilesOperations.moveToTrash = systemMoveToTrash }
        try? FileManager.default.removeItem(at: temporary)
    }

    private func write(_ text: String, to name: String, in directory: URL? = nil) throws -> URL {
        let url = (directory ?? shared).appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func text(at url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func link(_ name: String, to target: URL) throws {
        try FileManager.default.createSymbolicLink(
            at: shared.appendingPathComponent(name),
            withDestinationURL: target
        )
    }

    private func assertRefused(
        _ path: String,
        _ expected: (FilesError) -> Bool,
        followingFinalSymlink: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(
            try access.resolve(path, followingFinalSymlink: followingFinalSymlink),
            file: file,
            line: line
        ) {
            guard let error = $0 as? FilesError else { return XCTFail("\($0)", file: file, line: line) }
            XCTAssertTrue(expected(error), "\(error)", file: file, line: line)
        }
    }

    // MARK: - Confinement

    func testResolvesPathsInsideTheSharedFolder() throws {
        _ = try write("a", to: "a.txt")
        let file = try access.resolve("Shared/a.txt")
        XCTAssertEqual(file.url, shared.appendingPathComponent("a.txt"))
        XCTAssertEqual(file.displayPath, "Shared/a.txt")
        XCTAssertTrue(try access.resolve("Shared").isRoot)
        XCTAssertEqual(try access.resolve("Shared/./a.txt").displayPath, "Shared/a.txt")
        // A file that doesn't exist yet resolves, so that it can be created.
        XCTAssertEqual(try access.resolve("Shared/new/deeper.txt").url, shared.appendingPathComponent("new/deeper.txt"))
    }

    func testRefusesParentComponentsAndAbsolutePaths() {
        assertRefused("Shared/../Shared-private/x") { if case .invalidPath = $0 { true } else { false } }
        assertRefused("Shared/a/../../x") { if case .invalidPath = $0 { true } else { false } }
        assertRefused("/etc/passwd") { if case .invalidPath = $0 { true } else { false } }
        assertRefused("~/Documents") { if case .invalidPath = $0 { true } else { false } }
        assertRefused("") { if case .invalidPath = $0 { true } else { false } }
        assertRefused("Shared/a\0b") { if case .invalidPath = $0 { true } else { false } }
    }

    func testRefusesAFolderThatIsNotShared() {
        assertRefused("Shared-private/x") { if case .unknownFolder = $0 { true } else { false } }
        assertRefused("shared/x") { if case .unknownFolder = $0 { true } else { false } }
        XCTAssertThrowsError(try FilesAccess(roots: []).resolve("Shared/x")) {
            XCTAssertEqual($0 as? FilesError, .noFolders)
        }
    }

    func testRefusesASymlinkToAPlaceOutsideTheSharedFolder() throws {
        let outside = try write("secret", to: "secret.txt", in: sibling)
        try link("to-file", to: outside)
        try link("to-folder", to: sibling)
        try link("to-etc", to: URL(fileURLWithPath: "/etc"))
        assertRefused("Shared/to-file") { if case .escapesFolder = $0 { true } else { false } }
        assertRefused("Shared/to-folder/secret.txt") { if case .escapesFolder = $0 { true } else { false } }
        // Creating a file through a link to an outside folder is refused as well.
        assertRefused("Shared/to-folder/new.txt") { if case .escapesFolder = $0 { true } else { false } }
        assertRefused("Shared/to-etc/hosts") { if case .escapesFolder = $0 { true } else { false } }
        // Nothing was created outside.
        XCTAssertFalse(FileManager.default.fileExists(atPath: sibling.appendingPathComponent("new.txt").path))
    }

    func testAllowsASymlinkThatStaysInside() throws {
        _ = try write("a", to: "a.txt")
        try link("inside", to: shared.appendingPathComponent("a.txt"))
        XCTAssertEqual(try access.resolve("Shared/inside").url, shared.appendingPathComponent("a.txt"))
    }

    func testRefusesADanglingSymlink() throws {
        try link("dangling", to: shared.appendingPathComponent("missing.txt"))
        assertRefused("Shared/dangling") { if case .danglingSymlink = $0 { true } else { false } }
        // Moving or trashing acts on the link, which is inside the folder.
        let item = try access.resolve("Shared/dangling", followingFinalSymlink: false)
        XCTAssertEqual(item.url, shared.appendingPathComponent("dangling"))
    }

    func testActingOnALinkDoesNotFollowItOutside() throws {
        let outside = try write("secret", to: "secret.txt", in: sibling)
        try link("to-file", to: outside)
        let item = try access.resolve("Shared/to-file", followingFinalSymlink: false)
        XCTAssertEqual(item.url, shared.appendingPathComponent("to-file"))
        // Trashing it removes the link and leaves what it points to.
        XCTAssertThrowsError(try access.resolve("Shared/to-file/../x"))
    }

    func testRefusesARootThatMovedOrBecameALink() throws {
        let moved = FilesAccess(roots: [FilesRoot(name: "Gone", url: temporary.appendingPathComponent("Gone"))])
        XCTAssertThrowsError(try moved.resolve("Gone/x")) {
            XCTAssertEqual($0 as? FilesError, .folderUnavailable("Gone"))
        }
        let alias = temporary.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: shared)
        let linked = FilesAccess(roots: [FilesRoot(name: "Alias", url: alias)])
        XCTAssertThrowsError(try linked.resolve("Alias/x")) {
            XCTAssertEqual($0 as? FilesError, .folderUnavailable("Alias"))
        }
    }

    // MARK: - Photos libraries

    func testRefusesAPhotosLibraryAndWhatIsInsideIt() throws {
        let library = shared.appendingPathComponent("Photos Library.photoslibrary")
        try FileManager.default.createDirectory(
            at: library.appendingPathComponent("database"),
            withIntermediateDirectories: true
        )
        _ = try write("db", to: "Photos.sqlite", in: library.appendingPathComponent("database"))
        for path in [
            "Shared/Photos Library.photoslibrary",
            "Shared/Photos Library.photoslibrary/database/Photos.sqlite",
            "Shared/Other.PhotosLibrary/x",
            "Shared/Photos Library.photoslibrary/new.txt",
        ] {
            assertRefused(path) { if case .photosLibrary = $0 { true } else { false } }
        }
        // A link inside the folder to a library inside the folder is refused after resolution.
        try link("shortcut", to: library)
        assertRefused("Shared/shortcut/database") { if case .photosLibrary = $0 { true } else { false } }
        assertRefused("Shared/shortcut") { if case .photosLibrary = $0 { true } else { false } }
    }

    func testListingAndSearchSkipPhotosLibraries() throws {
        let library = shared.appendingPathComponent("Photos Library.photoslibrary")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        _ = try write("needle", to: "inside.txt", in: library)
        _ = try write("needle", to: "outside.txt")

        let listing = try FilesOperations.list(
            try access.resolve("Shared"),
            glob: nil,
            includeHidden: false,
            offset: 0,
            limit: 100
        )
        XCTAssertEqual(
            listing.objectValue?["entries"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue },
            ["outside.txt"]
        )

        let result = try FilesOperations.search(
            in: [try access.resolve("Shared")],
            name: nil,
            content: "needle",
            includeHidden: false,
            limit: 10,
            seconds: 5
        )
        XCTAssertEqual(result.objectValue?["matches"]?.arrayValue?.count, 1)
    }

    func testTheStoreRefusesToShareAPhotosLibrary() throws {
        let suite = "imcp-files-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FilesRootStore(defaults: defaults)

        let library = shared.appendingPathComponent("Photos Library.photoslibrary")
        let inside = library.appendingPathComponent("originals")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        for url in [library, inside] {
            XCTAssertThrowsError(try store.add(url)) {
                guard case FilesRootStore.AddError.photosLibrary = $0 else { return XCTFail("\($0)") }
            }
        }
        // A link to a library is refused after it is resolved.
        try link("shortcut", to: library)
        XCTAssertThrowsError(try store.add(shared.appendingPathComponent("shortcut")))
        XCTAssertThrowsError(try store.add(URL(fileURLWithPath: "/"))) {
            guard case FilesRootStore.AddError.wholeDisk = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertTrue(store.grants().isEmpty)
    }

    func testUniqueNamesForFoldersWithTheSameName() {
        XCTAssertEqual(FilesRootStore.uniqueName("Docs", among: []), "Docs")
        XCTAssertEqual(FilesRootStore.uniqueName("Docs", among: ["Docs"]), "Docs 2")
        XCTAssertEqual(FilesRootStore.uniqueName("Docs", among: ["Docs", "Docs 2"]), "Docs 3")
    }

    // MARK: - Listing and paging

    func testPagingCoversEveryItemOnce() {
        let items = Array(1 ... 7)
        var seen: [Int] = []
        var offset = 0
        while true {
            let page = FilesPaging.page(of: items, offset: offset, limit: 3)
            seen += page.items
            guard let next = page.nextOffset else { break }
            offset = next
        }
        XCTAssertEqual(seen, items)
        XCTAssertNil(FilesPaging.page(of: items, offset: 4, limit: 3).nextOffset)
        XCTAssertEqual(FilesPaging.page(of: items, offset: 99, limit: 3).items, [])
    }

    func testListingPagesSortsAndFilters() throws {
        for name in ["b.md", "a.md", "C.txt", ".hidden.md", "d.md"] { _ = try write("x", to: name) }
        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent("sub"),
            withIntermediateDirectories: true
        )
        let directory = try access.resolve("Shared")

        func names(_ value: Value) -> [String] {
            value.objectValue?["entries"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue } ?? []
        }
        let first = try FilesOperations.list(directory, glob: nil, includeHidden: false, offset: 0, limit: 3)
        XCTAssertEqual(names(first), ["a.md", "b.md", "C.txt"])
        XCTAssertEqual(first.objectValue?["total"], .int(5))
        XCTAssertEqual(first.objectValue?["nextOffset"], .int(3))
        let second = try FilesOperations.list(directory, glob: nil, includeHidden: false, offset: 3, limit: 3)
        XCTAssertEqual(names(second), ["d.md", "sub"])
        XCTAssertEqual(second.objectValue?["nextOffset"], .null)

        let markdown = try FilesOperations.list(directory, glob: "*.MD", includeHidden: false, offset: 0, limit: 10)
        XCTAssertEqual(names(markdown), ["a.md", "b.md", "d.md"])
        let hidden = try FilesOperations.list(directory, glob: "*.md", includeHidden: true, offset: 0, limit: 10)
        XCTAssertEqual(names(hidden), [".hidden.md", "a.md", "b.md", "d.md"])
    }

    func testListingSortsNamesInFinderOrder() throws {
        // Where É sorts among E names depends on the locale,
        // but in each locale in `Locale.availableIdentifiers`, it comes before I and Z.
        for name in ["Zebra.md", "item 10.md", "Éclair.md", "Item 2.md"] { _ = try write("x", to: name) }
        let directory = try access.resolve("Shared")

        let listing = try FilesOperations.list(directory, glob: nil, includeHidden: false, offset: 0, limit: 10)
        XCTAssertEqual(
            listing.objectValue?["entries"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue },
            ["Éclair.md", "Item 2.md", "item 10.md", "Zebra.md"]
        )
    }

    func testListingAFileIsAnError() throws {
        _ = try write("x", to: "a.txt")
        XCTAssertThrowsError(
            try FilesOperations.list(
                try access.resolve("Shared/a.txt"),
                glob: nil,
                includeHidden: false,
                offset: 0,
                limit: 5
            )
        ) { XCTAssertEqual($0 as? FilesError, .notADirectory("Shared/a.txt")) }
    }

    // MARK: - Reading

    private func read(
        _ path: String,
        offset: Int = 0,
        maxBytes: Int = FilesLimits.defaultReadBytes,
        format: FilesOperations.ReadFormat = .auto
    ) throws -> [String: Value] {
        try FilesOperations.read(try access.resolve(path), offset: offset, maxBytes: maxBytes, format: format)
            .objectValue ?? [:]
    }

    func testReadsTextAndFlagsTruncation() throws {
        _ = try write("hello world", to: "a.txt")
        let whole = try read("Shared/a.txt")
        XCTAssertEqual(whole["content"], "hello world")
        XCTAssertEqual(whole["truncated"], false)
        XCTAssertEqual(whole["nextOffset"], .null)

        let part = try read("Shared/a.txt", maxBytes: 5)
        XCTAssertEqual(part["content"], "hello")
        XCTAssertEqual(part["truncated"], true)
        XCTAssertEqual(part["nextOffset"], .int(5))
        let rest = try read("Shared/a.txt", offset: 5, maxBytes: 100)
        XCTAssertEqual(rest["content"], " world")
        XCTAssertEqual(rest["truncated"], false)
    }

    func testAWindowNeverSplitsACharacter() throws {
        // Each "é" is two bytes, and each "😀" four.
        let text = "aé😀bé😀c"
        _ = try write(text, to: "u.txt")
        var collected = ""
        var offset = 0
        for _ in 0 ..< 20 {
            let result = try read("Shared/u.txt", offset: offset, maxBytes: 3)
            collected += result["content"]?.stringValue ?? ""
            guard case .int(let next) = result["nextOffset"] ?? .null else { break }
            XCTAssertGreaterThan(next, offset)
            offset = next
        }
        XCTAssertEqual(collected, text)
    }

    func testDecodesTextWithAByteOrderMarkAndLegacyText() throws {
        let utf16 = Data([0xFF, 0xFE]) + (try XCTUnwrap("hi é".data(using: .utf16LittleEndian)))
        try utf16.write(to: shared.appendingPathComponent("u16.txt"))
        let decoded = try read("Shared/u16.txt")
        XCTAssertEqual(decoded["content"], "hi é")
        XCTAssertEqual(decoded["encoding"], "utf-16le")

        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: shared.appendingPathComponent("legacy.txt"))
        let legacy = try read("Shared/legacy.txt")
        XCTAssertEqual(legacy["content"], "café")
        XCTAssertEqual(legacy["encoding"], "windows1252")
    }

    func testBinaryFilesAreReturnedAsBase64WithinTheCapAndRefusedBeyondIt() throws {
        let small = Data([0, 1, 2, 255, 0])
        try small.write(to: shared.appendingPathComponent("small.bin"))
        let result = try read("Shared/small.bin")
        XCTAssertEqual(result["format"], "base64")
        XCTAssertEqual(result["content"], .string(small.base64EncodedString()))

        try Data(count: FilesLimits.maximumBinaryBytes + 1).write(to: shared.appendingPathComponent("big.bin"))
        XCTAssertThrowsError(try read("Shared/big.bin")) {
            guard case FilesError.binaryFile(_, let size, let limit) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(size, FilesLimits.maximumBinaryBytes + 1)
            XCTAssertEqual(limit, FilesLimits.maximumBinaryBytes)
            XCTAssertTrue(($0 as? FilesError)?.errorDescription?.contains("base64") ?? false)
        }
        let piece = try read("Shared/big.bin", offset: FilesLimits.maximumBinaryBytes - 2, format: .base64)
        XCTAssertEqual(piece["bytesRead"], .int(3))
        XCTAssertEqual(piece["truncated"], false)
        XCTAssertThrowsError(try read("Shared/small.bin", format: .text))
    }

    /// Many PDFs have no NUL near the start, and their other bytes decode as Windows text.
    func testPDFWithoutANULIsBinary() throws {
        let start = Data("%PDF-1.4\n%".utf8) + Data([0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        try start.write(to: shared.appendingPathComponent("small.pdf"))
        let small = try read("Shared/small.pdf")
        XCTAssertEqual(small["format"], "base64")
        XCTAssertEqual(small["content"], .string(start.base64EncodedString()))
        XCTAssertThrowsError(try read("Shared/small.pdf", format: .text)) {
            XCTAssertTrue(($0 as? FilesError)?.errorDescription?.contains("format \"base64\"") ?? false)
        }

        let padding = Data(repeating: UInt8(ascii: " "), count: FilesLimits.maximumBinaryBytes)
        try (start + padding).write(to: shared.appendingPathComponent("big.pdf"))
        XCTAssertThrowsError(try read("Shared/big.pdf")) {
            guard case FilesError.binaryFile = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue(($0 as? FilesError)?.errorDescription?.contains("format \"base64\"") ?? false)
        }
    }

    func testTextThatMentionsAPDFSignatureStaysText() throws {
        for (name, text) in [("later.txt", "A PDF starts with %PDF-1.4.\n%PDF-1.4\n"), ("short.txt", "%PDF")] {
            try Data(text.utf8).write(to: shared.appendingPathComponent(name))
            let result = try read("Shared/\(name)")
            XCTAssertEqual(result["format"], "text")
            XCTAssertEqual(result["content"], .string(text))
        }
    }

    /// A binary property list with fewer than 256 objects and more than 8192 bytes of ASCII strings
    /// puts its zero-padded trailer past the sample window, so it has no NUL near the start.
    func testBinaryPropertyListWithoutANULNearTheStartIsBinary() throws {
        let payload = Dictionary(
            uniqueKeysWithValues: (0 ..< 10).map { ("key\($0)", "needle-" + String(repeating: "a", count: 1000)) }
        )
        let plist = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
        XCTAssertTrue(plist.starts(with: Data("bplist00".utf8)))
        XCTAssertFalse(plist.prefix(8192).contains(0), "The fixture must have no NUL in the detection window")

        try plist.write(to: shared.appendingPathComponent("prefs.plist"))
        let result = try read("Shared/prefs.plist")
        XCTAssertEqual(result["format"], "base64")
        XCTAssertEqual(result["content"], .string(plist.base64EncodedString()))
        XCTAssertThrowsError(try read("Shared/prefs.plist", format: .text)) {
            XCTAssertTrue(($0 as? FilesError)?.errorDescription?.contains("format \"base64\"") ?? false)
        }

        // Pure ASCII append skips the whole-file scan, so detection itself must refuse it.
        XCTAssertThrowsError(
            try FilesOperations.append(
                try access.resolve("Shared/prefs.plist"),
                content: "ok",
                createIfMissing: false
            )
        ) {
            XCTAssertTrue(($0 as? FilesError)?.errorDescription?.contains("encoding") ?? false, "\($0)")
        }
        XCTAssertEqual(try Data(contentsOf: shared.appendingPathComponent("prefs.plist")), plist)

        // Plain text that mentions the signature after its first bytes stays text.
        let note = "Apple binary property lists start with bplist00.\n"
        try Data(note.utf8).write(to: shared.appendingPathComponent("note.txt"))
        let textResult = try read("Shared/note.txt")
        XCTAssertEqual(textResult["format"], "text")
        XCTAssertEqual(textResult["content"], .string(note))
    }

    func testSearchSkipsBinaryPDFAndPropertyListWithoutANULNearTheStart() throws {
        let pdf = Data("%PDF-1.4\n%".utf8) + Data([0xE2, 0xE3, 0xCF, 0xD3, 0x0A]) + Data("needle\n".utf8)
        try pdf.write(to: shared.appendingPathComponent("doc.pdf"))
        let payload = Dictionary(
            uniqueKeysWithValues: (0 ..< 10).map { ("key\($0)", "needle-" + String(repeating: "a", count: 1000)) }
        )
        let plist = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
        try plist.write(to: shared.appendingPathComponent("prefs.plist"))
        _ = try write("needle in text\n", to: "plain.txt")

        let found =
            try FilesOperations.search(
                in: [try access.resolve("Shared")],
                name: nil,
                content: "needle",
                includeHidden: false,
                limit: 10,
                seconds: 5
            ).objectValue ?? [:]
        let paths = (found["matches"]?.arrayValue ?? []).compactMap { $0.objectValue?["path"]?.stringValue }
        XCTAssertEqual(paths, ["Shared/plain.txt"])
    }

    // MARK: - Writing

    private func writeFile(
        _ path: String,
        _ content: String,
        overwrite: Bool = false,
        precondition: FilesOperations.Precondition = .init()
    ) throws -> [String: Value] {
        try FilesOperations.write(
            try access.resolve(path),
            content: content,
            overwrite: overwrite,
            precondition: precondition
        ).objectValue ?? [:]
    }

    func testWriteCreatesAFileAndRefusesToReplaceOneByDefault() throws {
        let created = try writeFile("Shared/new.txt", "one")
        XCTAssertEqual(created["created"], true)
        XCTAssertEqual(created["sha256"], .string(FilesHash.sha256(of: Data("one".utf8))))
        XCTAssertThrowsError(try writeFile("Shared/new.txt", "two")) {
            XCTAssertEqual($0 as? FilesError, .alreadyExists("Shared/new.txt"))
        }
        XCTAssertEqual(try text(at: shared.appendingPathComponent("new.txt")), "one")

        let replaced = try writeFile("Shared/new.txt", "two", overwrite: true)
        XCTAssertEqual(replaced["created"], false)
        XCTAssertEqual(try text(at: shared.appendingPathComponent("new.txt")), "two")
    }

    func testWriteChecksTheModifiedDate() throws {
        let url = try write("v1", to: "doc.txt")
        let stat = try FilesOperations.stat(
            try access.resolve("Shared/doc.txt"),
            linkItem: try access.resolve("Shared/doc.txt", followingFinalSymlink: false),
            includeHash: false
        )
        let modified = try XCTUnwrap(FilesDate.parse(try XCTUnwrap(stat.objectValue?["modified"]?.stringValue)))

        // Someone else edits the file after it was read.
        let later = modified.addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: url.path)
        XCTAssertThrowsError(try writeFile("Shared/doc.txt", "mine", precondition: .init(modified: modified))) {
            guard case FilesError.changedSinceRead = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try text(at: url), "v1")

        // With the date as it is now, the write goes through, and a date passed back from stat matches.
        _ = try writeFile("Shared/doc.txt", "mine", precondition: .init(modified: later))
        XCTAssertEqual(try text(at: url), "mine")
    }

    func testWriteChecksTheHash() throws {
        let url = try write("v1", to: "doc.txt")
        let stale = FilesHash.sha256(of: Data("v0".utf8))
        XCTAssertThrowsError(try writeFile("Shared/doc.txt", "mine", precondition: .init(sha256: stale)))
        XCTAssertEqual(try text(at: url), "v1")

        let current = try FilesHash.sha256(of: url)
        XCTAssertEqual(current, FilesHash.sha256(of: Data("v1".utf8)))
        _ = try writeFile("Shared/doc.txt", "mine", precondition: .init(sha256: current.uppercased().lowercased()))
        XCTAssertEqual(try text(at: url), "mine")
    }

    func testAPreconditionOnAMissingFileIsRefused() throws {
        XCTAssertThrowsError(
            try writeFile("Shared/gone.txt", "x", precondition: .init(sha256: FilesHash.sha256(of: Data())))
        ) {
            guard case FilesError.changedSinceRead = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.appendingPathComponent("gone.txt").path))
    }

    func testWriteRefusesTooMuchAndMissingFolders() throws {
        let large = String(repeating: "x", count: FilesLimits.maximumWriteBytes + 1)
        XCTAssertThrowsError(try writeFile("Shared/large.txt", large)) {
            guard case FilesError.tooLarge = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try writeFile("Shared/missing/new.txt", "x")) {
            guard case FilesError.notFound = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try writeFile("Shared", "x", overwrite: true))
    }

    func testAppendAndMakeDirectory() throws {
        _ = try write("a", to: "log.txt")
        let result = try FilesOperations.append(
            try access.resolve("Shared/log.txt"),
            content: "b",
            createIfMissing: false
        )
        XCTAssertEqual(result.objectValue?["size"], .int(2))
        XCTAssertEqual(try text(at: shared.appendingPathComponent("log.txt")), "ab")
        XCTAssertThrowsError(
            try FilesOperations.append(try access.resolve("Shared/none.txt"), content: "b", createIfMissing: false)
        )
        _ = try FilesOperations.append(try access.resolve("Shared/none.txt"), content: "b", createIfMissing: true)

        let made = try FilesOperations.makeDirectory(try access.resolve("Shared/a/b/c"))
        XCTAssertEqual(made.objectValue?["created"], true)
        let again = try FilesOperations.makeDirectory(try access.resolve("Shared/a/b/c"))
        XCTAssertEqual(again.objectValue?["created"], false)
        XCTAssertThrowsError(try FilesOperations.makeDirectory(try access.resolve("Shared/log.txt")))
    }

    // MARK: - Moving and trashing

    /// Appends `content` to a file of `bytes`, and returns the bytes that the file has then.
    private func bytes(afterAppending content: String, to bytes: Data) throws -> Data {
        let url = shared.appendingPathComponent("append.txt")
        try bytes.write(to: url)
        do {
            _ = try FilesOperations.append(
                try access.resolve("Shared/append.txt"),
                content: content,
                createIfMissing: false
            )
        } catch {
            XCTAssertEqual(try Data(contentsOf: url), bytes, "A refused append changes nothing")
            throw error
        }
        return try Data(contentsOf: url)
    }

    func testAppendUsesUTF8() throws {
        let mark = Data([0xEF, 0xBB, 0xBF])
        for start in [Data(), Data("plain".utf8), Data("café".utf8), mark + Data("a".utf8)] {
            XCTAssertEqual(try bytes(afterAppending: "é中", to: start), start + Data("é中".utf8))
        }
        // A character can lie across the parts that the file is read in.
        let long = Data(String(repeating: "a", count: 1_048_575).utf8) + Data("é".utf8)
        XCTAssertEqual(try bytes(afterAppending: "é", to: long), long + Data("é".utf8))
    }

    func testAppendUsesUTF16InTheFilesByteOrder() throws {
        let little = Data([0xFF, 0xFE, 0x61, 0x00])
        XCTAssertEqual(try bytes(afterAppending: "é中", to: little), little + Data([0xE9, 0x00, 0x2D, 0x4E]))
        let big = Data([0xFE, 0xFF, 0x00, 0x61])
        XCTAssertEqual(try bytes(afterAppending: "é中", to: big), big + Data([0x00, 0xE9, 0x4E, 0x2D]))
    }

    func testAppendUsesWindows1252() throws {
        let start = Data([0x63, 0x61, 0x66, 0xE9])
        XCTAssertEqual(try bytes(afterAppending: " é€", to: start), start + Data([0x20, 0xE9, 0x80]))
        XCTAssertEqual(try bytes(afterAppending: "e\u{301}", to: start), start + Data([0xE9]))
        // The first legacy character is after the bytes that `FilesText.detect` looks at.
        let late = Data(repeating: UInt8(ascii: "a"), count: 10_000) + Data([0xE9])
        XCTAssertEqual(try bytes(afterAppending: "é", to: late), late + Data([0xE9]))
        XCTAssertThrowsError(try bytes(afterAppending: "中", to: start)) {
            XCTAssertTrue(($0 as? FilesError)?.errorDescription?.contains("windows1252") ?? false, "\($0)")
        }
    }

    func testAppendRefusesAFileWhoseEncodingIsNotSure() throws {
        let files: [(String, Data)] = [
            ("binary", Data([0, 1, 2])),
            ("PDF", Data("%PDF-1.4\n".utf8)),
            ("UTF-32", Data([0xFF, 0xFE, 0, 0, 0x61, 0, 0, 0])),
            ("UTF-16 that ends inside a character", Data([0xFF, 0xFE, 0x61])),
            ("UTF-8 and legacy text together", Data("é".utf8) + Data([0x20, 0xE9])),
            ("a NUL after the start", Data(repeating: 0x61, count: 10_000) + Data([0])),
        ]
        for (name, start) in files {
            XCTAssertThrowsError(try bytes(afterAppending: "é", to: start), name) {
                XCTAssertTrue(($0 as? FilesError)?.errorDescription?.contains("encoding") ?? false, "\(name): \($0)")
            }
        }
        // ASCII is the same in UTF-8 and in a legacy encoding.
        let mixed = Data("é".utf8) + Data([0x20, 0xE9])
        XCTAssertEqual(try bytes(afterAppending: "ok", to: mixed), mixed + Data("ok".utf8))
    }

    func testMoveStaysInsideTheSharedFoldersAndNeverReplaces() throws {
        let other = temporary.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let both = FilesAccess(roots: access.roots + [FilesRoot(name: "Other", url: other)])

        _ = try write("a", to: "a.txt")
        _ = try write("b", to: "b.txt")
        func move(_ from: String, _ to: String) throws -> Value {
            try FilesOperations.move(
                try both.resolve(from, followingFinalSymlink: false),
                to: try both.resolve(to, followingFinalSymlink: false)
            )
        }
        XCTAssertThrowsError(try move("Shared/a.txt", "Shared/b.txt")) {
            XCTAssertEqual($0 as? FilesError, .alreadyExists("Shared/b.txt"))
        }
        XCTAssertThrowsError(try move("Shared/a.txt", "Shared/../x.txt"))
        XCTAssertThrowsError(try move("Shared/a.txt", "Shared-private/a.txt"))
        XCTAssertThrowsError(try move("Shared", "Other/Shared"))
        XCTAssertThrowsError(try move("Shared/a.txt", "Shared/missing/a.txt"))

        _ = try move("Shared/a.txt", "Other/moved.txt")
        XCTAssertEqual(try text(at: other.appendingPathComponent("moved.txt")), "a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.appendingPathComponent("a.txt").path))

        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent("dir"),
            withIntermediateDirectories: true
        )
        XCTAssertThrowsError(try move("Shared/dir", "Shared/dir/inner"))
    }

    func testMovingALinkMovesTheLinkNotItsTarget() throws {
        let outside = try write("secret", to: "secret.txt", in: sibling)
        try link("to-file", to: outside)
        _ = try FilesOperations.move(
            try access.resolve("Shared/to-file", followingFinalSymlink: false),
            to: try access.resolve("Shared/renamed", followingFinalSymlink: false)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertNotNil(
            try? FileManager.default.destinationOfSymbolicLink(atPath: shared.appendingPathComponent("renamed").path)
        )
    }

    func testTrashRefusesASharedFolderAndAMissingItem() throws {
        XCTAssertThrowsError(try FilesOperations.trash(try access.resolve("Shared"))) {
            guard case FilesError.invalidPath = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try FilesOperations.trash(try access.resolve("Shared/none.txt"))) {
            XCTAssertEqual($0 as? FilesError, .notFound("Shared/none.txt"))
        }
    }

    // MARK: - Searching

    func testSearchFindsNamesAndContentWithLimits() throws {
        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent("sub"),
            withIntermediateDirectories: true
        )
        _ = try write("alpha\nNeedle one\n", to: "a.txt")
        _ = try write("Needle two\nNeedle three", to: "b.txt", in: shared.appendingPathComponent("sub"))
        try Data([0, 1, 2]).write(to: shared.appendingPathComponent("blob.bin"))
        _ = try write("needle hidden", to: ".secret.txt")

        func search(name: String? = nil, content: String? = nil, limit: Int = 10, hidden: Bool = false) throws
            -> [String: Value]
        {
            try FilesOperations.search(
                in: [try access.resolve("Shared")],
                name: name,
                content: content,
                includeHidden: hidden,
                limit: limit,
                seconds: 5
            ).objectValue ?? [:]
        }
        func paths(_ result: [String: Value]) -> [String] {
            (result["matches"]?.arrayValue ?? []).compactMap { $0.objectValue?["path"]?.stringValue }.sorted()
        }

        XCTAssertEqual(paths(try search(name: "b")), ["Shared/blob.bin", "Shared/sub", "Shared/sub/b.txt"])
        XCTAssertEqual(paths(try search(name: "*.TXT")), ["Shared/a.txt", "Shared/sub/b.txt"])
        let content = try search(content: "needle")
        XCTAssertEqual(paths(content), ["Shared/a.txt", "Shared/sub/b.txt", "Shared/sub/b.txt"])
        XCTAssertEqual(content["truncated"], false)
        XCTAssertEqual(try search(content: "needle", hidden: true)["matches"]?.arrayValue?.count, 4)

        // truncated reports a match that was left out, not just that the limit was reached.
        XCTAssertEqual(try search(content: "needle", limit: 2)["truncated"], true)
        XCTAssertEqual(try search(content: "needle", limit: 3)["truncated"], false)
    }

    func testSearchStopsWhenItsTimeBudgetEnds() throws {
        for index in 0 ..< 5 { _ = try write("x", to: "f\(index).txt") }
        var ticks = 0
        let result = try FilesOperations.search(
            in: [try access.resolve("Shared")],
            name: "f",
            content: nil,
            includeHidden: false,
            limit: 100,
            seconds: 1,
            now: {
                ticks += 1
                return Date(timeIntervalSince1970: ticks <= 2 ? 0 : 100)
            }
        )
        XCTAssertEqual(result.objectValue?["timedOut"], true)
        XCTAssertLessThan(result.objectValue?["matches"]?.arrayValue?.count ?? 99, 5)
    }

    func testSearchDoesNotFollowLinksOutOfTheSharedFolder() throws {
        _ = try write("needle", to: "secret.txt", in: sibling)
        try link("out", to: sibling)
        let result = try FilesOperations.search(
            in: [try access.resolve("Shared")],
            name: nil,
            content: "needle",
            includeHidden: false,
            limit: 10,
            seconds: 5
        )
        XCTAssertEqual(result.objectValue?["matches"]?.arrayValue?.count, 0)
    }

    // MARK: - The setting

    private struct FixedFolders: FilesRootProviding {
        var access: FilesAccess
        func statuses() -> [FilesRootStatus] {
            access.roots.map { FilesRootStatus(name: $0.name, path: $0.url.path, state: .available) }
        }
        func withAccess<T>(_ body: (FilesAccess) throws -> T) throws -> T { try body(access) }
    }

    // MARK: - Finder tags

    func testTagsAreSetWithThePersonsColorsAndReadBackByFinder() async throws {
        let saved = FilesTools.tagCatalog
        FilesTools.tagCatalog = { names in names.contains("Work") ? ["Work": 5] : [:] }
        defer { FilesTools.tagCatalog = saved }
        let file = shared.appendingPathComponent("report.pdf")
        try Data("x".utf8).write(to: file)
        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent("Folder"),
            withIntermediateDirectories: true
        )
        let tools = FilesTools.tools(provider: FixedFolders(access: access), isEnabled: { true })
        func call(_ name: String, _ arguments: [String: Value]) async throws -> [String: Value] {
            try await XCTUnwrap(tools.first { $0.name == name })(arguments).objectValue ?? [:]
        }
        func finderTags(_ url: URL) throws -> [String] {
            try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
        }
        func label(_ url: URL) throws -> Int? {
            try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.labelNumberKey]).labelNumber
        }

        // A named color wins; a tag without one takes the person's color for it, or none.
        _ = try await call(
            "files_set_tags",
            ["path": "Shared/report.pdf", "tags": [["name": "Taxes", "color": "red"], "Work", "Plain"]]
        )
        XCTAssertEqual(try finderTags(file), ["Taxes", "Work", "Plain"])
        XCTAssertEqual(try label(file), 6)
        let read = try await call("files_tags", ["path": "Shared/report.pdf"])
        XCTAssertEqual(
            read["tags"],
            [
                ["name": "Taxes", "color": "red"], ["name": "Work", "color": "yellow"],
                ["name": "Plain", "color": "none"],
            ]
        )
        XCTAssertNotNil(read["colorLabels"]?.objectValue?["red"])
        let stat = try await call("files_stat", ["path": "Shared/report.pdf"])
        XCTAssertEqual(stat["tags"]?.arrayValue?.count, 3)

        // Remove, then a batch over a file, a folder and a missing path.
        let removed = try await call(
            "files_set_tags",
            ["path": "Shared/report.pdf", "tags": ["taxes"], "mode": "remove"]
        )
        XCTAssertEqual(removed["changed"], true)
        XCTAssertEqual(try finderTags(file), ["Work", "Plain"])
        XCTAssertEqual(try label(file), 5)
        let batch = try await call(
            "files_set_tags",
            [
                "paths": ["Shared/report.pdf", "Shared/Folder", "Shared/missing.txt"],
                "tags": .string(#"[{"name":"Done","color":"green"}]"#),
                "mode": "replace",
            ]
        )
        XCTAssertEqual(batch["changed"], .int(2))
        XCTAssertEqual(batch["failed"]?.arrayValue?.count, 1)
        XCTAssertEqual(try finderTags(shared.appendingPathComponent("Folder")), ["Done"])
        XCTAssertEqual(try label(file), 2)

        // A misspelled argument is refused, because ignoring it would add the tags instead of replacing them.
        do {
            _ = try await call("files_set_tags", ["path": "Shared/report.pdf", "tags": ["Work"], "Mode": "replace"])
            XCTFail("An unknown argument must be refused")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(#"unknown property "Mode""#), "\(error)")
        }

        // Clearing every tag removes the attributes, and an unknown color is refused.
        _ = try await call("files_set_tags", ["path": "Shared/report.pdf", "tags": [], "mode": "replace"])
        XCTAssertEqual(try finderTags(file), [])
        XCTAssertEqual(try label(file), 0)
        do {
            _ = try await call(
                "files_set_tags",
                ["path": "Shared/report.pdf", "tags": [["name": "A", "color": "pink"]]]
            )
            XCTFail("An unknown color must be refused")
        } catch {}
        for (tag, expected) in [
            (["name": "A", "color": 6], "color has the wrong type"),
            (["name": "A", "colour": "red"], #"unknown property "colour""#),
        ] as [(Value, String)] {
            do {
                _ = try await call("files_set_tags", ["path": "Shared/report.pdf", "tags": [tag]])
                XCTFail("The tag must be refused: \(tag)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(expected), "\(error)")
            }
        }

        // Tags can't be set while changes are off.
        let off = FilesTools.tools(provider: FixedFolders(access: access), isEnabled: { false })
        do {
            _ = try await XCTUnwrap(off.first { $0.name == "files_set_tags" })(
                ["path": "Shared/report.pdf", "tags": ["Work"]]
            )
            XCTFail("Tags must not change while changes are off")
        } catch {
            XCTAssertEqual(error as? WritesDisabledError, WritesDisabledError(tool: "files_set_tags"))
        }
        XCTAssertEqual(try finderTags(file), [])
    }

    /// Reading tags reports the stored colors, without the lookup that tags a scratch file.
    func testReadingTagsLooksUpNoColors() async throws {
        let saved = FilesTools.tagCatalog
        FilesTools.tagCatalog = { _ in
            XCTFail("Reading must not look up colors")
            return ["Work": 5]
        }
        defer { FilesTools.tagCatalog = saved }
        let file = shared.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        try setTagData(try FilesTags.encode([.init(name: "Work", color: 1)]), on: file)
        let tools = FilesTools.tools(provider: FixedFolders(access: access), isEnabled: { true })
        let result = try await XCTUnwrap(tools.first { $0.name == "files_tags" })(["path": "Shared/a.txt"])
        XCTAssertEqual(result.objectValue?["tags"], [["name": "Work", "color": "gray"]])
    }

    private func setTagData(_ data: Data, on url: URL) throws {
        let result = data.withUnsafeBytes {
            setxattr(url.path, FilesTags.tagsAttribute, $0.baseAddress, data.count, 0, 0)
        }
        XCTAssertEqual(result, 0)
    }

    private func setTags(
        _ path: String,
        _ names: [String],
        color: Int = 0,
        mode: FilesTags.Mode = .add,
        checkAllowed: () throws -> Void = {}
    ) throws -> Value {
        try FilesTags.set(
            try access.resolve(path),
            requests: names.map { .init(name: $0, color: color) },
            mode: mode,
            catalog: [:],
            labels: [],
            checkAllowed: checkAllowed
        )
    }

    /// Another link to the file can be outside the shared folders, and it has the same tags.
    func testAFileWithAnotherHardLinkIsNotTagged() throws {
        let outside = sibling.appendingPathComponent("outside.txt")
        try Data("x".utf8).write(to: outside)
        try FileManager.default.linkItem(at: outside, to: shared.appendingPathComponent("inside.txt"))
        XCTAssertThrowsError(try setTags("Shared/inside.txt", ["Work"])) {
            guard case FilesError.hardLinked = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(getxattr(outside.path, FilesTags.tagsAttribute, nil, 0, 0, 0), -1)
    }

    func testTagsThatCannotBeReadAreLeftAlone() throws {
        let file = shared.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        let damaged = Data("not a property list".utf8)
        try setTagData(damaged, on: file)
        XCTAssertThrowsError(try FilesTags.read(try access.resolve("Shared/a.txt")))
        XCTAssertThrowsError(try setTags("Shared/a.txt", ["Work"]))
        var stored = Data(count: 100)
        let size = stored.withUnsafeMutableBytes {
            getxattr(file.path, FilesTags.tagsAttribute, $0.baseAddress, 100, 0, 0)
        }
        XCTAssertEqual(stored.prefix(max(size, 0)), damaged)
    }

    func testOverlappingChangesKeepEveryTag() async throws {
        let file = shared.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0 ..< 50 {
                group.addTask { _ = try self.setTags("Shared/a.txt", ["Tag \(index)"]) }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(try FilesTags.tags(of: try access.resolve("Shared/a.txt")).count, 50)
    }

    private func label(of name: String) throws -> Int? {
        // A new URL each time, because a URL keeps the values that it read.
        try URL(fileURLWithPath: shared.appendingPathComponent(name).path)
            .resourceValues(forKeys: [.labelNumberKey]).labelNumber
    }

    func testAFailedLabelIsReportedAndRepairedByARetry() async throws {
        let savedWrite = FilesTags.writeAttribute
        let savedCatalog = FilesTools.tagCatalog
        defer {
            FilesTags.writeAttribute = savedWrite
            FilesTools.tagCatalog = savedCatalog
        }
        FilesTools.tagCatalog = { _ in [:] }
        for name in ["a.txt", "b.txt"] { _ = try write("x", to: name) }
        let tools = FilesTools.tools(provider: FixedFolders(access: access), isEnabled: { true })
        let tool = try XCTUnwrap(tools.first { $0.name == "files_set_tags" })
        let red: Value = [["name": "Work", "color": "red"]]
        let single: [String: Value] = ["path": "Shared/a.txt", "tags": red]
        let batch: [String: Value] = ["paths": ["Shared/a.txt", "Shared/b.txt"], "tags": red]
        let failLabels: (String, Data?, Int32) -> Int32 = { name, data, descriptor in
            name == FilesTags.finderInfoAttribute ? EIO : savedWrite(name, data, descriptor)
        }

        // The tags change and the label doesn't, and the result says so.
        FilesTags.writeAttribute = failLabels
        let partial = try await tool(single).objectValue
        XCTAssertEqual(partial?["tags"], red)
        XCTAssertEqual(partial?["changed"], true)
        XCTAssertEqual(partial?["partial"], true)
        XCTAssertNotNil(partial?["error"]?.stringValue)
        XCTAssertEqual(try FilesTags.tags(of: try access.resolve("Shared/a.txt")), [.init(name: "Work", color: 6)])
        XCTAssertEqual(try label(of: "a.txt"), 0)

        // In a batch, an item whose tags changed is partial, and one that didn't change at all has failed.
        let mixed = try await tool(batch).objectValue
        XCTAssertEqual(mixed?["changed"], 1)
        XCTAssertEqual(mixed?["items"]?.arrayValue?.count, 1)
        XCTAssertEqual(mixed?["items"]?.arrayValue?.first?.objectValue?["path"], "Shared/b.txt")
        XCTAssertEqual(mixed?["items"]?.arrayValue?.first?.objectValue?["partial"], true)
        XCTAssertEqual(mixed?["failed"]?.arrayValue?.count, 1)
        XCTAssertEqual(mixed?["failed"]?.arrayValue?.first?.objectValue?["path"], "Shared/a.txt")
        XCTAssertEqual(try label(of: "b.txt"), 0)

        // A retry updates the labels although the tags match, and another one has nothing to do.
        FilesTags.writeAttribute = savedWrite
        let repaired = try await tool(batch).objectValue
        XCTAssertEqual(repaired?["changed"], 2)
        XCTAssertEqual(repaired?["failed"], [])
        XCTAssertNil(repaired?["items"]?.arrayValue?.first?.objectValue?["partial"])
        XCTAssertEqual(try label(of: "a.txt"), 6)
        XCTAssertEqual(try label(of: "b.txt"), 6)
        let unchanged = try await tool(batch).objectValue
        XCTAssertEqual(unchanged?["changed"], 0)

        // The same holds when the last tag is taken off.
        let removal: [String: Value] = ["path": "Shared/a.txt", "tags": ["Work"], "mode": "remove"]
        FilesTags.writeAttribute = failLabels
        let removed = try await tool(removal).objectValue
        XCTAssertEqual(removed?["partial"], true)
        XCTAssertEqual(try label(of: "a.txt"), 6)
        FilesTags.writeAttribute = savedWrite
        _ = try await tool(removal)
        XCTAssertEqual(try label(of: "a.txt"), 0)
    }

    /// If the tags can't be written, the label is left as it was.
    func testAFailedTagWriteChangesNothing() throws {
        let saved = FilesTags.writeAttribute
        defer { FilesTags.writeAttribute = saved }
        _ = try write("x", to: "a.txt")
        var written: [String] = []
        FilesTags.writeAttribute = { name, _, _ in
            written.append(name)
            return EIO
        }
        XCTAssertThrowsError(try setTags("Shared/a.txt", ["Work"], color: 6))
        XCTAssertEqual(written, [FilesTags.tagsAttribute])
        XCTAssertEqual(try FilesTags.tags(of: try access.resolve("Shared/a.txt")), [])
        XCTAssertEqual(try label(of: "a.txt"), 0)
    }

    func testABatchStopsWhenChangesAreTurnedOff() async throws {
        for index in 0 ..< 4 { try Data("x".utf8).write(to: shared.appendingPathComponent("\(index).txt")) }
        // On for the check at the start, the one before the batch, and the two checks of each of the first two items.
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let tools = FilesTools.tools(
            provider: FixedFolders(access: access),
            isEnabled: {
                checks.withLock {
                    $0 += 1; return $0 <= 6
                }
            }
        )
        let paths = (0 ..< 4).map { Value.string("Shared/\($0).txt") }
        let result = try await XCTUnwrap(tools.first { $0.name == "files_set_tags" })(
            ["paths": .array(paths), "tags": [["name": "Work", "color": "red"]]]
        ).objectValue
        XCTAssertEqual(result?["changed"], 2)
        XCTAssertEqual(result?["items"]?.arrayValue?.count, 2)
        XCTAssertEqual(result?["notAttempted"], .array(Array(paths.suffix(2))))
        XCTAssertNotNil(result?["stopped"]?.stringValue)
        XCTAssertEqual(try FilesTags.tags(of: try access.resolve("Shared/2.txt")), [])
    }

    /// Tags three files, and makes the second one wait for the lock after it passed the check before its path.
    /// `stop` runs during that wait. Returns the batch's result.
    private func tagWhileTheSecondFileWaits(
        stop: (_ call: Task<Value, any Error>, _ isEnabled: OSAllocatedUnfairLock<Bool>) -> Void
    ) async throws -> [String: Value] {
        for index in 0 ..< 3 { _ = try write("x", to: "\(index).txt") }
        let first = try access.resolve("Shared/0.txt")
        let isEnabled = OSAllocatedUnfairLock(initialState: true)
        let isHeld = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let waiting = expectation(description: "The second file's check passed")
        let tools = FilesTools.tools(
            provider: FixedFolders(access: access),
            isEnabled: {
                // The first check after the first file has its tags is the one before the second path.
                let isSecond = isHeld.withLock { held in
                    guard !held, let tags = try? FilesTags.tags(of: first), !tags.isEmpty else { return false }
                    held = true
                    return true
                }
                guard isSecond else { return isEnabled.withLock { $0 } }
                let held = DispatchSemaphore(value: 0)
                // A lock is unlocked on the thread that locked it, so one block does both.
                DispatchQueue.global().async {
                    FilesTags.changes.lock()
                    held.signal()
                    release.wait()
                    FilesTags.changes.unlock()
                }
                held.wait()
                waiting.fulfill()
                return true
            }
        )
        let tool = try XCTUnwrap(tools.first { $0.name == "files_set_tags" })
        let call = Task {
            try await tool([
                "paths": ["Shared/0.txt", "Shared/1.txt", "Shared/2.txt"],
                "tags": [["name": "Work", "color": "red"]],
            ])
        }
        await fulfillment(of: [waiting], timeout: 10)
        stop(call, isEnabled)
        release.signal()
        let result = try await call.value
        return try XCTUnwrap(result.objectValue)
    }

    private func assertOnlyTheFirstFileIsTagged(
        _ result: [String: Value],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(result["changed"], 1, file: file, line: line)
        XCTAssertEqual(result["items"]?.arrayValue?.count, 1, file: file, line: line)
        XCTAssertEqual(result["failed"], [], file: file, line: line)
        XCTAssertEqual(result["notAttempted"], ["Shared/1.txt", "Shared/2.txt"], file: file, line: line)
        for name in ["1.txt", "2.txt"] {
            XCTAssertEqual(try FilesTags.tags(of: try access.resolve("Shared/\(name)")), [], file: file, line: line)
        }
    }

    func testAChangeThatWaitedStopsWhenChangesAreTurnedOff() async throws {
        let result = try await tagWhileTheSecondFileWaits { _, isEnabled in isEnabled.withLock { $0 = false } }
        XCTAssertEqual(
            result["stopped"]?.stringValue,
            WritesDisabledError(tool: "files_set_tags").localizedDescription
        )
        try assertOnlyTheFirstFileIsTagged(result)
    }

    func testAChangeThatWaitedStopsWhenTheCallIsCancelled() async throws {
        let result = try await tagWhileTheSecondFileWaits { call, _ in call.cancel() }
        XCTAssertEqual(result["stopped"], "The call was cancelled.")
        try assertOnlyTheFirstFileIsTagged(result)
    }

    /// `checkAllowed` runs with the lock held, so a link made there is one that appeared during the wait.
    func testAHardLinkMadeDuringTheWaitIsRefused() throws {
        let inside = try write("x", to: "inside.txt")
        let outside = sibling.appendingPathComponent("outside.txt")
        var checks = 0
        XCTAssertThrowsError(
            try setTags("Shared/inside.txt", ["Work"]) {
                checks += 1
                XCTAssertFalse(FilesTags.changes.try(), "The check must run with the lock held")
                try FileManager.default.linkItem(at: inside, to: outside)
            }
        ) {
            guard case FilesError.hardLinked = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(getxattr(outside.path, FilesTags.tagsAttribute, nil, 0, 0, 0), -1)
    }

    func testTheNumberOfTagsIsLimited() async throws {
        _ = try write("x", to: "a.txt")
        let tools = FilesTools.tools(provider: FixedFolders(access: access), isEnabled: { true })
        let tool = try XCTUnwrap(tools.first { $0.name == "files_set_tags" })
        let schema = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(tool.inputSchema))
        let tagsSchema = schema.objectValue?["properties"]?.objectValue?["tags"]?.objectValue
        XCTAssertEqual(tagsSchema?["maxItems"], .int(FilesTools.maximumTags))

        // The color keeps the test from looking up the colors that the person gave tags.
        func tags(_ count: Int) -> Value {
            .array((0 ..< count).map { ["name": .string("Tag \($0)"), "color": "none"] })
        }
        func text(_ value: Value) throws -> Value {
            .string(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
        }
        let most = tags(FilesTools.maximumTags)
        let tooMany = tags(FilesTools.maximumTags + 1)
        for refused in [tooMany, try text(tooMany)] {
            do {
                _ = try await tool(["path": "Shared/a.txt", "tags": refused])
                XCTFail("Too many tags must be refused")
            } catch {
                XCTAssertEqual(
                    error as? FilesError,
                    .invalidArgument("tags must have at most \(FilesTools.maximumTags) tags")
                )
            }
            XCTAssertEqual(try FilesTags.tags(of: try access.resolve("Shared/a.txt")), [])
        }
        for allowed in [most, try text(most)] {
            let result = try await tool(["path": "Shared/a.txt", "tags": allowed, "mode": "replace"])
            XCTAssertEqual(result.objectValue?["tags"], most)
        }

        // The limit counts the tags as sent, before the ones with the same name are joined.
        let repeated = Value.array(Array(repeating: "Work", count: FilesTools.maximumTags + 1))
        XCTAssertThrowsError(try FilesTags.requests(in: ["tags": repeated], maximum: FilesTools.maximumTags))
    }

    func testTagsWithTheSameNameAreJoinedInOrder() throws {
        let requests = try FilesTags.requests(
            in: [
                "tags": [
                    "Work", ["name": "Straße", "color": "blue"], "\u{E9}t\u{E9}", ["name": "WORK", "color": "red"],
                    "STRASSE", "E\u{301}TE\u{301}", "work", "\u{1FB3}", "\u{3B1}\u{3B9}",
                ]
            ],
            maximum: 9
        )
        XCTAssertEqual(
            requests,
            [
                .init(name: "Work", color: 6), .init(name: "Straße", color: 4),
                .init(name: "\u{E9}t\u{E9}", color: nil),
                // These two fold to the same text, but they aren't the same name.
                .init(name: "\u{1FB3}", color: nil), .init(name: "\u{3B1}\u{3B9}", color: nil),
            ]
        )
    }

    func testWriteToolsAreTheOnesTheGateHides() throws {
        let tools = FilesTools.tools(provider: FixedFolders(access: access), isEnabled: { false })
        XCTAssertEqual(Set(tools.map(\.name)), FilesTools.readToolNames.union(FilesTools.writeToolNames))
        XCTAssertEqual(Set(tools.filter(\.isWrite).map(\.name)), FilesTools.writeToolNames)
        XCTAssertEqual(Set(tools.filter { !$0.isWrite }.map(\.name)), FilesTools.readToolNames)
        XCTAssertEqual(tools.first { $0.name == "files_trash" }?.annotations.destructiveHint, true)

        // The service starts with its write tools off, so they aren't listed until the person allows them.
        let suite = "imcp-files-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(FilesService.shared.writesEnabledByDefault)
        XCTAssertFalse(FilesService.shared.areWritesEnabled(defaults: defaults))
        let listed = Set(FilesService.shared.listedTools(defaults: defaults).map(\.name))
        XCTAssertEqual(listed, FilesTools.readToolNames)
        ServiceWrites.setEnabled(true, serviceID: FilesService.shared.serviceID, defaults: defaults)
        XCTAssertEqual(
            Set(FilesService.shared.listedTools(defaults: defaults).map(\.name)),
            FilesTools.readToolNames.union(FilesTools.writeToolNames)
        )
    }

    func testAToolThatChangesFilesDoesNothingWhileTheSettingIsOff() async throws {
        let off = FilesTools.tools(provider: FixedFolders(access: access), isEnabled: { false })
        let write = try XCTUnwrap(off.first { $0.name == "files_write" })
        do {
            _ = try await write(["path": "Shared/new.txt", "content": "x"])
            XCTFail("The write should be refused")
        } catch {
            XCTAssertEqual(error as? WritesDisabledError, WritesDisabledError(tool: "files_write"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.appendingPathComponent("new.txt").path))

        let on = FilesTools.tools(provider: FixedFolders(access: access), isEnabled: { true })
        let enabled = try XCTUnwrap(on.first { $0.name == "files_write" })
        let result = try await enabled(["path": "Shared/new.txt", "content": "x"])
        XCTAssertEqual(result.objectValue?["created"], true)
        XCTAssertEqual(try text(at: shared.appendingPathComponent("new.txt")), "x")

        // Reading works either way.
        let list = try XCTUnwrap(off.first { $0.name == "files_list" })
        let listing = try await list(["path": "Shared"])
        XCTAssertEqual(listing.objectValue?["total"], .int(1))
    }

    // MARK: - Reading and writing through the tools

    /// Shares a folder through the bookmark store, then reads and changes it only through the tools,
    /// as a client does: every result is read back from the disk or through another tool.
    func testToolsReadWriteAndMoveThroughTheBookmarkStore() async throws {
        let suite = "imcp-files-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FilesRootStore(defaults: defaults)
        let grant = try store.add(shared)
        XCTAssertEqual(grant.name, "Shared")

        let tools = FilesTools.tools(provider: store, isEnabled: { true })
        func call(_ name: String, _ arguments: [String: Value]) async throws -> [String: Value] {
            let tool = try XCTUnwrap(tools.first { $0.name == name }, name)
            return try await tool(arguments).objectValue ?? [:]
        }

        let roots = try await call("files_roots", [:])
        XCTAssertTrue("\(roots)".contains("available"), "\(roots)")

        // Write, then read the same text back, and check it on the disk.
        let text = "Hello, café.\nSecond line.\n"
        do {
            _ = try await call("files_write", ["path": "Shared/notes/a.txt", "content": .string(text)])
            XCTFail("A write doesn't create the folder it goes in")
        } catch {}
        _ = try await call("files_mkdir", ["path": "Shared/notes"])
        let created = try await call("files_write", ["path": "Shared/notes/a.txt", "content": .string(text)])
        XCTAssertEqual(created["created"], true)
        XCTAssertEqual(try self.text(at: shared.appendingPathComponent("notes/a.txt")), text)
        let read = try await call("files_read", ["path": "Shared/notes/a.txt"])
        XCTAssertEqual(read["content"]?.stringValue, text)
        XCTAssertEqual(read["truncated"], false)

        // A second write is refused unless it names what it replaces.
        do {
            _ = try await call("files_write", ["path": "Shared/notes/a.txt", "content": "other"])
            XCTFail("Replacing a file needs overwrite or a precondition")
        } catch {}
        XCTAssertEqual(try self.text(at: shared.appendingPathComponent("notes/a.txt")), text)
        let stat = try await call("files_stat", ["path": "Shared/notes/a.txt", "includeHash": true])
        let hash = try XCTUnwrap(stat["sha256"]?.stringValue)
        _ = try await call(
            "files_write",
            ["path": "Shared/notes/a.txt", "content": "Replaced.\n", "expectedSha256": .string(hash)]
        )
        XCTAssertEqual(try self.text(at: shared.appendingPathComponent("notes/a.txt")), "Replaced.\n")

        // Append keeps what is there.
        _ = try await call("files_append", ["path": "Shared/notes/a.txt", "content": "More.\n"])
        let appended = try await call("files_read", ["path": "Shared/notes/a.txt"])
        XCTAssertEqual(appended["content"]?.stringValue, "Replaced.\nMore.\n")

        // Search finds the file by name and by content.
        let byName = try await call("files_search", ["path": "Shared", "name": "a.txt"])
        XCTAssertEqual(byName["matches"]?.arrayValue?.count, 1, "\(byName)")
        let byContent = try await call("files_search", ["path": "Shared", "content": "More."])
        XCTAssertEqual(byContent["matches"]?.arrayValue?.count, 1, "\(byContent)")

        // Move, list, and trash.
        _ = try await call("files_move", ["from": "Shared/notes/a.txt", "to": "Shared/notes/b.txt"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.appendingPathComponent("notes/a.txt").path))
        let listing = try await call("files_list", ["path": "Shared/notes"])
        XCTAssertEqual(listing["total"], .int(1))
        XCTAssertTrue("\(listing)".contains("b.txt"))
        let trashed = try await call("files_trash", ["path": "Shared/notes/b.txt"])
        XCTAssertEqual(trashed["trashed"], true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.appendingPathComponent("notes/b.txt").path))

        // A path outside the shared folder is refused through the store as well.
        do {
            _ = try await call("files_read", ["path": "Shared/../Shared-private/x.txt"])
            XCTFail("A parent component must be refused")
        } catch {}
    }

    // MARK: - Links swapped in after the check

    /// Replaces a folder with a link to `target`, as another process could between the check and the use.
    private func swapFolderForLink(_ name: String, to target: URL) throws {
        let url = shared.appendingPathComponent(name)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
    }

    func testAFolderSwappedForALinkAfterTheCheckIsNotWrittenThrough() throws {
        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent("sub"),
            withIntermediateDirectories: true
        )
        let resolved = try access.resolve("Shared/sub/new.txt")
        try swapFolderForLink("sub", to: sibling)

        XCTAssertThrowsError(try FilesOperations.write(resolved, content: "x", overwrite: false, precondition: .init()))
        {
            XCTAssertEqual($0 as? FilesError, .changedWhileWorking("Shared/sub/new.txt"))
        }
        XCTAssertThrowsError(try FilesOperations.append(resolved, content: "x", createIfMissing: true))
        XCTAssertThrowsError(try FilesOperations.makeDirectory(try access.resolve("Shared/sub/made")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sibling.path), [])
    }

    func testAFolderSwappedForALinkAfterTheCheckIsNotReadListedOrCreatedThrough() throws {
        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent("sub"),
            withIntermediateDirectories: true
        )
        _ = try write("secret", to: "secret.txt", in: sibling)
        _ = try write("inside", to: "secret.txt", in: shared.appendingPathComponent("sub"))
        let file = try access.resolve("Shared/sub/secret.txt")
        let folder = try access.resolve("Shared/sub")
        let deep = try access.resolve("Shared/sub/a/b")
        try swapFolderForLink("sub", to: sibling)

        XCTAssertThrowsError(try FilesOperations.read(file, offset: 0, maxBytes: 100, format: .auto))
        XCTAssertThrowsError(try FilesOperations.list(folder, glob: nil, includeHidden: false, offset: 0, limit: 10))
        XCTAssertThrowsError(
            try FilesOperations.search(
                in: [folder],
                name: nil,
                content: "secret",
                includeHidden: false,
                limit: 5,
                seconds: 5
            )
        )
        XCTAssertThrowsError(try FilesOperations.makeDirectory(deep))
        XCTAssertThrowsError(try FilesOperations.trash(file))
        XCTAssertThrowsError(
            try FilesOperations.move(file, to: try access.resolve("Shared/moved.txt", followingFinalSymlink: false))
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sibling.path), ["secret.txt"])
        XCTAssertEqual(try text(at: sibling.appendingPathComponent("secret.txt")), "secret")
    }

    func testAFileSwappedForALinkAfterTheCheckIsReplacedNotWrittenThrough() throws {
        let outside = try write("outside", to: "outside.txt", in: sibling)
        _ = try write("v1", to: "doc.txt")
        let resolved = try access.resolve("Shared/doc.txt")
        try FileManager.default.removeItem(at: shared.appendingPathComponent("doc.txt"))
        try link("doc.txt", to: outside)

        // The new link is refused when its content would be checked; the target is never written.
        XCTAssertThrowsError(
            try FilesOperations.write(resolved, content: "mine", overwrite: true, precondition: .init())
        )
        XCTAssertThrowsError(try FilesOperations.append(resolved, content: "mine", createIfMissing: false))
        XCTAssertThrowsError(try FilesOperations.read(resolved, offset: 0, maxBytes: 10, format: .auto))
        XCTAssertEqual(try text(at: outside), "outside")
    }

    func testANewFileIsNotCreatedThroughALinkPlacedAtItsName() throws {
        let outside = sibling.appendingPathComponent("target.txt")
        let resolved = try access.resolve("Shared/new.txt")
        try link("new.txt", to: outside)

        XCTAssertThrowsError(try FilesOperations.write(resolved, content: "x", overwrite: false, precondition: .init()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
    }

    // MARK: - Search, stat, and trash under swaps

    func testASearchDoesNotFollowAFolderSwappedForALinkWhileItRuns() throws {
        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent("sub"),
            withIntermediateDirectories: true
        )
        _ = try write("needle", to: "a.txt", in: shared.appendingPathComponent("sub"))
        _ = try write("needle", to: "secret.txt", in: sibling)

        var swapped = false
        let result = try FilesOperations.search(
            in: [try access.resolve("Shared")],
            name: nil,
            content: "needle",
            includeHidden: false,
            limit: 10,
            seconds: 5,
            beforeOpening: { name in
                guard name == "sub", !swapped else { return }
                swapped = true
                try? self.swapFolderForLink("sub", to: self.sibling)
            }
        )
        XCTAssertTrue(swapped)
        XCTAssertEqual(result.objectValue?["matches"]?.arrayValue?.count, 0)
    }

    func testASearchDoesNotReadAFileSwappedForALinkWhileItRuns() throws {
        let outside = try write("needle", to: "secret.txt", in: sibling)
        _ = try write("needle", to: "f.txt")
        let result = try FilesOperations.search(
            in: [try access.resolve("Shared")],
            name: nil,
            content: "needle",
            includeHidden: false,
            limit: 10,
            seconds: 5,
            beforeOpening: { name in
                guard name == "f.txt" else { return }
                try? FileManager.default.removeItem(at: self.shared.appendingPathComponent("f.txt"))
                try? self.link("f.txt", to: outside)
            }
        )
        XCTAssertEqual(result.objectValue?["matches"]?.arrayValue?.count, 0)
    }

    func testStatRefusesAFolderSwappedForALinkAfterTheCheck() throws {
        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent("sub"),
            withIntermediateDirectories: true
        )
        _ = try write("x", to: "f.txt", in: shared.appendingPathComponent("sub"))
        _ = try write("y", to: "f.txt", in: sibling)
        let item = try access.resolve("Shared/sub/f.txt")
        let link = try access.resolve("Shared/sub/f.txt", followingFinalSymlink: false)
        try swapFolderForLink("sub", to: sibling)
        XCTAssertThrowsError(try FilesOperations.stat(item, linkItem: link, includeHash: true))
    }

    /// A link to the shared root has an empty canonical path, which the old
    /// `canonicalComponents.last!` could not unwrap.
    func testStatHandlesALinkToTheSharedRoot() throws {
        try link("rootlink", to: shared)
        let item = try access.resolve("Shared/rootlink")
        let linkItem = try access.resolve("Shared/rootlink", followingFinalSymlink: false)
        XCTAssertFalse(item.isRoot, "the path as written is a link, not the root")
        XCTAssertTrue(item.canonicalComponents.isEmpty, "the canonical path is the root itself")
        let stat = try FilesOperations.stat(item, linkItem: linkItem, includeHash: false)
        XCTAssertEqual(stat.objectValue?["isSymlink"], true)
        XCTAssertEqual(stat.objectValue?["type"], "directory")
        XCTAssertEqual(stat.objectValue?["name"], "Shared")
    }

    func testStatReportsLinksAndHashesThroughTheDescriptor() throws {
        _ = try write("abc", to: "a.txt")
        try link("alias", to: shared.appendingPathComponent("a.txt"))
        let plain = try FilesOperations.stat(
            try access.resolve("Shared/a.txt"),
            linkItem: try access.resolve("Shared/a.txt", followingFinalSymlink: false),
            includeHash: true
        )
        XCTAssertEqual(plain.objectValue?["isSymlink"], false)
        XCTAssertEqual(plain.objectValue?["sha256"], .string(FilesHash.sha256(of: Data("abc".utf8))))
        let alias = try FilesOperations.stat(
            try access.resolve("Shared/alias"),
            linkItem: try access.resolve("Shared/alias", followingFinalSymlink: false),
            includeHash: false
        )
        XCTAssertEqual(alias.objectValue?["isSymlink"], true)
        XCTAssertEqual(alias.objectValue?["path"], "Shared/alias")
        let root = try FilesOperations.stat(
            try access.resolve("Shared"),
            linkItem: try access.resolve("Shared"),
            includeHash: false
        )
        XCTAssertEqual(root.objectValue?["type"], "directory")
    }

    func testAPipeInASharedFolderIsRefusedAndNeverBlocks() throws {
        let pipe = shared.appendingPathComponent("pipe")
        XCTAssertEqual(mkfifo(pipe.path, 0o644), 0)
        _ = try write("needle", to: "plain.txt")

        XCTAssertThrowsError(try read("Shared/pipe")) {
            XCTAssertEqual($0 as? FilesError, .notAFile("Shared/pipe"))
        }
        XCTAssertThrowsError(try writeFile("Shared/pipe", "x", overwrite: true))
        XCTAssertThrowsError(
            try FilesOperations.append(try access.resolve("Shared/pipe"), content: "x", createIfMissing: true)
        )
        let stat = try FilesOperations.stat(
            try access.resolve("Shared/pipe"),
            linkItem: try access.resolve("Shared/pipe", followingFinalSymlink: false),
            includeHash: false
        )
        XCTAssertEqual(stat.objectValue?["type"], "other")
        XCTAssertThrowsError(
            try FilesOperations.stat(
                try access.resolve("Shared/pipe"),
                linkItem: try access.resolve("Shared/pipe", followingFinalSymlink: false),
                includeHash: true
            )
        )
        let listing = try FilesOperations.list(
            try access.resolve("Shared"),
            glob: "pipe",
            includeHidden: false,
            offset: 0,
            limit: 10
        )
        XCTAssertEqual(listing.objectValue?["entries"]?.arrayValue?.first?.objectValue?["type"], "other")

        let found = try FilesOperations.search(
            in: [try access.resolve("Shared")],
            name: nil,
            content: "needle",
            includeHidden: false,
            limit: 10,
            seconds: 5
        )
        XCTAssertEqual(found.objectValue?["matches"]?.arrayValue?.count, 1)
    }

    func testTrashMovesThePinnedItem() throws {
        let name = "imcp-trash-\(UUID().uuidString).txt"
        let url = try write("x", to: name)
        let result = try FilesOperations.trash(try access.resolve("Shared/\(name)", followingFinalSymlink: false))
        XCTAssertEqual(result.objectValue?["trashed"], true)
        XCTAssertFalse(FilesAccess.lexists(url.path))
    }

    func testTrashPutsBackAnItemThatWasSwappedInAfterTheCheck() throws {
        let name = "imcp-trash-\(UUID().uuidString).txt"
        let outside = try write("outside", to: "outside.txt", in: sibling)
        let url = try write("original", to: name)
        let item = try access.resolve("Shared/\(name)", followingFinalSymlink: false)

        XCTAssertThrowsError(
            try FilesOperations.trash(
                item,
                afterCheck: {
                    // Another process moves the file away and puts a link to an outside file in its place
                    // right between the pin check and trashItem, exercising post-trash recovery.
                    try? FileManager.default.moveItem(at: url, to: self.shared.appendingPathComponent("moved-away.txt"))
                    try? self.link(name, to: outside)
                }
            )
        ) { XCTAssertEqual($0 as? FilesError, .changedWhileWorking("Shared/\(name)")) }

        // What was trashed is back where it was, and nothing outside was touched.
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: url.path))
        XCTAssertEqual(try text(at: outside), "outside")
        XCTAssertEqual(try text(at: shared.appendingPathComponent("moved-away.txt")), "original")
    }

    func testAppendRefusesAFileWithMoreThanOneHardLink() throws {
        let outside = try write("secret", to: "secret.txt", in: sibling)
        let linked = shared.appendingPathComponent("linked.txt")
        try FileManager.default.linkItem(at: outside, to: linked)
        XCTAssertThrowsError(
            try FilesOperations.append(
                try access.resolve("Shared/linked.txt"),
                content: "\nappended",
                createIfMissing: false
            )
        ) {
            XCTAssertEqual($0 as? FilesError, .hardLinked("Shared/linked.txt"))
        }
        XCTAssertEqual(try text(at: outside), "secret")
    }

    func testTrashRefusesAnItemSwappedBeforeThePinIsChecked() throws {
        let name = "imcp-trash-\(UUID().uuidString).txt"
        let url = try write("original", to: name)
        let item = try access.resolve("Shared/\(name)", followingFinalSymlink: false)
        XCTAssertThrowsError(
            try FilesOperations.trash(
                item,
                beforeMove: {
                    try? FileManager.default.removeItem(at: url)
                    _ = try? self.write("replacement", to: name)
                }
            )
        ) { XCTAssertEqual($0 as? FilesError, .changedWhileWorking("Shared/\(name)")) }
        XCTAssertEqual(try text(at: url), "replacement")
    }

    // MARK: - Spellings that the file system treats as the same name

    /// APFS folds "ſ" (long s) to "s", so this names the same folder as `<id>.photoslibrary`.
    private func photosLibrarySpelledWithLongS() throws -> (real: URL, name: String) {
        let id = UUID().uuidString
        let real = shared.appendingPathComponent("T-\(id).photoslibrary")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let name = "T-\(id).photo\u{17F}library"
        try XCTSkipUnless(
            FilesAccess.lexists(shared.appendingPathComponent(name).path),
            "This volume doesn't fold the long s, so the spelling can't reach the library."
        )
        return (real, name)
    }

    private func resolvedWithoutNameChecks(_ name: String) -> FilesAccess.Resolved {
        FilesAccess.Resolved(
            root: access.roots[0],
            url: shared.appendingPathComponent(name),
            relativeComponents: [name]
        )
    }

    func testAPhotosLibrarySpelledWithALongSIsRefused() throws {
        let (real, name) = try photosLibrarySpelledWithLongS()
        for follow in [true, false] {
            assertRefused(
                "Shared/\(name)",
                { if case .photosLibrary = $0 { true } else { false } },
                followingFinalSymlink: follow
            )
        }
        XCTAssertTrue(FilesAccess.lexists(real.path))
    }

    /// The name check isn't the only guard: trash and move look at where the item is on disk.
    func testTrashAndMoveRefuseALibraryWhoseSpellingPassesTheNameCheck() throws {
        let (real, name) = try photosLibrarySpelledWithLongS()
        let item = resolvedWithoutNameChecks(name)
        XCTAssertThrowsError(try FilesOperations.trash(item)) {
            guard case .photosLibrary = $0 as? FilesError else { return XCTFail("\($0)") }
        }
        XCTAssertTrue(FilesAccess.lexists(real.path), "the library is still where it was")

        XCTAssertThrowsError(
            try FilesOperations.move(item, to: resolvedWithoutNameChecks("Elsewhere"))
        ) {
            guard case .photosLibrary = $0 as? FilesError else { return XCTFail("\($0)") }
        }
        XCTAssertTrue(FilesAccess.lexists(real.path))
        XCTAssertFalse(FilesAccess.lexists(shared.appendingPathComponent("Elsewhere").path))
    }

    func testWriteKeepsExtendedAttributesAndTheNameOnDisk() throws {
        let url = try write("old", to: "Mixed Case.txt")
        let tags = Data("tag-data".utf8)
        let result = tags.withUnsafeBytes {
            setxattr(url.path, "com.apple.metadata:_kMDItemUserTags", $0.baseAddress, tags.count, 0, 0)
        }
        XCTAssertEqual(result, 0)
        chmod(url.path, 0o640)
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)

        _ = try FilesOperations.write(
            try access.resolve("Shared/mixed case.TXT"),
            content: "new",
            overwrite: true,
            precondition: .init()
        )

        let names = try FileManager.default.contentsOfDirectory(atPath: shared.path)
        XCTAssertEqual(names, ["Mixed Case.txt"], "the name keeps the file system's spelling")
        XCTAssertEqual(try text(at: url), "new")
        var buffer = [UInt8](repeating: 0, count: 64)
        let length = getxattr(url.path, "com.apple.metadata:_kMDItemUserTags", &buffer, buffer.count, 0, 0)
        XCTAssertEqual(Data(buffer.prefix(max(length, 0))), tags)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o7777, 0o640)
        let modified = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        )
        XCTAssertGreaterThan(modified, old, "new content gets a new modification date")
    }
}
