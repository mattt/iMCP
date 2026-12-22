import XCTest

final class HomeToolsTests: XCTestCase {
    private let backend = HomeToolRecorder()

    func testForwardingPreservesToolNameAndArguments() async throws {
        let tools = HomeTools.tools(backend: backend)
        for tool in tools {
            let arguments: [String: Value] = ["probe": .string(tool.name)]
            let value = try await tool.callAsFunction(arguments)
            XCTAssertEqual(value, .object(arguments))
        }
        let calls = await backend.names
        XCTAssertEqual(calls, tools.map(\.name))
        XCTAssertEqual(Set(calls).count, 28)
    }

    func testWriteAnnotationsAreExplicit() {
        let destructive: Set<String> = [
            "accessories_remove", "rooms_remove", "zones_remove", "scenes_remove", "automations_remove",
        ]
        let reads: Set<String> = [
            "homes_list", "home_export", "rooms_list", "zones_list", "accessories_list", "accessories_get",
            "characteristics_read", "scenes_list", "automations_list",
        ]
        for tool in HomeTools.tools(backend: backend) {
            XCTAssertEqual(tool.annotations.readOnlyHint, reads.contains(tool.name), tool.name)
            XCTAssertEqual(tool.annotations.destructiveHint, destructive.contains(tool.name), tool.name)
            XCTAssertEqual(tool.annotations.openWorldHint, false, tool.name)
        }
    }

    func testRejectsUnknownArgumentsAndWrongTypes() throws {
        XCTAssertThrowsError(try validate("rooms_create", ["name": "Test", "surprise": true]))
        XCTAssertThrowsError(try validate("home_export", ["include_values": "true"]))
        XCTAssertThrowsError(try validate("accessories_rename", ["accessory": "id"]))
        XCTAssertThrowsError(try validate("characteristics_write", ["characteristic": "id", "value": .null]))
        XCTAssertThrowsError(
            try validate("characteristics_write", ["characteristic": "id", "value": .double(.infinity)])
        )
    }

    func testTriggerKindsCannotBeMixed() throws {
        let input: [String: Value] = [
            "name": "Test", "scenes": ["scene"],
            "trigger": ["event": "sunrise", "characteristic": "id", "value": true],
        ]
        XCTAssertThrowsError(try validate("automations_create", input))
    }

    func testTimerWeekdaysAreBoundedAndUnique() throws {
        for days: Value in [[0], [8], [1, 1], [], ["Monday"]] {
            XCTAssertThrowsError(
                try validate(
                    "automations_create",
                    [
                        "name": "Test", "scenes": ["scene"],
                        "trigger": ["fire_at": "2030-01-01T12:00:00Z", "recurrence": days],
                    ]
                )
            )
        }
        try validate(
            "automations_create",
            [
                "name": "Test", "scenes": ["scene"],
                "trigger": ["fire_at": "2030-01-01T12:00:00Z", "recurrence": [2, 3, 4, 5, 6]],
            ]
        )
    }

    func testAllowsAllCharacteristicValueKindsAndTriggerVariants() throws {
        for value: Value in [true, 42, 0.5, "AQID"] {
            try validate("characteristics_write", ["characteristic": "id", "value": value])
        }
        for trigger: Value in [
            ["event": "sunrise", "offset_minutes": -30],
            ["event": "sunset"],
            ["characteristic": "id", "value": false],
            ["fire_at": "2030-01-01T12:00:00Z", "recurrence": "daily"],
        ] {
            try validate("automations_create", ["name": "Test", "scenes": ["scene"], "trigger": trigger])
        }
    }

    func testRecognizesPossibleWindowRefusals() {
        XCTAssertTrue(HomeError.isPossibleWindowRefusal(NSError(domain: "HMErrorDomain", code: 80)))
        XCTAssertTrue(HomeError.isPossibleWindowRefusal(NSError(domain: "HMFErrorDomain", code: 14)))
        XCTAssertFalse(HomeError.isPossibleWindowRefusal(NSError(domain: "HMErrorDomain", code: 14)))
        XCTAssertFalse(HomeError.isPossibleWindowRefusal(NSError(domain: "HMFErrorDomain", code: 80)))
        XCTAssertFalse(HomeError.isPossibleWindowRefusal(NSError(domain: "HMErrorDomain", code: 4)))
        XCTAssertFalse(HomeError.isPossibleWindowRefusal(NSError(domain: NSCocoaErrorDomain, code: 80)))
    }

