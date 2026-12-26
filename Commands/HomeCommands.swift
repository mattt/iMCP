import ArgumentParser
import MCP

/// `imcp home`
struct HomeCommand: ServiceCommand {
    static let serviceName = "Home"
    static let configuration = CommandConfiguration(
        commandName: "home",
        abstract: "See and control the homes, rooms, and accessories in the Home app.",
        discussion: """
            Everything in a home has an identifier, which the list commands show.
            iMCP shows a window on the Mac that asks you before each change.
            """,
        subcommands: [
            List.self, Export.self, Rooms.self, Zones.self, Accessories.self, Services.self,
            Characteristics.self, Scenes.self, Automations.self,
        ]
    )

    /// The home, for the commands that need one.
    struct HomeOptions: ParsableArguments {
        /// The entry that each command adds to its ``ToolUse``.
        static let properties = ["home": "home"]

        @Option(help: "The home's identifier. You need it only when you have more than one home.")
        var home: String?
    }

    /// Returns a characteristic's value: a Boolean value or a number if it's written as one in JSON, or else a string.
    /// A string in JSON's quotation marks is what they contain, so `"1"` is a string.
    static func value(from text: String) -> Value {
        switch try? JSONText(parsing: text) {
        case .string(let string): return .string(string)
        case .null: return .string(text)
        default: return APICommand.value(from: text)
        }
    }

    /// Returns the actions in `texts`, each a characteristic and its value.
    static func actions(from texts: [String]) -> Value? {
        guard !texts.isEmpty else { return nil }
        return .array(texts.compactMap(assignment))
    }

