import ArgumentParser
import Foundation
import Security

/// The exit codes of `imcp`, apart from 0 for success and 64 for a usage error.
///
/// An interrupt ends the command by its signal, which a shell reports as 130.
enum CommandExitCode: Int32 {
    /// A failure, including a tool error.
    case failure = 1
    /// The person said no to the command's own question or to a login, or closed the photo picker.
    ///
    /// A person who declines in one of iMCP's windows causes a tool error, which is a ``failure``.
    case cancelled = 2
    /// iMCP isn't running, its server is off, or the app failed the signature check.
    case unavailable = 3
    /// The command-line client isn't approved.
    case notApproved = 4
    /// The service is off, the tool is turned off, or the service's writes are off.
    case turnedOff = 5
}

/// An error with the message that the person reads and the code that `imcp` exits with.
struct CommandFailure: Error, Equatable {
    var code: CommandExitCode
    var message: String

    static let notApproved = CommandFailure(
        code: .notApproved,
        message: "iMCP hasn't approved the command-line client. Run \"imcp auth login\"."
    )

    static let environmentCredentialNotApproved = CommandFailure(
        code: .notApproved,
        message: """
            iMCP doesn't trust the credential in \(LocalSocketHello.credentialEnvironmentVariable). \
            Unset the variable and run "imcp auth login", or set a trusted client's credential.
            """
    )

    static let notRunning = CommandFailure(
        code: .unavailable,
        message: "Couldn't connect to iMCP. Open iMCP and check that its server is turned on."
    )

    /// An app from before an update that is still running closes the connection of a newer `imcp`.
    static let closedConnection = CommandFailure(
        code: .unavailable,
        message: """
            iMCP closed the connection without an answer. Check that its server is on and that it's up to date. \
            If you just updated iMCP, quit it and open it again.
            """
    )

    static func untrustedApp(_ error: any Error) -> CommandFailure {
        CommandFailure(code: .unavailable, message: "\(error).")
    }

    /// The check of the app's signature needs the files that the app was opened from.
    static let replacedApp = CommandFailure(
        code: .unavailable,
        message: "iMCP was updated or moved while it was open. Quit iMCP and open it again."
    )

    /// Returns the failure for an error from ``LocalSocket/connect(toFirstOf:requiring:acceptTimeout:)``.
    ///
    /// The app closes a connection at once while its server is off,
    /// which can happen while `imcp` checks that the app holds the socket.
    /// That error is a `LocalSocket.Error`, so it reads as "not running" and not as a failed check.
    init(connecting error: any Error) {
        guard let peer = error as? CodeRequirement.UntrustedPeer else {
            self = .notRunning
            return
        }
        switch peer.underlying as? CodeRequirement.Error {
        case .rejected(let status) where Self.changedOnDisk.contains(status),
            .noSuchCode(let status) where Self.changedOnDisk.contains(status):
            self = .replacedApp
        default:
            self = .untrustedApp(peer)
        }
    }

    /// The statuses of a signature check for a process whose files on disk changed or are gone.
    private static let changedOnDisk: Set<OSStatus> = [
        errSecCSStaticCodeChanged,
        // Security reports a POSIX error as an offset from `errSecErrnoBase`, which is 100000.
        100_000 + ENOENT,
    ]

    init(code: CommandExitCode, message: String) {
        self.code = code
        self.message = message
    }
}

extension ParsableArguments {
    /// Runs `body`, prints a ``CommandFailure`` to standard error, and exits with its code.
    ///
    /// Any other error goes to the parser, which reports a `ValidationError` as a usage error.
    func reportingFailures(_ body: (CommandEnvironment) throws -> Void) throws {
        let environment = CommandEnvironment.current
        do {
            try body(environment)
        } catch let failure as CommandFailure {
            environment.printMessage("imcp: \(failure.message)")
            throw ExitCode(failure.code.rawValue)
        }
    }
}