    /// `HomeKitBackend.call` throws this error, which needs HomeKit to test,
    /// so this tests the decision without HomeKit.
    func testToolCallErrorsKeepCancellationAndWrapOtherErrors() {
        var messages: [String] = []
        let cancellation = HomeError.toolCallError(for: CancellationError()) { error in
            messages.append("\(error)")
            return "wrapped"
        }
        XCTAssertTrue(cancellation is CancellationError, "\(cancellation)")
        XCTAssertEqual(messages, [], "A cancellation got a HomeKit error message")

        let other = HomeError.toolCallError(for: NSError(domain: "HMErrorDomain", code: 4)) { _ in "unreachable" }
        XCTAssertEqual((other as? HomeError)?.message, "unreachable")
    }

    func testKeepsHomeKitDescriptionDomainAndCodeInRefusals() {
        let error = NSError(
            domain: "HMErrorDomain",
            code: 80,
            userInfo: [NSLocalizedDescriptionKey: "Missing entitlement for API."]
        )
        let message = HomeError.possibleWindowRefusal(error).message
        XCTAssertTrue(message.contains("Missing entitlement for API."))
        XCTAssertTrue(message.contains("HMErrorDomain"))
        XCTAssertTrue(message.contains("80"))
        XCTAssertTrue(message.contains("iMCP Helper's window"))
    }

    func testConfirmationsNameWhatAChangeRefersTo() throws {
        let lock = "6F1C2A2E-6B0A-4C3E-9C6B-0D5F7C1E2A11"
        let scene = "0B7E9D44-1F7A-4F5C-8E2B-3C6A9D8E7F22"
        let export: Value = [
            "home": ["id": "1D2C3B4A-0000-4000-8000-000000000001", "name": "Home"],
            "accessories": [
                [
                    "accessory": ["id": "A0000000-0000-4000-8000-000000000002", "name": "Front Door"],
                    "services": [
                        [
                            "service": ["id": "A0000000-0000-4000-8000-000000000003", "name": "Lock"],
                            "characteristics": [["id": .string(lock), "description": "Lock Target State"]],
                        ]
                    ],
                ]
            ],
            "scenes": [["id": .string(scene), "name": "Good Night"]],
        ]
        let names = HomeConfirmation.names(in: export)
        XCTAssertEqual(names[try XCTUnwrap(UUID(uuidString: lock))], "Front Door › Lock › Lock Target State")
        XCTAssertEqual(names[try XCTUnwrap(UUID(uuidString: scene))], "Good Night")

        let write = try HomeConfirmation.request(
            tool: "characteristics_write",
            input: ["characteristic": .string(lock), "value": 1],
            names: names,
            clientName: "Claude"
        )
        XCTAssertEqual(write.action, "Change Accessory")
        XCTAssertEqual(write.clientName, "Claude")
        XCTAssertEqual(write.details.map(\.label), ["Characteristic", "Value"])
        XCTAssertEqual(write.details.map(\.value), ["Front Door › Lock › Lock Target State (\(lock))", "1"])

        let run = try HomeConfirmation.request(
            tool: "scenes_execute",
            input: ["scene": .string(scene)],
            names: names,
            clientName: nil
        )
        XCTAssertEqual(run.action, "Run Scene")
        XCTAssertEqual(run.details.map(\.value), ["Good Night (\(scene))"])

        // What the export doesn't name keeps its identifier.
        XCTAssertEqual(
            HomeConfirmation.identifiers(in: ["scene": .string(scene), "name": "Not an ID"]),
            [UUID(uuidString: scene)]
        )
        let unnamed = try HomeConfirmation.request(
            tool: "scenes_remove",
            input: ["scene": "other"],
            names: names,
            clientName: nil
        )
        XCTAssertEqual(unnamed.details.map(\.value), ["other"])
    }

    /// The helper accepts any spelling of a UUID, so the window names a lowercase one too.
    func testConfirmationsNameLowercaseIdentifiers() throws {
        let scene = "0B7E9D44-1F7A-4F5C-8E2B-3C6A9D8E7F22"
        let names = HomeConfirmation.names(in: ["scenes": [["id": .string(scene), "name": "Good Night"]]])
        let lowercase = scene.lowercased()
        let request = try HomeConfirmation.request(
            tool: "scenes_execute",
            input: ["scene": .string(lowercase)],
            names: names,
            clientName: nil
        )
        XCTAssertEqual(request.details.map(\.value), ["Good Night (\(lowercase))"])
    }

