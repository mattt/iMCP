import ArgumentParser
import Foundation
import MCP
import XCTest

/// Checks that a service's commands use every tool and every property that the app has for it, and no others.
///
/// - Parameter unused: The properties that no command has a flag for, by tool.
func assertCommands(
    of service: any ServiceCommand.Type,
    match tools: [Tool],
    unused: [String: Set<String>] = [:],
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let uses = CommandTable.entries(in: service).flatMap { $0.command.uses }
    XCTAssertEqual(Set(uses.map(\.tool)), Set(tools.map(\.name)), file: file, line: line)
    for tool in tools {
        let schema = try Value(tool.inputSchema).objectValue
        let properties = Set((schema?["properties"]?.objectValue ?? [:]).keys)
        let used = uses.filter { $0.tool == tool.name }.flatMap { Array($0.properties.values) + $0.constants.keys }
        XCTAssertEqual(Set(used), properties.subtracting(unused[tool.name] ?? []), tool.name, file: file, line: line)
    }
}

/// Returns the values that a tool's schema allows for a property, or for the elements of an array.
func schemaChoices(_ property: String, of name: String, in tools: [Tool]) throws -> [String] {
    let tool = try XCTUnwrap(tools.first { $0.name == name })
    let schema = try Value(tool.inputSchema).objectValue?["properties"]?.objectValue?[property]?.objectValue
    let choices = schema?["enum"] ?? schema?["items"]?.objectValue?["enum"]
    return try XCTUnwrap(choices?.arrayValue).compactMap(\.stringValue)
}

@MainActor
final class FilesCommandTests: XCTestCase {
    private var app: StubApp!

    override func tearDown() async throws {
        app?.stop()
        app = nil
    }

