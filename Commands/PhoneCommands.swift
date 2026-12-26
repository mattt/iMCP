import ArgumentParser

/// `imcp phone`
struct PhoneCommand: ServiceCommand {
    static let serviceName = "Phone"
    static let configuration = CommandConfiguration(
        commandName: "phone",
        abstract: "Show your call history, and start a call.",
        subcommands: [Calls.self, Call.self]
    )

    struct Calls: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show your call history.",
            subcommands: [List.self]
        )

        struct List: LimitedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List calls.",
                discussion: """
                    Examples:
                      imcp phone calls list --call-type missed
                      imcp phone calls list --participant Ann --start 2026-12-01 --end 2026-12-07

                    If iMCP can't read the call history yet, it opens a window on the Mac to ask for access.

                    Tool: phone_calls_fetch
                    """
            )
            static let uses = [
                ToolUse(
                    "phone_calls_fetch",
                    [
                        "participant": "participant", "start": "start", "end": "end", "call-type": "call_type",
                        "limit": "limit",
                    ]
                )
            ]

            enum CallType: String, CaseIterable, ExpressibleByArgument {
                case incoming, outgoing, missed
            }

            @Option(help: "Part of a person's name or phone number.")
            var participant: String?

            @Option(help: ArgumentHelp("The earliest date or time, in ISO 8601.", valueName: "date"))
            var start: String?

            @Option(help: ArgumentHelp("The latest date, or the time to stop before, in ISO 8601.", valueName: "date"))
            var end: String?

            @Option(help: "Show only calls of this type.")
            var callType: CallType?

            @Option(
                name: [.customShort("L"), .long],
                help: "The most calls to show. The default is 30.",
                transform: PositiveNumber.parse
            )
            var limit: Int?

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call([
                    "participant": participant, "start": start, "end": end, "call-type": callType?.rawValue,
                    "limit": limit,
                ])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                guard let calls = result["itemListElement"]?.elements else {
                    return GenericText.format(result, style: style)
                }
                return ColumnText.format(
                    calls.map { call in
                        let number = call["phoneNumber"]?.scalarText ?? ""
                        return [
                            call["name"]?.scalarText ?? number,
                            call["callType"]?.scalarText ?? "",
                            call["date"]?.scalarText.map { LocalTime.text($0) } ?? "",
                            call["duration"]?.scalarText ?? "",
                            number,
                        ]
                    },
                    style: style
                )
            }

            static let defaultLimit = 30

            static func count(in result: JSONText) -> Int {
                result["itemListElement"]?.elements?.count ?? 0
            }

            static func notes(for result: JSONText) -> [String] {
                ResultNote.empty(result["itemListElement"])
            }
        }
    }

    struct Call: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Start a phone call through your iPhone.",
            discussion: """
                Examples:
                  imcp phone call +15551234567

                This shows a window on the Mac's screen, where you confirm the call before it starts.

                Tool: phone_call
                """
        )
        static let uses = [ToolUse("phone_call", ["number": "phoneNumber"])]

        @Argument(help: "The phone number, without * or #.")
        var number: String

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["number": number])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let description = result["description"]?.scalarText else {
                return GenericText.format(result, style: style)
            }
            return TextStyle.printable(description)
        }
    }
}