    /// Every action of a scene is in the window, on its own line, and a change that can't be shown is refused.
    func testConfirmationsShowEveryActionOrRefuse() throws {
        let ids = (0 ..< 40).map { _ in UUID() }
        let names = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, "Light \($0 + 1)\nTo: x") })
        let actions = ids.map { Value.object(["characteristic": .string($0.uuidString), "value": true]) }
        let request = try HomeConfirmation.request(
            tool: "scenes_update",
            input: ["scene": "id", "add_actions": .array(actions)],
            names: names,
            clientName: nil
        )
        XCTAssertEqual(request.details.map(\.value), ["40, listed below", "id"])
        let lines = try XCTUnwrap(request.body).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 41)
        XCTAssertEqual(lines.first, "Add Actions:")
        for (index, id) in ids.enumerated() {
            XCTAssertEqual(
                lines[index + 1],
                "\(index + 1). Characteristic: Light \(index + 1) To: x (\(id.uuidString)); Value: true"
            )
        }

        let long = Value.string(String(repeating: "a", count: HomeConfirmation.lineLength + 1))
        for input: [String: Value] in [["value": long], ["add_actions": [["value": long]]], ["trigger": ["a": long]]] {
            XCTAssertThrowsError(
                try HomeConfirmation.request(tool: "scenes_update", input: input, names: [:], clientName: nil)
            ) { XCTAssertTrue($0.localizedDescription.contains("nothing was changed")) }
        }
    }

    /// A change with more values than a person can read in time is refused, however short each one is.
    func testConfirmationsRefuseTooManyItems() throws {
        let id = Value.string(UUID().uuidString)
        let many: [String: Value] = [
            "room": id, "accessories": .array(Array(repeating: id, count: 100_000)),
        ]
        XCTAssertThrowsError(try HomeConfirmation.checkItemCount(of: many)) {
            XCTAssertTrue($0.localizedDescription.contains("too many parts"))
        }
        XCTAssertThrowsError(
            try HomeConfirmation.request(tool: "accessories_assign_room", input: many, names: [:], clientName: nil)
        ) { XCTAssertTrue($0.localizedDescription.contains("nothing was changed")) }

        // Values in nested lists and objects count too.
        let actions = Value.array(
            Array(repeating: ["characteristic": id, "value": true], count: HomeConfirmation.itemCount / 2 + 1)
        )
        XCTAssertThrowsError(try HomeConfirmation.checkItemCount(of: ["add_actions": actions]))

        let most: [String: Value] = ["accessories": .array(Array(repeating: "a", count: HomeConfirmation.itemCount))]
        XCTAssertNoThrow(try HomeConfirmation.checkItemCount(of: most))
        XCTAssertThrowsError(try HomeConfirmation.checkItemCount(of: most.merging(["room": id]) { $1 }))
    }

    /// A body longer than a person can read in time is refused, from one long item or from many shorter ones.
    func testConfirmationsRefuseALongBody() throws {
        let long = Value.string(String(repeating: "a", count: 5_000_000))
        XCTAssertThrowsError(
            try HomeConfirmation.request(
                tool: "accessories_assign_room",
                input: ["accessories": [long]],
                names: [:],
                clientName: nil
            )
        ) { XCTAssertTrue($0.localizedDescription.contains("nothing was changed")) }

        let line = Value.string(String(repeating: "a", count: HomeConfirmation.lineLength - 10))
        let count = HomeConfirmation.bodyLength / HomeConfirmation.lineLength + 1
        XCTAssertLessThan(count, HomeConfirmation.itemCount)
        XCTAssertThrowsError(
            try HomeConfirmation.request(
                tool: "accessories_assign_room",
                input: ["accessories": .array(Array(repeating: line, count: count))],
                names: [:],
                clientName: nil
            )
        ) { XCTAssertTrue($0.localizedDescription.contains("too long")) }

        let shorter = try HomeConfirmation.request(
            tool: "accessories_assign_room",
            input: ["accessories": .array(Array(repeating: line, count: count - 2))],
            names: [:],
            clientName: nil
        )
        XCTAssertLessThanOrEqual(try XCTUnwrap(shorter.body).count, HomeConfirmation.bodyLength)
    }

    /// Keys and empty lists count too, so a change can't fill the window with rows that have no value.
    func testConfirmationsRefuseTooManyKeys() throws {
        func assertRefused(_ input: [String: Value], line: UInt = #line) {
            XCTAssertThrowsError(try HomeConfirmation.checkItemCount(of: input), line: line) {
                XCTAssertTrue($0.localizedDescription.contains("too many parts"), line: line)
            }
            XCTAssertThrowsError(
                try HomeConfirmation.request(tool: "rooms_create", input: input, names: [:], clientName: nil),
                line: line
            ) { XCTAssertTrue($0.localizedDescription.contains("nothing was changed"), line: line) }
        }
        func emptyLists(_ count: Int) -> [String: Value] {
            Dictionary(uniqueKeysWithValues: (0 ..< count).map { ("key\($0)", []) })
        }
        assertRefused(emptyLists(10_000).merging(["name": "Den"]) { $1 })
        assertRefused(emptyLists(HomeConfirmation.detailCount + 1))
        XCTAssertNoThrow(try HomeConfirmation.checkItemCount(of: emptyLists(HomeConfirmation.detailCount)))
        assertRefused(["trigger": .object(emptyLists(10_000))])
        assertRefused(["rooms": .array(Array(repeating: [], count: 10_000))])

        // The largest scene that the number of values allows also fits the number of keys.
        let action: Value = ["characteristic": "id", "value": true]
        let actions = Value.array(Array(repeating: action, count: HomeConfirmation.itemCount / 2 - 1))
        XCTAssertNoThrow(try HomeConfirmation.checkItemCount(of: ["name": "Night", "home": "id", "actions": actions]))

        for tool in HomeTools.tools(backend: backend) {
            let properties = try Value(tool.inputSchema).objectValue?["properties"]?.objectValue ?? [:]
            XCTAssertLessThanOrEqual(properties.count, HomeConfirmation.detailCount, tool.name)
        }
    }

    /// One character can have any number of combining marks, so the window's text is limited in bytes too.
    func testConfirmationsRefuseTooManyBytes() throws {
        func request(_ input: [String: Value], names: [UUID: String] = [:], clientName: String? = nil) throws
            -> OutboundConfirmationRequest
        {
            try HomeConfirmation.request(tool: "zones_create", input: input, names: names, clientName: clientName)
        }
        let marked = "a" + String(repeating: "\u{301}", count: 50_000)
        XCTAssertEqual(marked.count, 1)
        let id = UUID()
        let requests: [() throws -> OutboundConfirmationRequest] = [
            { try request(["name": .string(marked)]) },
            { try request(["name": "Up", "rooms": [.string(marked)]]) },
            { try request([marked: "Up"]) },
            { try request(["home": .string(id.uuidString)], names: [id: marked]) },
            { try request(["name": "Up"], clientName: marked) },
        ]
        for (index, request) in requests.enumerated() {
            XCTAssertThrowsError(try request(), "\(index)") {
                XCTAssertTrue($0.localizedDescription.contains("too long"), "\(index)")
            }
        }

        // Lines that each fit can still be too many bytes together.
        let line = "a" + String(repeating: "\u{301}", count: HomeConfirmation.lineByteCount / 2 - 10)
        let count = HomeConfirmation.textByteCount / HomeConfirmation.lineByteCount + 1
        XCTAssertNoThrow(try request(["rooms": .array(Array(repeating: .string(line), count: count - 2))]))
        XCTAssertThrowsError(try request(["rooms": .array(Array(repeating: .string(line), count: count))]))

        // A long name in a script with three bytes for each character still fits.
        let name = String(repeating: "家", count: HomeConfirmation.lineLength)
        XCTAssertEqual(try request(["name": .string(name)]).details.map(\.value), [name])
    }

    /// A lookup that fails stops the change instead of asking about identifiers alone.
    func testAFailedLookupStopsTheChange() async throws {
        let id = UUID()
        let input: [String: Value] = ["scene": .string(id.uuidString)]
        let homes: Value = ["homes": [["id": "1"], ["id": "2"]]]
        let names = try await HomeConfirmation.names(for: input) { tool, input in
            guard tool == "home_export" else { return homes }
            return input["home"] == "2" ? ["scenes": [["id": .string(id.uuidString), "name": "Good Night"]]] : [:]
        }
        XCTAssertEqual(names, [id: "Good Night"])

        for failing in ["homes_list", "home_export"] {
            do {
                _ = try await HomeConfirmation.names(for: input) { tool, _ in
                    if tool == failing { throw HomeError("No answer.") }
                    return homes
                }
                XCTFail("A failed \(failing) must stop the change.")
            } catch let error as HomeError {
                XCTAssertTrue(error.message.contains("nothing was changed"))
                XCTAssertTrue(error.message.contains("No answer."))
            }
        }
        // Without identifiers there is nothing to look up.
        let none = try await HomeConfirmation.names(for: ["name": "Den"]) { _, _ in throw HomeError("No answer.") }
        XCTAssertEqual(none, [:])
    }

    /// Every tool that changes the home has its own title in the confirmation window.
    func testEveryChangeHasATitle() {
        for tool in HomeTools.tools(backend: backend) where tool.annotations.readOnlyHint != true {
            XCTAssertNotEqual(HomeConfirmation.action(for: tool.name), "Change Home", tool.name)
        }
    }

    private func validate(_ name: String, _ input: [String: Value]) throws {
        let tool = try XCTUnwrap(HomeTools.tools(backend: backend).first { $0.name == name })
        try HomeInput.validate(input, schema: tool.inputSchema)
    }
}

private actor HomeToolRecorder: HomeBackend {
    var names: [String] = []
    func call(_ tool: String, _ input: [String: Value]) async throws -> Value {
        names.append(tool)
        return .object(input)
    }
}