    private nonisolated static func text(_ text: String, isError: Bool = false) -> CallTool.Result {
        CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: isError)
    }

    /// Starts an app that answers each call with `handler`, and returns a runner that it trusts.
    private func runner(_ handler: @escaping StubApp.ToolHandler) throws -> CommandRunner {
        app = try StubApp(handler: handler)
        return CommandRunner(app: app, credential: try app.trustedCredential())
    }

    private struct NoFolders: FilesRootProviding {
        struct Unavailable: Error {}
        func statuses() -> [FilesRootStatus] { [] }
        func withAccess<T>(_ body: (FilesAccess) throws -> T) throws -> T { throw Unavailable() }
    }

    func testCommandsMatchTheTools() throws {
        let tools = FilesTools.tools(provider: NoFolders(), isEnabled: { true })
        try assertCommands(of: FilesCommand.self, match: tools)
        XCTAssertEqual(
            FilesCommand.Read.Format.allCases.map(\.rawValue),
            try schemaChoices("format", of: "files_read", in: tools)
        )
        XCTAssertEqual(
            FilesCommand.Tags.Edit.Mode.allCases.map(\.rawValue),
            try schemaChoices("mode", of: "files_set_tags", in: tools)
        )
        XCTAssertEqual(FilesCommand.Tags.Edit.colors, FilesTags.colorNames)
    }

    // MARK: - Parsing

    func testReadingCommands() throws {
        XCTAssertEqual(try parsedCall("files", "roots"), ToolCall(tool: "files_roots"))
        XCTAssertEqual(
            try parsedCall("files", "list", "Documents"),
            ToolCall(tool: "files_list", arguments: ["path": "Documents"])
        )
        XCTAssertEqual(
            try parsedCall("files", "list", "D", "--glob", "*.md", "--include-hidden", "-L", "5", "--offset", "10"),
            ToolCall(
                tool: "files_list",
                arguments: ["path": "D", "glob": "*.md", "includeHidden": true, "limit": 5, "offset": 10]
            )
        )
        XCTAssertEqual(
            try parsedCall("files", "view", "D/a", "--include-hash"),
            ToolCall(tool: "files_stat", arguments: ["path": "D/a", "includeHash": true])
        )
        XCTAssertEqual(
            try parsedCall("files", "read", "D/a", "--format", "base64", "--max-bytes", "9", "--offset", "3"),
            ToolCall(tool: "files_read", arguments: ["path": "D/a", "format": "base64", "maxBytes": 9, "offset": 3])
        )
        XCTAssertEqual(
            try parsedCall("files", "read", "D/a", "-o", "a"),
            ToolCall(tool: "files_read", arguments: ["path": "D/a", "format": "base64"]),
            "A copy has the file's own bytes"
        )
        XCTAssertEqual(
            try parsedCall("files", "read", "D/a", "-o", "a", "--format", "text"),
            ToolCall(tool: "files_read", arguments: ["path": "D/a", "format": "text"])
        )
        XCTAssertEqual(
            try parsedCall("files", "read", "D/a", "-o", "-"),
            ToolCall(tool: "files_read", arguments: ["path": "D/a"])
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["files", "read", "D/a", "--format", "hex"]))
        XCTAssertThrowsError(try Root.parseAsRoot(["files", "read", "D/a", "--json", "-o", "a"]))
        XCTAssertEqual(
            try parsedCall("files", "search", "--name", "*.md"),
            ToolCall(tool: "files_search", arguments: ["name": "*.md"])
        )
        XCTAssertEqual(
            try parsedCall(
                "files",
                "search",
                "D",
                "--content",
                "x",
                "--include-hidden",
                "--limit",
                "2",
                "--time-budget-seconds",
                "1.5"
            ),
            ToolCall(
                tool: "files_search",
                arguments: [
                    "path": "D", "content": "x", "includeHidden": true, "limit": 2, "timeBudgetSeconds": .double(1.5),
                ]
            )
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["files", "search", "D"]))
    }

    func testTagCommands() throws {
        XCTAssertEqual(
            try parsedCall("files", "tags", "list", "D/a"),
            ToolCall(tool: "files_tags", arguments: ["path": "D/a"])
        )
        XCTAssertEqual(
            try parsedCall("files", "tags", "list", "D/a", "D/b"),
            ToolCall(tool: "files_tags", arguments: ["paths": ["D/a", "D/b"]])
        )
        XCTAssertEqual(
            try parsedCall("files", "tags", "edit", "D/a", "--tag", "Work", "--tag", "Now:Red", "--tag", "Q: x"),
            ToolCall(
                tool: "files_set_tags",
                arguments: [
                    "path": "D/a", "tags": [["name": "Work"], ["name": "Now", "color": "red"], ["name": "Q: x"]],
                ]
            )
        )
        XCTAssertEqual(
            try parsedCall("files", "tags", "edit", "D/a", "D/b", "--tag", "Work", "--mode", "remove"),
            ToolCall(
                tool: "files_set_tags",
                arguments: ["paths": ["D/a", "D/b"], "tags": [["name": "Work"]], "mode": "remove"]
            )
        )
        XCTAssertEqual(
            try parsedCall("files", "tags", "edit", "D/a", "--mode", "replace"),
            ToolCall(tool: "files_set_tags", arguments: ["path": "D/a", "tags": [], "mode": "replace"])
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["files", "tags", "edit", "D/a"]))
        XCTAssertEqual(
            try parsedCall("files", "tags", "edit", "D/a", "--tag", "Status:red:none", "--mode", "remove"),
            ToolCall(
                tool: "files_set_tags",
                arguments: ["path": "D/a", "tags": [["name": "Status:red", "color": "none"]], "mode": "remove"]
            )
        )
    }

    func testFolderCommands() throws {
        XCTAssertEqual(
            try parsedCall("files", "mkdir", "D/new"),
            ToolCall(tool: "files_mkdir", arguments: ["path": "D/new"])
        )
        XCTAssertEqual(
            try parsedCall("files", "move", "D/a", "D/b"),
            ToolCall(tool: "files_move", arguments: ["from": "D/a", "to": "D/b"])
        )
        XCTAssertEqual(
            try parsedCall("files", "trash", "D/a"),
            ToolCall(tool: "files_trash", arguments: ["path": "D/a"])
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["files", "trash"]))
    }

    // MARK: - Writing

    func testWriteAndAppendTakeTheirTextFromAFileOrStandardInput() async throws {
        var runner = try runner { _ in Self.text("{}") }
        runner.input = Data("one\ntwo\n".utf8)
        let write = await runner.run(
            "files",
            "write",
            "D/a",
            "--overwrite",
            "--expected-modified",
            "2026-11-16T09:30:00.250Z",
            "--expected-sha256",
            "ab"
        )
        XCTAssertEqual(write.exitCode, 0, write.errors)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("three".utf8).write(to: url)
        let append = await runner.run("files", "append", "D/a", "--input", url.path, "--create-if-missing")
        XCTAssertEqual(append.exitCode, 0, append.errors)
        let plain = await runner.run("files", "write", "D/b", "--input", "-")
        XCTAssertEqual(plain.exitCode, 0, plain.errors)

        XCTAssertEqual(app.calls.map(\.name), ["files_write", "files_append", "files_write"])
        XCTAssertEqual(
            app.calls.map(\.arguments),
            [
                [
                    "path": "D/a", "content": "one\ntwo\n", "overwrite": true,
                    "expectedModified": "2026-11-16T09:30:00.250Z", "expectedSha256": "ab",
                ],
                ["path": "D/a", "content": "three", "createIfMissing": true],
                ["path": "D/b", "content": "one\ntwo\n"],
            ]
        )
    }

    func testWriteAndAppendKeepAByteOrderMark() async throws {
        var runner = try runner { _ in Self.text("{}") }
        let marked = Data([0xEF, 0xBB, 0xBF]) + Data("a,b\n".utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: url) }
        try marked.write(to: url)
        runner.input = marked
        for arguments in [
            ["write", "D/a", "--input", url.path], ["write", "D/a"], ["append", "D/a", "--input", "-"],
        ] {
            let outcome =
                arguments.count == 2
                ? await runner.run("files", arguments[0], arguments[1])
                : await runner.run("files", arguments[0], arguments[1], arguments[2], arguments[3])
            XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
            let content = app.calls.last?.arguments?["content"]?.stringValue
            XCTAssertEqual(content.map { Data($0.utf8) }, marked, "\(arguments)")
        }
    }

    func testWriteWithoutTextNeverCallsTheTool() async throws {
        var runner = try runner { _ in Self.text("{}") }
        let missing = await runner.run("files", "write", "D/a", "--input", "/nonexistent/file")
        XCTAssertEqual(missing.exitCode, 1)
        XCTAssertTrue(missing.errors.hasPrefix("imcp: Couldn't read /nonexistent/file"), missing.errors)
        runner.input = Data([0xFF, 0xFE, 0xFF])
        let binary = await runner.run("files", "write", "D/a")
        XCTAssertEqual(binary.exitCode, 64)
        runner.isInputTerminal = true
        let terminal = await runner.run("files", "append", "D/a")
        XCTAssertEqual(terminal.exitCode, 64)
        XCTAssertTrue(app.calls.isEmpty)
    }

    func testTrashAsksOnceAndGoesOnAfterAPathThatFails() async throws {
        var runner = try runner { call in
            guard case .string(let path)? = call.arguments?["path"], path != "D/b" else {
                return Self.text("\"D/b\" doesn't exist", isError: true)
            }
            return Self.text(#"{"path":"\#(path)","trashed":true}"#)
        }
        let refused = await runner.run("files", "trash", "D/a")
        XCTAssertEqual(refused.exitCode, 1)
        XCTAssertTrue(refused.errors.contains("--yes"))

        runner.isInputTerminal = true
        runner.answer = "n"
        let declined = await runner.run("files", "trash", "D/a", "D/b")
        XCTAssertEqual(declined.exitCode, 2)
        XCTAssertTrue(declined.errors.hasPrefix("Move 2 items to the Trash: \"D/a\", \"D/b\"? [y/N] "), declined.errors)
        XCTAssertTrue(app.calls.isEmpty)

        let outcome = await runner.run("files", "trash", "D/a", "D/b", "D/c", "--yes", "--json")
        XCTAssertEqual(outcome.exitCode, 1)
        let results = [#"{"path":"D/a","trashed":true}"#, #"{"path":"D/c","trashed":true}"#]
        XCTAssertEqual(outcome.text, results.joined(separator: "\n") + "\n")
        XCTAssertEqual(outcome.errors, "imcp: \"D/b\" doesn't exist\n")
        XCTAssertEqual(app.calls.count, 3)
        XCTAssertEqual(app.hellos.count, 1, "One connection moves every path")
    }

    // MARK: - Text

    func testReadPrintsTheFileItself() async throws {
        let part = #"{"path":"D/a","format":"text","content":"a\u001bb","truncated":true,"nextOffset":3}"#
        var runner = try runner { _ in Self.text(part) }
        let pipe = await runner.run("files", "read", "D/a", "--max-bytes", "3")
        XCTAssertEqual(pipe.exitCode, 0, pipe.errors)
        XCTAssertEqual(pipe.text, "a\u{1B}b", "A pipe gets the text unchanged")
        XCTAssertEqual(pipe.errors, "There is more of this file. Use --offset 3 to read it.\n")
        let json = await runner.run("files", "read", "D/a", "--json")
        XCTAssertEqual(json.text, part + "\n")
        runner.isOutputTerminal = true
        let terminal = await runner.run("files", "read", "D/a", "--max-bytes", "3")
        XCTAssertEqual(terminal.text, "ab\n")
    }

    /// Answers as `files_read` does for a file of `bytes`, in parts of at most four bytes.
    private nonisolated static func read(_ bytes: Data, isText: Bool, _ call: CallTool.Parameters) -> CallTool.Result {
        let format = call.arguments?["format"]
        if !isText, format != "base64" { return text("It is a binary file.", isError: true) }
        let start = call.arguments?["offset"]?.intValue ?? 0
        let data = bytes[start ..< min(start + 4, bytes.count)]
        let end = start + data.count
        let content = isText ? String(decoding: data, as: UTF8.self) : data.base64EncodedString()
        let next = end < bytes.count ? "\(end)" : "null"
        return text(
            #"{"format":"\#(isText ? "text" : "base64")","content":"\#(content)","size":\#(bytes.count),"nextOffset":\#(next)}"#
        )
    }

    func testReadJoinsThePartsOfALargeFile() async throws {
        let binary = Data([0, 1, 0xFF, 3, 4, 5, 6, 7, 8, 9])
        var runner = try runner { call in
            call.arguments?["path"] == "D/a"
                ? Self.read(Data("one two three".utf8), isText: true, call) : Self.read(binary, isText: false, call)
        }
        let text = await runner.run("files", "read", "D/a")
        XCTAssertEqual(text.text, "one two three")
        XCTAssertEqual(text.errors, "")
        let rest = await runner.run("files", "read", "D/a", "--offset", "4")
        XCTAssertEqual(rest.text, "two three")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        runner.isOutputTerminal = true
        let file = await runner.run("files", "read", "D/b", "-o", url.path)
        XCTAssertEqual(file.exitCode, 0, file.errors)
        XCTAssertEqual(try Data(contentsOf: url), binary)
        let refused = await runner.run("files", "read", "D/b", "--format", "base64")
        XCTAssertEqual(refused.exitCode, 1, "A terminal gets no bytes")
        XCTAssertTrue(refused.output.isEmpty)
    }

    /// The tool can take a binary file without a zero byte near its start for Windows text.
    func testReadCopiesAFileThatTheToolTakesForText() async throws {
        let bytes = Data("%!PS-2.0\n%".utf8) + Data([0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        let runner = try runner { call in
            call.arguments?["format"] == "base64"
                ? Self.read(bytes, isText: false, call)
                : Self.text(
                    #"{"format":"text","encoding":"windows1252","content":"%!PS-2.0\n%âãÏÓ\n","nextOffset":null}"#
                )
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ps")
        defer { try? FileManager.default.removeItem(at: url) }
        let copy = await runner.run("files", "read", "D/a.ps", "-o", url.path)
        XCTAssertEqual(copy.exitCode, 0, copy.errors)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testReadFailsWhenItCannotGetTheWholeFile() async throws {
        let runner = try runner { call in
            switch call.arguments?["path"] {
            case "D/changed":
                let start = call.arguments?["offset"]?.intValue ?? 0
                return Self.text(#"{"format":"text","content":"a","size":\#(start + 5),"nextOffset":\#(start + 1)}"#)
            default:
                return Self.text(
                    "It doesn't exist (\(call.arguments?["format"]?.stringValue ?? "auto"))",
                    isError: true
                )
            }
        }
        let changed = await runner.run("files", "read", "D/changed")
        XCTAssertEqual(changed.exitCode, 1)
        XCTAssertEqual(changed.text, "")
        let missing = await runner.run("files", "read", "D/missing")
        XCTAssertEqual(missing.errors, "imcp: It doesn't exist (auto)\n", "The first error is the one to show")
    }

    /// The tool returns UTF-16 text only from the start of a file, without the offset of the next part.
    func testReadPrintsUTF16TextWholeOrNotAtAll() async throws {
        let runner = try runner { call in
            let isWhole = call.arguments?["path"] == "D/small" && call.arguments?["maxBytes"] == 1_048_576
            return Self.text(
                isWhole
                    ? #"{"format":"text","content":"whole","truncated":false,"nextOffset":null}"#
                    : #"{"format":"text","content":"part","truncated":true,"nextOffset":null,"note":"Only a part."}"#
            )
        }
        let large = await runner.run("files", "read", "D/large")
        XCTAssertEqual(large.exitCode, 1)
        XCTAssertEqual(large.text, "")
        XCTAssertTrue(large.errors.contains("--format base64"), large.errors)
        let small = await runner.run("files", "read", "D/small")
        XCTAssertEqual(small.exitCode, 0, small.errors)
        XCTAssertEqual(small.text, "whole")
        let part = await runner.run("files", "read", "D/large", "--max-bytes", "4")
        XCTAssertEqual(part.exitCode, 0, "The person asked for a part")
        XCTAssertEqual(part.text, "part")
        XCTAssertEqual(part.errors, "Only a part.\n")
    }

    func testTagsFailWhenAPathFails() async throws {
        let result =
            #"{"colorLabels":{},"failed":[{"error":"It doesn't exist","path":"D/b"}],"items":[{"path":"D/a","tags":[{"name":"Work"},{"name":"Red"}]}]}"#
        let partial = #"{"changed":true,"error":"No color.","partial":true,"path":"D/a","tags":[]}"#
        let runner = try runner { call in Self.text(call.arguments?["path"] == nil ? result : partial) }
        let list = await runner.run("files", "tags", "list", "D/a", "D/b")
        XCTAssertEqual(list.exitCode, 1)
        XCTAssertEqual(list.text, "D/a  tags: Work, Red\n")
        XCTAssertEqual(list.errors, "D/b: It doesn't exist\nimcp: The tool failed for some of the paths.\n")
        let json = await runner.run("files", "tags", "edit", "D/a", "D/b", "--tag", "x", "--json")
        XCTAssertEqual(json.exitCode, 1)
        XCTAssertEqual(json.text, result + "\n")
        let one = await runner.run("files", "tags", "edit", "D/a", "--tag", "x")
        XCTAssertEqual(one.exitCode, 1)
        XCTAssertTrue(one.errors.hasPrefix("D/a: No color.\n"), one.errors)
    }

    func testListText() throws {
        let value = try JSONText(
            parsing: #"""
                {"entries":[{"modified":"M","name":"a  b.txt","path":"D/a  b.txt","size":3,"type":"file"},
                {"name":"a-long-name.txt","path":"D/a-long-name.txt","type":"directory"}],"nextOffset":2,"path":"D"}
                """#
        )
        XCTAssertEqual(
            FilesCommand.List.text(for: value, style: .plain),
            "a  b.txt  modified: M  size: 3  type: file\na-long-name.txt  type: directory"
        )
        XCTAssertEqual(
            FilesCommand.List.text(for: value, style: TextStyle(width: 30)),
            "a  b.txt         modified: M …\na-long-name.txt  type: direct…"
        )
        XCTAssertEqual(
            FilesCommand.List.text(for: value, style: TextStyle(width: 10)),
            "a  b.txt\na-long-name.txt",
            "A name is never cut"
        )
        XCTAssertEqual(
            FilesCommand.List.notes(for: value),
            ["There are more results. Add --offset 2 to see them."]
        )
    }

    func testSearchText() throws {
        let content = try JSONText(
            parsing: #"""
                {"matches":[{"line":4,"path":"D/a  b.txt","text":"  one\ttwo three four five six"}],
                "skippedLargeFiles":2,"timedOut":false,"truncated":true}
                """#
        )
        XCTAssertEqual(
            FilesCommand.Search.text(for: content, style: .plain),
            "D/a  b.txt:4: one two three four five six"
        )
        XCTAssertEqual(
            FilesCommand.Search.text(for: content, style: TextStyle(width: 5)),
            "D/a  b.txt:4: one two three four …",
            "Only the text is cut"
        )
        XCTAssertEqual(FilesCommand.Search.notes(for: content).count, 2)
        let names = try JSONText(
            parsing: #"""
                {"matches":[{"path":"D/a\u001b","type":"file"},{"path":"D/folder","type":"directory"}],
                "skippedLargeFiles":0,"timedOut":true,"truncated":false}
                """#
        )
        XCTAssertEqual(FilesCommand.Search.text(for: names, style: .plain), "D/a\nD/folder/")
        XCTAssertEqual(FilesCommand.Search.notes(for: names).count, 1)
    }

    func testNotesGoToStandardError() async throws {
        let runner = try runner { call in
            Self.text(
                call.name == "files_search"
                    ? #"{"matches":[],"scanned":9,"skippedLargeFiles":0,"timedOut":false,"truncated":false}"#
                    : #"{"entries":[{"name":"a"}],"nextOffset":1,"path":"D"}"#
            )
        }
        let search = await runner.run("files", "search", "--name", "x")
        XCTAssertEqual(search.exitCode, 0)
        XCTAssertEqual(search.text, "")
        XCTAssertEqual(search.errors, "No results.\n")
        let list = await runner.run("files", "list", "D")
        XCTAssertEqual(list.text, "a\n")
        XCTAssertEqual(list.errors, "There are more results. Add --offset 1 to see them.\n")
        let json = await runner.run("files", "list", "D", "--json")
        XCTAssertEqual(json.errors, "")
    }
}
