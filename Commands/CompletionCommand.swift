import ArgumentParser

/// `imcp completion`: a completion script for a shell.
struct CompletionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "completion",
        abstract: "Print a completion script for your shell.",
        discussion: """
            Examples:
              imcp completion zsh > ~/.zfunc/_imcp
              imcp completion bash > ~/.local/share/bash-completion/completions/imcp
              imcp completion fish > ~/.config/fish/completions/imcp.fish
            """
    )

    enum Shell: String, ExpressibleByArgument, CaseIterable {
        case bash, zsh, fish

        var completionShell: CompletionShell {
            switch self {
            case .bash: .bash
            case .zsh: .zsh
            case .fish: .fish
            }
        }
    }

    @Argument(help: "The shell: bash, zsh, or fish.")
    var shell: Shell

    func run() throws {
        try reportingFailures { environment in
            try environment.printLine(Root.completionScript(for: shell.completionShell))
        }
    }
}
