import ArgumentParser
import Foundation
import MCP
import XCTest

final class HomeCommandTests: XCTestCase {
    private struct NoHome: HomeBackend {
        struct Unavailable: Error {}
        func call(_ name: String, _ input: [String: Value]) async throws -> Value { throw Unavailable() }
    }

    private let tools = HomeTools.tools(backend: NoHome())

    /// Returns the call that a command makes, after checking it as iMCP does before it changes anything.
    private func checkedCall(_ arguments: String...) throws -> ToolCall {
        let command = try XCTUnwrap(try Root.parseAsRoot(["home"] + arguments) as? any ToolCommand)
        let call = try command.call()
        let tool = try XCTUnwrap(tools.first { $0.name == call.tool })
        try HomeInput.validate(call.arguments, schema: tool.inputSchema)
        return call
    }

    func testCommandsMatchTheTools() throws {
        try assertCommands(of: HomeCommand.self, match: tools)
    }

    func testHelpSaysThatACommandMakesAChange() {
        let changes = Set(tools.filter { $0.annotations.readOnlyHint != true }.map(\.name))
        for entry in CommandTable.entries(in: HomeCommand.self) {
            let isChange = entry.command.uses.contains { changes.contains($0.tool) }
            let discussion = entry.command.configuration.discussion
            XCTAssertEqual(discussion.contains("window on the Mac that asks you"), isChange, "\(entry.path)")
        }
    }

    func testHelpSaysThatACommandCanOpenADoor() {
        let tools: Set = ["characteristics_write", "scenes_execute", "automations_create"]
        for entry in CommandTable.entries(in: HomeCommand.self) where tools.contains(entry.command.uses[0].tool) {
            let discussion = entry.command.configuration.discussion
            XCTAssertTrue(discussion.contains("can unlock a door or open a garage door"), "\(entry.path)")
        }
        XCTAssertTrue(HomeCommand.Automations.Create.configuration.discussion.contains("without asking"))
    }

    func testDeletingCommandsAskFirst() {
        let deletions = Set(tools.filter { $0.annotations.destructiveHint == true }.map(\.name))
        for entry in CommandTable.entries(in: HomeCommand.self) {
            let deletes = entry.command.uses.contains { deletions.contains($0.tool) }
            XCTAssertEqual(entry.command is any ConfirmedToolCommand.Type, deletes, "\(entry.path)")
        }
    }

    // MARK: - Parsing

    func testHomes() throws {
        XCTAssertEqual(try checkedCall("list"), ToolCall(tool: "homes_list"))
        XCTAssertEqual(try checkedCall("export"), ToolCall(tool: "home_export"))
        XCTAssertEqual(
            try checkedCall("export", "--home", "H", "--include-values"),
            ToolCall(tool: "home_export", arguments: ["home": "H", "include_values": true])
        )
    }

    func testRooms() throws {
        XCTAssertEqual(
            try checkedCall("rooms", "list", "--home", "H"),
            ToolCall(tool: "rooms_list", arguments: ["home": "H"])
        )
        XCTAssertEqual(
            try checkedCall("rooms", "create", "--name", "Den", "--home", "H"),
            ToolCall(tool: "rooms_create", arguments: ["home": "H", "name": "Den"])
        )
        XCTAssertEqual(
            try checkedCall("rooms", "rename", "R", "--name", "Den"),
            ToolCall(tool: "rooms_rename", arguments: ["room": "R", "name": "Den"])
        )
        XCTAssertEqual(
            try checkedCall("rooms", "delete", "R"),
            ToolCall(tool: "rooms_remove", arguments: ["room": "R"])
        )
    }

