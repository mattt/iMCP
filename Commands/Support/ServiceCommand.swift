import ArgumentParser

/// The command for one of iMCP's services, whose subcommands call the service's tools.
protocol ServiceCommand: ParsableCommand {
    /// The service's name in iMCP's Settings.
    /// The command's name is the same in lowercase, with hyphens.
    static var serviceName: String { get }
}

/// The commands that call tools, found through the subcommands of ``Root``.
enum CommandTable {
    /// A command and the words that a person types to run it, without `imcp`.
    struct Entry {
        var path: [String]
        var command: any ToolCommand.Type
    }

    static func entries(in root: any ParsableCommand.Type = Root.self, path: [String] = []) -> [Entry] {
        root.configuration.subcommands.flatMap { command -> [Entry] in
            let path = path + [command._commandName]
            let nested = entries(in: command, path: path)
            guard let command = command as? any ToolCommand.Type else { return nested }
            return [Entry(path: path, command: command)] + nested
        }
    }

    /// A service, the word for it on the command line, and its tools.
    struct Service: Equatable {
        var id: String
        var name: String
        var tools: [String]
    }

    /// The services that have commands, in order of name.
    static var services: [Service] {
        Root.configuration.subcommands.compactMap { command -> Service? in
            guard let command = command as? any ServiceCommand.Type else { return nil }
            let tools = entries(in: command).flatMap { $0.command.uses.map(\.tool) }
            return Service(id: command._commandName, name: command.serviceName, tools: Set(tools).sorted())
        }
        .sorted { $0.name < $1.name }
    }
}