    /// Returns the characteristic and the value in `text`, which has the form `characteristic=value`.
    static func assignment(from text: String) -> Value? {
        let parts = text.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return nil }
        return ["characteristic": .string(String(parts[0])), "value": value(from: String(parts[1]))]
    }

    /// Throws unless each of `texts` has the form `characteristic=value`.
    static func checkAssignments(_ texts: [String]) throws {
        for text in texts where assignment(from: text) == nil {
            throw ValidationError("\"\(text)\" isn't in the form characteristic=value.")
        }
    }

    /// Returns the elements of a list with their identifiers, and with the number of things that each one holds.
    static func listText(for result: JSONText, style: TextStyle) -> String {
        guard let elements = result.elements else { return GenericText.format(result, style: style) }
        return IdentifiedText.list(elements, key: "id", omitting: ["limitations"], style: style)
    }

    /// Returns a failure if any part of a result that has one part for each identifier isn't `ok`.
    static func batchFailure(in result: JSONText) -> CommandFailure? {
        guard result.elements?.contains(where: { $0["ok"] == .bool(false) }) == true else { return nil }
        return CommandFailure(code: .failure, message: "The tool failed for some of the identifiers.")
    }

    // MARK: - Homes

    struct List: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the homes.",
            discussion: """
                Examples:
                  imcp home list

                Tool: homes_list
                """
        )
        static let uses = [ToolUse("homes_list")]

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call()
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let homes = result["homes"], homes.elements?.isEmpty == false else {
                return GenericText.format(result, style: style)
            }
            return listText(for: homes, style: style)
        }
    }

    struct Export: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print everything in a home.",
            discussion: """
                Examples:
                  imcp home export --json > home.json

                The text leaves parts out. The JSON has everything.

                Tool: home_export
                """
        )
        static let uses = [
            ToolUse("home_export", HomeOptions.properties.merging(["include-values": "include_values"]) { $1 })
        ]

        @OptionGroup var home: HomeOptions

        @Flag(help: "Read the value of each characteristic now. This is slower.")
        var includeValues = false

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["home": home.home, "include-values": includeValues ? true : nil])
        }
    }

    // MARK: - Rooms

    struct Rooms: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List and change rooms.",
            subcommands: [List.self, Create.self, Rename.self, Delete.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the rooms in a home.",
                discussion: """
                    Examples:
                      imcp home rooms list

                    Tool: rooms_list
                    """
            )
            static let uses = [ToolUse("rooms_list", HomeOptions.properties)]

            @OptionGroup var home: HomeOptions
            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["home": home.home])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                listText(for: result, style: style)
            }
        }

        struct Create: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Create a room.",
                discussion: """
                    Examples:
                      imcp home rooms create --name Den

                    This changes your home. iMCP shows a window on the Mac that asks you first.

                    Tool: rooms_create
                    """
            )
            static let uses = [ToolUse("rooms_create", HomeOptions.properties.merging(["name": "name"]) { $1 })]

            @Option(help: "The room's name.")
            var name: String

            @OptionGroup var home: HomeOptions
            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["home": home.home, "name": name])
            }
        }

        struct Rename: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Rename a room.",
                discussion: """
                    Examples:
                      imcp home rooms rename 0A1B2C3D-0000-0000-0000-000000000000 --name Den

                    This changes your home. iMCP shows a window on the Mac that asks you first.

                    Tool: rooms_rename
                    """
            )
            static let uses = [ToolUse("rooms_rename", ["id": "room", "name": "name"])]

            @Argument(help: "The room's identifier.")
            var id: String

            @Option(help: "The new name.")
            var name: String

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id, "name": name])
            }
        }

        struct Delete: ConfirmedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Delete a room. Its accessories go to the Default Room.",
                discussion: """
                    Examples:
                      imcp home rooms delete 0A1B2C3D-0000-0000-0000-000000000000

                    This deletes the room, and asks first. iMCP also shows a window on the Mac that asks you.

                    Tool: rooms_remove
                    """
            )
            static let uses = [ToolUse("rooms_remove", ["id": "room"])]

            @Argument(help: "The room's identifier.")
            var id: String

            @OptionGroup var confirmation: ConfirmationOptions
            @OptionGroup var output: OutputOptions

            var question: String { "Delete the room \"\(id)\"? Its accessories go to the Default Room." }

            func call() -> ToolCall {
                Self.use.call(["id": id])
            }
        }
    }

    // MARK: - Zones

    struct Zones: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List and change zones, which are groups of rooms.",
            subcommands: [List.self, Create.self, Edit.self, Delete.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the zones in a home, and the rooms in each.",
                discussion: """
                    Examples:
                      imcp home zones list

                    Tool: zones_list
                    """
            )
            static let uses = [ToolUse("zones_list", HomeOptions.properties)]

            @OptionGroup var home: HomeOptions
            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["home": home.home])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                listText(for: result, style: style)
            }
        }

        struct Create: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Create a zone.",
                discussion: """
                    Examples:
                      imcp home zones create --name Upstairs --room 0A1B2C3D-0000-0000-0000-000000000000

                    This changes your home. iMCP shows a window on the Mac that asks you first.

                    Tool: zones_create
                    """
            )
            static let uses = [
                ToolUse("zones_create", HomeOptions.properties.merging(["name": "name", "room": "rooms"]) { $1 })
            ]

            @Option(help: "The zone's name.")
            var name: String

            @Option(help: ArgumentHelp("A room in the zone. Repeat the flag for more.", valueName: "id"))
            var room: [String] = []

            @OptionGroup var home: HomeOptions
            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["home": home.home, "name": name, "room": room])
            }
        }

        struct Edit: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Rename a zone, or change its rooms.",
                discussion: """
                    Examples:
                      imcp home zones edit 0A1B2C3D-0000-0000-0000-000000000000 --name Upstairs
                      imcp home zones edit 0A1B2C3D-0000-0000-0000-000000000000 \\
                        --add-room 4E5F6A7B-0000-0000-0000-000000000000

                    This changes your home. iMCP shows a window on the Mac that asks you first.

                    Tool: zones_update
                    """
            )
            static let uses = [
                ToolUse(
                    "zones_update",
                    ["id": "zone", "name": "name", "add-room": "add_rooms", "remove-room": "remove_rooms"]
                )
            ]

            @Argument(help: "The zone's identifier.")
            var id: String

            @Option(help: "The new name.")
            var name: String?

            @Option(help: ArgumentHelp("A room to add. Repeat the flag for more.", valueName: "id"))
            var addRoom: [String] = []

            @Option(help: ArgumentHelp("A room to remove from the zone. Repeat the flag for more.", valueName: "id"))
            var removeRoom: [String] = []

            @OptionGroup var output: OutputOptions

            func validate() throws {
                guard name != nil || !addRoom.isEmpty || !removeRoom.isEmpty else {
                    throw ValidationError("Give --name, --add-room, or --remove-room.")
                }
            }

            func call() -> ToolCall {
                Self.use.call(["id": id, "name": name, "add-room": addRoom, "remove-room": removeRoom])
            }
        }

        struct Delete: ConfirmedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Delete a zone. Its rooms stay.",
                discussion: """
                    Examples:
                      imcp home zones delete 0A1B2C3D-0000-0000-0000-000000000000

                    This deletes the zone, and asks first. iMCP also shows a window on the Mac that asks you.

                    Tool: zones_remove
                    """
            )
            static let uses = [ToolUse("zones_remove", ["id": "zone"])]

            @Argument(help: "The zone's identifier.")
            var id: String

            @OptionGroup var confirmation: ConfirmationOptions
            @OptionGroup var output: OutputOptions

            var question: String { "Delete the zone \"\(id)\"? Its rooms stay." }

            func call() -> ToolCall {
                Self.use.call(["id": id])
            }
        }
    }

    // MARK: - Accessories

    struct Accessories: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List, inspect, and organize accessories.",
            subcommands: [List.self, View.self, Identify.self, Rename.self, Move.self, Delete.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the accessories in a home.",
                discussion: """
                    Examples:
                      imcp home accessories list
                      imcp home accessories list --name-contains lamp --no-reachable

                    Tool: accessories_list
                    """
            )
            static let uses = [
                ToolUse(
                    "accessories_list",
                    HomeOptions.properties.merging([
                        "room": "room", "category": "category", "name-contains": "name_contains",
                        "reachable": "reachable", "bridged": "bridged", "in-default-room": "in_default_room",
                    ]) { $1 }
                )
            ]

            @Option(help: ArgumentHelp("List only accessories in this room.", valueName: "id"))
            var room: String?

            @Option(help: "List only accessories in this category.")
            var category: String?

            @Option(help: "List only accessories whose name contains this text.")
            var nameContains: String?

            @Flag(inversion: .prefixedNo, help: "List only accessories that iMCP can reach, or can't.")
            var reachable: Bool?

            @Flag(inversion: .prefixedNo, help: "List only accessories behind a bridge, or not.")
            var bridged: Bool?

            @Flag(inversion: .prefixedNo, help: "List only accessories in the Default Room, or in other rooms.")
            var inDefaultRoom: Bool?

            @OptionGroup var home: HomeOptions
            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call([
                    "home": home.home, "room": room, "category": category, "name-contains": nameContains,
                    "reachable": reachable, "bridged": bridged, "in-default-room": inDefaultRoom,
                ])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                listText(for: result, style: style)
            }
        }

        struct View: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Show an accessory, its services, and their characteristics.",
                discussion: """
                    Examples:
                      imcp home accessories view 0A1B2C3D-0000-0000-0000-000000000000 --include-values

                    Tool: accessories_get
                    """
            )
            static let uses = [
                ToolUse("accessories_get", ["id": "accessory", "include-values": "include_values"])
            ]

            @Argument(help: "The accessory's identifier.")
            var id: String

            @Flag(help: "Read the value of each characteristic now.")
            var includeValues = false

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id, "include-values": includeValues ? true : nil])
            }

            /// The accessory, and under it each service and its characteristics, all with their identifiers.
            static func text(for result: JSONText, style: TextStyle) -> String {
                guard let accessory = result["accessory"], let services = result["services"]?.elements else {
                    return GenericText.format(result, style: style)
                }
                func list(_ elements: [JSONText], nameKeys: [String], indentation: Int) -> [String] {
                    let indented = TextStyle(usesColor: style.usesColor, width: style.width.map { $0 - indentation })
                    let text = IdentifiedText.list(
                        elements,
                        key: "id",
                        nameKeys: nameKeys,
                        omitting: ["services", "type"],
                        style: indented
                    )
                    return text.split(separator: "\n").map { String(repeating: " ", count: indentation) + $0 }
                }
                var lines = list([accessory], nameKeys: ["name"], indentation: 0)
                for service in services {
                    lines += list([service["service"] ?? .null], nameKeys: ["name", "description"], indentation: 2)
                    // The value is what a person looks for, so it comes before the rest.
                    let characteristics = (service["characteristics"]?.elements ?? []).map { characteristic in
                        guard case .object(let members) = characteristic else { return characteristic }
                        let isValue = { (member: JSONText.Member) in ["value", "error"].contains(member.key) }
                        return .object(members.filter(isValue) + members.filter { !isValue($0) })
                    }
                    lines += list(characteristics, nameKeys: ["description"], indentation: 4)
                }
                return lines.joined(separator: "\n")
            }
        }

        struct Identify: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Make an accessory show which one it is, with a light or a sound.",
                discussion: """
                    Examples:
                      imcp home accessories identify 0A1B2C3D-0000-0000-0000-000000000000

                    This makes the accessory blink or beep. iMCP shows a window on the Mac that asks you first.

                    Tool: accessories_identify
                    """
            )
            static let uses = [ToolUse("accessories_identify", ["id": "accessory"])]

            @Argument(help: "The accessory's identifier.")
            var id: String

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id])
            }
        }

        struct Rename: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Rename an accessory.",
                discussion: """
                    Examples:
                      imcp home accessories rename 0A1B2C3D-0000-0000-0000-000000000000 --name "Desk Lamp"

                    This changes your home. iMCP shows a window on the Mac that asks you first.

                    Tool: accessories_rename
                    """
            )
            static let uses = [ToolUse("accessories_rename", ["id": "accessory", "name": "name"])]

            @Argument(help: "The accessory's identifier.")
            var id: String

            @Option(help: "The new name.")
            var name: String

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id, "name": name])
            }
        }

        struct Move: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Move accessories to a room.",
                discussion: """
                    Examples:
                      imcp home accessories move 0A1B2C3D-0000-0000-0000-000000000000 \\
                        --room 4E5F6A7B-0000-0000-0000-000000000000

                    This changes your home. iMCP shows a window on the Mac that asks you first.
                    The result says whether each accessory moved.

                    Tool: accessories_assign_room
                    """
            )
            static let uses = [ToolUse("accessories_assign_room", ["id": "accessories", "room": "room"])]

            @Argument(help: "The accessories' identifiers.")
            var id: [String]

            @Option(help: ArgumentHelp("The room to move them to.", valueName: "id"))
            var room: String

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id, "room": room])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                listText(for: result, style: style)
            }

            static func failure(in result: JSONText) -> CommandFailure? { batchFailure(in: result) }
        }

        struct Delete: ConfirmedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Remove an accessory from its home.",
                discussion: """
                    Examples:
                      imcp home accessories delete 0A1B2C3D-0000-0000-0000-000000000000

                    This removes the accessory, and asks first. iMCP also shows a window on the Mac that asks you.
                    To use the accessory again, you have to pair it again.

                    Tool: accessories_remove
                    """
            )
            static let uses = [ToolUse("accessories_remove", ["id": "accessory"])]

            @Argument(help: "The accessory's identifier.")
            var id: String

            @OptionGroup var confirmation: ConfirmationOptions
            @OptionGroup var output: OutputOptions

            var question: String {
                "Remove the accessory \"\(id)\" from its home? To use it again, you have to pair it again."
            }

            func call() -> ToolCall {
                Self.use.call(["id": id])
            }
        }
    }

    // MARK: - Services and characteristics

    struct Services: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Rename the services of an accessory.",
            subcommands: [Rename.self]
        )

        struct Rename: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Rename a service, such as one outlet of a power strip.",
                discussion: """
                    Examples:
                      imcp home services rename 0A1B2C3D-0000-0000-0000-000000000000 --name "Left Outlet"

                    "imcp home accessories view" shows the services of an accessory.
                    This changes your home. iMCP shows a window on the Mac that asks you first.

                    Tool: services_rename
                    """
            )
            static let uses = [ToolUse("services_rename", ["id": "service", "name": "name"])]

            @Argument(help: "The service's identifier.")
            var id: String

            @Option(help: "The new name.")
            var name: String

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id, "name": name])
            }
        }
    }

    struct Characteristics: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Read and set the characteristics of accessories, such as power and brightness.",
            subcommands: [Read.self, Write.self]
        )

        struct Read: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Read the values of characteristics.",
                discussion: """
                    Examples:
                      imcp home characteristics read 0A1B2C3D-0000-0000-0000-000000000000

                    "imcp home accessories view" shows the characteristics of an accessory.

                    Tool: characteristics_read
                    """
            )
            static let uses = [ToolUse("characteristics_read", ["id": "characteristics"])]

            @Argument(help: "The characteristics' identifiers.")
            var id: [String]

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                listText(for: result, style: style)
            }

            static func failure(in result: JSONText) -> CommandFailure? { batchFailure(in: result) }
        }

        struct Write: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Set a characteristic, such as to turn on a light.",
                discussion: """
                    Examples:
                      imcp home characteristics write 0A1B2C3D-0000-0000-0000-000000000000 --value true
                      imcp home characteristics write 0A1B2C3D-0000-0000-0000-000000000000 --value 40

                    This controls the accessory. iMCP shows a window on the Mac that asks you first.
                    This can unlock a door or open a garage door.
                    A value that is true, false, or a number is sent as that type, and any other as a string.
                    To send a number as a string, put it in JSON quotation marks: --value '"40"'.

                    Tool: characteristics_write
                    """
            )
            static let uses = [ToolUse("characteristics_write", ["id": "characteristic", "value": "value"])]

            @Argument(help: "The characteristic's identifier.")
            var id: String

            @Option(parsing: .unconditional, help: "The value to set. Data is in base64.")
            var value: String

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id, "value": HomeCommand.value(from: value)])
            }
        }
    }

    // MARK: - Scenes

    struct Scenes: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List, run, and change scenes.",
            subcommands: [List.self, Create.self, Edit.self, Run.self, Delete.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the scenes in a home.",
                discussion: """
                    Examples:
                      imcp home scenes list
                      imcp home scenes list --json

                    The text has the number of actions in each scene. The JSON has the actions.

                    Tool: scenes_list
                    """
            )
            static let uses = [ToolUse("scenes_list", HomeOptions.properties)]

            @OptionGroup var home: HomeOptions
            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["home": home.home])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                listText(for: result, style: style)
            }
        }

        struct Create: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Create a scene.",
                discussion: """
                    Examples:
                      imcp home scenes create --name Reading \\
                        --action 0A1B2C3D-0000-0000-0000-000000000000=true \\
                        --action 4E5F6A7B-0000-0000-0000-000000000000=40

                    This changes your home. iMCP shows a window on the Mac that asks you first.

                    Tool: scenes_create
                    """
            )
            static let uses = [
                ToolUse("scenes_create", HomeOptions.properties.merging(["name": "name", "action": "actions"]) { $1 })
            ]

            @Option(help: "The scene's name.")
            var name: String

            @Option(
                help: ArgumentHelp(
                    "A characteristic and the value that the scene sets. Repeat the flag for more.",
                    valueName: "characteristic=value"
                )
            )
            var action: [String]

            @OptionGroup var home: HomeOptions
            @OptionGroup var output: OutputOptions

            func validate() throws {
                try checkAssignments(action)
            }

            func call() -> ToolCall {
                Self.use.call(["home": home.home, "name": name, "action": actions(from: action)])
            }
        }

        struct Edit: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Rename a scene, or change what it does.",
                discussion: """
                    Examples:
                      imcp home scenes edit 0A1B2C3D-0000-0000-0000-000000000000 --name Reading
                      imcp home scenes edit 0A1B2C3D-0000-0000-0000-000000000000 \\
                        --add-action 4E5F6A7B-0000-0000-0000-000000000000=40

                    This changes your home. iMCP shows a window on the Mac that asks you first.

                    Tool: scenes_update
                    """
            )
            static let uses = [
                ToolUse(
                    "scenes_update",
                    [
                        "id": "scene", "name": "name", "add-action": "add_actions",
                        "remove-characteristic": "remove_characteristics",
                    ]
                )
            ]

            @Argument(help: "The scene's identifier.")
            var id: String

            @Option(help: "The new name.")
            var name: String?

            @Option(
                help: ArgumentHelp(
                    "A characteristic and the value that the scene sets, new or changed. Repeat the flag for more.",
                    valueName: "characteristic=value"
                )
            )
            var addAction: [String] = []

            @Option(
                help: ArgumentHelp(
                    "A characteristic that the scene no longer sets. Repeat the flag for more.",
                    valueName: "id"
                )
            )
            var removeCharacteristic: [String] = []

            @OptionGroup var output: OutputOptions

            func validate() throws {
                guard name != nil || !addAction.isEmpty || !removeCharacteristic.isEmpty else {
                    throw ValidationError("Give --name, --add-action, or --remove-characteristic.")
                }
                try checkAssignments(addAction)
            }

            func call() -> ToolCall {
                Self.use.call([
                    "id": id, "name": name, "add-action": actions(from: addAction),
                    "remove-characteristic": removeCharacteristic,
                ])
            }
        }

        struct Run: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Run a scene.",
                discussion: """
                    Examples:
                      imcp home scenes run 0A1B2C3D-0000-0000-0000-000000000000

                    This controls the accessories in the scene. iMCP shows a window on the Mac that asks you first.
                    This can unlock a door or open a garage door.

                    Tool: scenes_execute
                    """
            )
            static let uses = [ToolUse("scenes_execute", ["id": "scene"])]

            @Argument(help: "The scene's identifier.")
            var id: String

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id])
            }
        }

        struct Delete: ConfirmedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Delete a scene.",
                discussion: """
                    Examples:
                      imcp home scenes delete 0A1B2C3D-0000-0000-0000-000000000000

                    This deletes the scene, and asks first. iMCP also shows a window on the Mac that asks you.

                    Tool: scenes_remove
                    """
            )
            static let uses = [ToolUse("scenes_remove", ["id": "scene"])]

            @Argument(help: "The scene's identifier.")
            var id: String

            @OptionGroup var confirmation: ConfirmationOptions
            @OptionGroup var output: OutputOptions

            var question: String { "Delete the scene \"\(id)\"?" }

            func call() -> ToolCall {
                Self.use.call(["id": id])
            }
        }
    }

    // MARK: - Automations

    struct Automations: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List and change automations, which run scenes by themselves.",
            subcommands: [List.self, Create.self, Edit.self, Delete.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the automations in a home.",
                discussion: """
                    Examples:
                      imcp home automations list

                    The list can leave out parts of automations that you made in the Home app or in Shortcuts.

                    Tool: automations_list
                    """
            )
            static let uses = [ToolUse("automations_list", HomeOptions.properties)]

            @OptionGroup var home: HomeOptions
            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["home": home.home])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                listText(for: result, style: style)
            }
        }

        struct Create: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Create an automation that runs scenes at a time, or when something happens.",
                discussion: """
                    Examples:
                      imcp home automations create --name Morning \\
                        --scene 0A1B2C3D-0000-0000-0000-000000000000 \\
                        --fire-at 2027-01-04T07:00:00-08:00 --recurrence daily
                      imcp home automations create --name Evening \\
                        --scene 0A1B2C3D-0000-0000-0000-000000000000 --event sunset --offset-minutes -15
                      imcp home automations create --name "Door opened" \\
                        --scene 0A1B2C3D-0000-0000-0000-000000000000 \\
                        --characteristic 4E5F6A7B-0000-0000-0000-000000000000=1

                    Give one of --fire-at, --characteristic, and --event. The automation is on from the start.
                    This changes your home. iMCP shows a window on the Mac that asks you first.
                    After that, the automation runs its scenes without asking,
                    which can unlock a door or open a garage door.

                    Tool: automations_create
                    """
            )
            static let uses = [
                ToolUse(
                    "automations_create",
                    HomeOptions.properties.merging([
                        "name": "name", "scene": "scenes",
                        // One object holds what starts the automation.
                        "fire-at": "trigger", "recurrence": "trigger", "characteristic": "trigger",
                        "event": "trigger", "offset-minutes": "trigger",
                    ]) { $1 }
                )
            ]

            enum Event: String, CaseIterable, ExpressibleByArgument {
                case sunrise, sunset
            }

            @Option(help: "The automation's name.")
            var name: String

            @Option(help: ArgumentHelp("A scene to run. Repeat the flag for more.", valueName: "id"))
            var scene: [String]

            @Option(help: "Run at this time, in ISO 8601 with a time zone and in whole minutes.")
            var fireAt: String?

            @Option(
                help: ArgumentHelp(
                    """
                    With --fire-at, run again each day (daily), or on a day of the week, \
                    from 1 for Sunday to 7 for Saturday. Repeat the flag for more days.
                    """,
                    valueName: "daily|1-7"
                )
            )
            var recurrence: [String] = []

            @Option(
                help: ArgumentHelp(
                    "Run when this characteristic gets this value.",
                    valueName: "characteristic=value"
                )
            )
            var characteristic: String?

            @Option(help: "Run at sunrise or sunset.")
            var event: Event?

            @Option(
                parsing: .unconditional,
                help: "With --event, run this many minutes after it, or before it for a negative number."
            )
            var offsetMinutes: Int?

            @OptionGroup var home: HomeOptions
            @OptionGroup var output: OutputOptions

            func validate() throws {
                guard [fireAt != nil, characteristic != nil, event != nil].filter({ $0 }).count == 1 else {
                    throw ValidationError("Give one of --fire-at, --characteristic, and --event.")
                }
                guard recurrence.isEmpty || fireAt != nil else {
                    throw ValidationError("Give --recurrence only with --fire-at.")
                }
                guard offsetMinutes == nil || event != nil else {
                    throw ValidationError("Give --offset-minutes only with --event.")
                }
                guard recurrence.isEmpty || recurrence == ["daily"] || weekdays != nil else {
                    throw ValidationError("Give --recurrence daily, or days from 1 to 7, each one time.")
                }
                try checkAssignments([characteristic].compactMap { $0 })
            }

            /// The days of the week in `recurrence`, or `nil` if it has anything else or a day twice.
            private var weekdays: [Int]? {
                let days = recurrence.compactMap(Int.init).filter { (1 ... 7).contains($0) }
                return days.count == recurrence.count && Set(days).count == days.count ? days : nil
            }

            private var trigger: Value? {
                if let characteristic { return assignment(from: characteristic) }
                var trigger: [String: Value] = [:]
                if let event {
                    trigger["event"] = .string(event.rawValue)
                    trigger["offset_minutes"] = offsetMinutes.map { .int($0) }
                } else if let fireAt {
                    trigger["fire_at"] = .string(fireAt)
                    if recurrence == ["daily"] {
                        trigger["recurrence"] = "daily"
                    } else if !recurrence.isEmpty {
                        trigger["recurrence"] = weekdays?.toolValue
                    }
                }
                return .object(trigger)
            }

            func call() -> ToolCall {
                Self.use.call(["home": home.home, "name": name, "scene": scene, "event": trigger])
            }
        }

        struct Edit: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Rename an automation, or turn it on or off.",
                discussion: """
                    Examples:
                      imcp home automations edit 0A1B2C3D-0000-0000-0000-000000000000 --no-enabled

                    This changes your home. iMCP shows a window on the Mac that asks you first.

                    Tool: automations_update
                    """
            )
            static let uses = [
                ToolUse("automations_update", ["id": "automation", "name": "name", "enabled": "enabled"])
            ]

            @Argument(help: "The automation's identifier.")
            var id: String

            @Option(help: "The new name.")
            var name: String?

            @Flag(inversion: .prefixedNo, help: "Turn the automation on or off.")
            var enabled: Bool?

            @OptionGroup var output: OutputOptions

            func validate() throws {
                guard name != nil || enabled != nil else {
                    throw ValidationError("Give --name, --enabled, or --no-enabled.")
                }
            }

            func call() -> ToolCall {
                Self.use.call(["id": id, "name": name, "enabled": enabled])
            }
        }

        struct Delete: ConfirmedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Delete an automation.",
                discussion: """
                    Examples:
                      imcp home automations delete 0A1B2C3D-0000-0000-0000-000000000000

                    This deletes the automation, and asks first. iMCP also shows a window on the Mac that asks you.

                    Tool: automations_remove
                    """
            )
            static let uses = [ToolUse("automations_remove", ["id": "automation"])]

            @Argument(help: "The automation's identifier.")
            var id: String

            @OptionGroup var confirmation: ConfirmationOptions
            @OptionGroup var output: OutputOptions

            var question: String { "Delete the automation \"\(id)\"?" }

            func call() -> ToolCall {
                Self.use.call(["id": id])
            }
        }
    }
}