    func testZones() throws {
        XCTAssertEqual(try checkedCall("zones", "list"), ToolCall(tool: "zones_list"))
        XCTAssertEqual(
            try checkedCall("zones", "create", "--name", "Up", "--room", "A", "--room", "B", "--home", "H"),
            ToolCall(tool: "zones_create", arguments: ["home": "H", "name": "Up", "rooms": ["A", "B"]])
        )
        XCTAssertEqual(
            try checkedCall("zones", "edit", "Z", "--name", "Up", "--add-room", "A", "--remove-room", "B"),
            ToolCall(
                tool: "zones_update",
                arguments: ["zone": "Z", "name": "Up", "add_rooms": ["A"], "remove_rooms": ["B"]]
            )
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["home", "zones", "edit", "Z"]))
        XCTAssertEqual(
            try checkedCall("zones", "delete", "Z"),
            ToolCall(tool: "zones_remove", arguments: ["zone": "Z"])
        )
    }

    func testAccessories() throws {
        XCTAssertEqual(try checkedCall("accessories", "list"), ToolCall(tool: "accessories_list"))
        XCTAssertEqual(
            try checkedCall(
                "accessories",
                "list",
                "--home",
                "H",
                "--room",
                "R",
                "--category",
                "light",
                "--name-contains",
                "lamp",
                "--no-reachable",
                "--bridged",
                "--in-default-room"
            ),
            ToolCall(
                tool: "accessories_list",
                arguments: [
                    "home": "H", "room": "R", "category": "light", "name_contains": "lamp", "reachable": false,
                    "bridged": true, "in_default_room": true,
                ]
            )
        )
        XCTAssertEqual(
            try checkedCall("accessories", "view", "A", "--include-values"),
            ToolCall(tool: "accessories_get", arguments: ["accessory": "A", "include_values": true])
        )
        XCTAssertEqual(
            try checkedCall("accessories", "identify", "A"),
            ToolCall(tool: "accessories_identify", arguments: ["accessory": "A"])
        )
        XCTAssertEqual(
            try checkedCall("accessories", "rename", "A", "--name", "Lamp"),
            ToolCall(tool: "accessories_rename", arguments: ["accessory": "A", "name": "Lamp"])
        )
        XCTAssertEqual(
            try checkedCall("accessories", "move", "A", "B", "--room", "R"),
            ToolCall(tool: "accessories_assign_room", arguments: ["accessories": ["A", "B"], "room": "R"])
        )
        XCTAssertEqual(
            try checkedCall("accessories", "delete", "A"),
            ToolCall(tool: "accessories_remove", arguments: ["accessory": "A"])
        )
        XCTAssertEqual(
            try checkedCall("services", "rename", "S", "--name", "Left"),
            ToolCall(tool: "services_rename", arguments: ["service": "S", "name": "Left"])
        )
    }

    func testCharacteristics() throws {
        XCTAssertEqual(
            try checkedCall("characteristics", "read", "A", "B"),
            ToolCall(tool: "characteristics_read", arguments: ["characteristics": ["A", "B"]])
        )
        let values: [(String, Value)] = [
            ("true", true), ("40", 40), ("-1.5", .double(-1.5)), ("Hello", "Hello"), (#""40""#, "40"), ("null", "null"),
            ("AQ==", "AQ=="),
        ]
        for (text, value) in values {
            XCTAssertEqual(
                try checkedCall("characteristics", "write", "C", "--value", text),
                ToolCall(tool: "characteristics_write", arguments: ["characteristic": "C", "value": value])
            )
        }
    }

    func testScenes() throws {
        XCTAssertEqual(try checkedCall("scenes", "list"), ToolCall(tool: "scenes_list"))
        XCTAssertEqual(
            try checkedCall("scenes", "create", "--name", "Read", "--action", "A=true", "--action", "B=x=y"),
            ToolCall(
                tool: "scenes_create",
                arguments: [
                    "name": "Read",
                    "actions": [["characteristic": "A", "value": true], ["characteristic": "B", "value": "x=y"]],
                ]
            )
        )
        XCTAssertEqual(
            try checkedCall(
                "scenes",
                "edit",
                "S",
                "--name",
                "Read",
                "--add-action",
                "A=40",
                "--remove-characteristic",
                "B",
                "--remove-characteristic",
                "C"
            ),
            ToolCall(
                tool: "scenes_update",
                arguments: [
                    "scene": "S", "name": "Read", "add_actions": [["characteristic": "A", "value": 40]],
                    "remove_characteristics": ["B", "C"],
                ]
            )
        )
        for arguments in [
            ["create", "--name", "Read"], ["create", "--name", "Read", "--action", "A"],
            ["create", "--name", "Read", "--action", "=1"], ["edit", "S"], ["edit", "S", "--add-action", "A"],
        ] {
            XCTAssertThrowsError(try Root.parseAsRoot(["home", "scenes"] + arguments), "\(arguments)")
        }
        XCTAssertEqual(
            try checkedCall("scenes", "run", "S"),
            ToolCall(tool: "scenes_execute", arguments: ["scene": "S"])
        )
        XCTAssertEqual(
            try checkedCall("scenes", "delete", "S"),
            ToolCall(tool: "scenes_remove", arguments: ["scene": "S"])
        )
    }

    func testAutomations() throws {
        XCTAssertEqual(try checkedCall("automations", "list"), ToolCall(tool: "automations_list"))
        let date = "2027-01-04T07:00:00-08:00"
        let triggers: [([String], Value)] = [
            (["--fire-at", date], ["fire_at": .string(date)]),
            (["--fire-at", date, "--recurrence", "daily"], ["fire_at": .string(date), "recurrence": "daily"]),
            (
                ["--fire-at", date, "--recurrence", "2", "--recurrence", "6"],
                ["fire_at": .string(date), "recurrence": [2, 6]]
            ),
            (["--characteristic", "C=1"], ["characteristic": "C", "value": 1]),
            (["--event", "sunrise"], ["event": "sunrise"]),
            (["--event", "sunset", "--offset-minutes", "-15"], ["event": "sunset", "offset_minutes": -15]),
        ]
        let tool = try XCTUnwrap(tools.first { $0.name == "automations_create" })
        let create = ["home", "automations", "create", "--name", "N", "--scene", "S", "--scene", "T"]
        for (flags, trigger) in triggers {
            let call = try XCTUnwrap(try Root.parseAsRoot(create + flags) as? any ToolCommand).call()
            XCTAssertEqual(
                call,
                ToolCall(
                    tool: "automations_create",
                    arguments: ["name": "N", "scenes": ["S", "T"], "trigger": trigger]
                )
            )
            try HomeInput.validate(call.arguments, schema: tool.inputSchema)
        }
        for flags in [
            [], ["--fire-at", date, "--event", "sunset"], ["--event", "sunset", "--recurrence", "daily"],
            ["--fire-at", date, "--offset-minutes", "5"], ["--fire-at", date, "--recurrence", "8"],
            ["--fire-at", date, "--recurrence", "daily", "--recurrence", "2"],
            ["--fire-at", date, "--recurrence", "2", "--recurrence", "2"], ["--characteristic", "C"],
        ] {
            XCTAssertThrowsError(try Root.parseAsRoot(create + flags), "\(flags)")
        }
        XCTAssertEqual(
            try checkedCall("automations", "edit", "A", "--name", "N", "--no-enabled"),
            ToolCall(tool: "automations_update", arguments: ["automation": "A", "name": "N", "enabled": false])
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["home", "automations", "edit", "A"]))
        XCTAssertEqual(
            try checkedCall("automations", "delete", "A"),
            ToolCall(tool: "automations_remove", arguments: ["automation": "A"])
        )
    }

    // MARK: - Text

    private static let id = "0A1B2C3D-0000-0000-0000-000000000000"

    /// The app sorts the keys of a result, so that long values come before an identifier.
    func testListsShowWholeIdentifiersOnATerminal() throws {
        let accessories = try JSONText(
            parsing: #"""
                [{"category":"4E5F6A7B-0000-0000-0000-000000000000","home":"H","id":"\#(Self.id)","isReachable":true,
                "name":"Desk Lamp","services":[{"id":"S","name":"Light"},{"id":"T","name":"Info"}]}]
                """#
        )
        XCTAssertEqual(
            HomeCommand.Accessories.List.text(for: accessories, style: .plain),
            "Desk Lamp  category: 4E5F6A7B-0000-0000-0000-000000000000  home: H  isReachable: true  services: Light, Info  \(Self.id)"
        )
        let terminal = HomeCommand.Accessories.List.text(for: accessories, style: TextStyle(width: 80))
        XCTAssertTrue(terminal.hasPrefix("Desk Lamp  category: ") && terminal.hasSuffix("…  \(Self.id)"), terminal)
        XCTAssertEqual(terminal.count, 80)

        let homes = try JSONText(
            parsing: #"{"authorizationStatus":5,"homes":[{"accessories":3,"id":"\#(Self.id)","name":"Home"}]}"#
        )
        XCTAssertEqual(HomeCommand.List.text(for: homes, style: .plain), "Home  accessories: 3  \(Self.id)")
        let scenes = try JSONText(
            parsing: #"[{"actions":[{"id":"A","value":1}],"id":"\#(Self.id)","name":"Read","type":"user"}]"#
        )
        XCTAssertEqual(
            HomeCommand.Scenes.List.text(for: scenes, style: .plain),
            "Read  actions: 1  type: user  \(Self.id)"
        )
    }

    func testAccessoryTextShowsEveryCharacteristic() throws {
        let value = try JSONText(
            parsing: #"""
                {"accessory":{"id":"A","name":"Lamp","services":[{"id":"S"}]},"services":[{"characteristics":[
                {"description":"Power State","id":"C","metadata":{"format":"bool"},"properties":["read","write"],
                "type":"T","value":true},{"description":"Brightness","error":"Not reachable","id":"D","metadata":{},
                "properties":[],"type":"T"}],"service":{"description":"Lightbulb","id":"S","name":"Lamp","type":"T"}}]}
                """#
        )
        XCTAssertEqual(
            HomeCommand.Accessories.View.text(for: value, style: .plain),
            """
            Lamp  A
              Lamp  description: Lightbulb  S
                Power State  value: true  metadata: bool  properties: read, write  C
                Brightness  error: Not reachable  D
            """
        )
    }

    func testBatchesFailWhenAPartFails() throws {
        let failed = try JSONText(parsing: #"[{"id":"A","ok":true,"value":1},{"error":"Gone","id":"B","ok":false}]"#)
        XCTAssertEqual(HomeCommand.Characteristics.Read.failure(in: failed)?.code, .failure)
        XCTAssertEqual(HomeCommand.Accessories.Move.failure(in: failed)?.code, .failure)
        XCTAssertEqual(
            HomeCommand.Characteristics.Read.text(for: failed, style: .plain),
            "A  ok: true  value: 1\nB  error: Gone  ok: false"
        )
        let whole = try JSONText(parsing: #"[{"id":"A","ok":true}]"#)
        XCTAssertNil(HomeCommand.Characteristics.Read.failure(in: whole))
    }
}
