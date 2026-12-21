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

    func testConfirmationsNameWhatAChangeRefersTo() {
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
        XCTAssertEqual(names[lock], "Front Door › Lock › Lock Target State")
        XCTAssertEqual(names[scene], "Good Night")

        let write = HomeConfirmation.request(
            tool: "characteristics_write",
            input: ["characteristic": .string(lock), "value": 1],
            names: names,
            clientName: "Claude"
        )
        XCTAssertEqual(write.action, "Change Accessory")
        XCTAssertEqual(write.clientName, "Claude")
        XCTAssertEqual(write.details.map(\.label), ["Characteristic", "Value"])
        XCTAssertEqual(write.details.map(\.value), ["Front Door › Lock › Lock Target State (\(lock))", "1"])

        let run = HomeConfirmation.request(
            tool: "scenes_execute",
            input: ["scene": .string(scene)],
            names: names,
            clientName: nil
        )
        XCTAssertEqual(run.action, "Run Scene")
        XCTAssertEqual(run.details.map(\.value), ["Good Night (\(scene))"])

        // What the export doesn't name keeps its identifier.
        XCTAssertEqual(HomeConfirmation.identifiers(in: ["scene": .string(scene), "name": "Not an ID"]), [scene])
        let unnamed = HomeConfirmation.request(
            tool: "scenes_remove",
            input: ["scene": "other"],
            names: names,
            clientName: nil
        )
        XCTAssertEqual(unnamed.details.map(\.value), ["other"])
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
