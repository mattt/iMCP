import Foundation

// Decisions for the setup window: which screen comes next and what Back does.
// Kept Foundation-only so every transition is unit tested without AppKit.

/// Why the setup window opened.
enum OnboardingMode: Equatable, Sendable {
    /// The automatic first-run introduction, or Go Through Setup Again on the last step.
    case firstRun
    /// "Set Up iMCP…" from the menu or Settings. Resumes at the first incomplete
    /// step rather than replaying the introduction.
    case finishSetup
}

enum OnboardingStep: String, Equatable, Sendable, CaseIterable {
    case welcome
    /// Which services AI apps can reach.
    case services
    /// Adding iMCP to Claude Desktop and Claude Code.
    case connectApps
    /// Optional: pairing an iPhone or iPad.
    case iPhone
    case done

    /// Steps a person can skip without changing anything.
    var isOptional: Bool { self == .iPhone }
}

/// What is already set up, read from the app's live state when the window opens
/// and again as it changes.
struct OnboardingProgress: Equatable, Sendable {
    var hasServices = false
    var hasConnectedApp = false
    var hasPairedDevice = false

    func isComplete(_ step: OnboardingStep) -> Bool {
        switch step {
        case .welcome, .done: return true
        case .services: return hasServices
        case .connectApps: return hasConnectedApp
        case .iPhone: return hasPairedDevice
        }
    }
}

/// Moves between steps. Back retraces the screens actually shown, so a
/// person who skipped a step never lands on it by going back.
struct OnboardingNavigator: Equatable, Sendable {
    /// The guided screens after the Welcome, in order.
    static let guidedSteps: [OnboardingStep] = [.services, .connectApps, .iPhone, .done]

    let mode: OnboardingMode
    private(set) var step: OnboardingStep
    private(set) var history: [OnboardingStep] = []
    /// Fixed when the window opens, so the page dots do not jump as steps complete.
    private let firstPageStep: OnboardingStep

    /// The dots: every guided step from where the window opened.
    var pageSteps: [OnboardingStep] {
        let start = Self.guidedSteps.firstIndex(of: firstPageStep) ?? 0
        return Array(Self.guidedSteps[start...])
    }

    init(mode: OnboardingMode, progress: OnboardingProgress) {
        self.mode = mode
        let entry = Self.entryStep(mode: mode, progress: progress)
        self.step = entry
        self.firstPageStep = mode == .firstRun ? .services : entry
    }

    /// Where a mode starts. Set Up iMCP resumes at the first incomplete
    /// step, or at Done when everything is set up.
    static func entryStep(mode: OnboardingMode, progress: OnboardingProgress) -> OnboardingStep {
        switch mode {
        case .firstRun:
            return .welcome
        case .finishSetup:
            return guidedSteps.first { !progress.isComplete($0) } ?? .done
        }
    }

    /// The screen after `step` when the person continues or skips.
    static func step(after step: OnboardingStep) -> OnboardingStep {
        switch step {
        case .welcome: return .services
        case .services: return .connectApps
        case .connectApps: return .iPhone
        case .iPhone: return .done
        case .done: return .done
        }
    }

    /// The highlighted dot. The Welcome has its own layout without dots.
    var pageIndex: Int? { pageSteps.firstIndex(of: step) }

    /// Whether Back has somewhere to go. When it does not, the left
    /// button closes the window instead (Not Now).
    var canGoBack: Bool { step != .done && !history.isEmpty }

    /// Continue, or Skip on an optional step.
    mutating func advance() {
        let next = Self.step(after: step)
        guard next != step else { return }
        history.append(step)
        step = next
    }

    /// Jump to a step the flow reaches on its own, such as Done after a
    /// phone pairs.
    mutating func show(_ target: OnboardingStep) {
        guard target != step else { return }
        if target == .done {
            history.removeAll()
        } else {
            history.append(step)
        }
        step = target
    }

    mutating func goBack() {
        guard canGoBack, let previous = history.popLast() else { return }
        step = previous
    }
}

/// How far an app on this Mac is set up, for its row in Connect Apps and the summary on Done.
enum AppConnectionState: Equatable, Sendable {
    /// iMCP hasn't written its settings, and the app hasn't connected.
    case notSetUp
    /// iMCP wrote its settings, but the app hasn't connected yet.
    case setUp
    /// A client that matches the app has connected.
    case connected

    init(isConfigured: Bool, hasConnected: Bool) {
        if hasConnected {
            self = .connected
        } else {
            self = isConfigured ? .setUp : .notSetUp
        }
    }

    /// The app on this Mac that a connected client's reported name belongs to, or nil for any other client.
    ///
    /// Clients reach iMCP here only through `imcp-server` on this Mac.
    /// A client that reports a generic Claude name matches Claude Web in ``KnownClient``,
    /// but Claude Web can't connect without remote access, so that name means Claude Desktop.
    static func app(reportedName name: String) -> KnownClient? {
        switch KnownClient.match(name: name) {
        case .claudeCode?: .claudeCode
        case .claudeDesktop?, .claudeAI?: .claudeDesktop
        default: nil
        }
    }

    /// Whether any of `names`, which connected clients reported, belongs to `app`.
    static func hasConnected(_ app: KnownClient, names: [String]) -> Bool {
        names.contains { Self.app(reportedName: $0) == app }
    }
}

/// What the Done step suggests trying, chosen from the services that are on.
enum OnboardingSuggestions {
    /// A request that several services answer together.
    struct Example: Equatable, Sendable {
        let prompt: String
        let detail: String
        /// The names of the services that the example needs, as ``ServiceConfig/name`` gives them.
        let services: Set<String>
    }

    /// The examples from #316's "What's possible" step.
    static let examples: [Example] = [
        Example(
            prompt: "What’s on my calendar tomorrow, and when do I need to leave?",
            detail:
                "Calendar gives the events, Location and Maps give the travel time, and Weather gives the conditions.",
            services: ["Calendar", "Location", "Maps", "Weather"]
        ),
        Example(
            prompt: "Find Maya's number and open an email draft about Friday.",
            detail: "Contacts finds the person, Calendar checks Friday, and Mail opens the draft for you to send.",
            services: ["Contacts", "Calendar", "Mail"]
        ),
        Example(
            prompt: "Summarize what I missed this morning.",
            detail: "Mail, Messages, Reminders, and Notes each hold part of the morning, and the app joins them.",
            services: ["Mail", "Messages", "Reminders", "Notes"]
        ),
    ]

    /// #316's test prompt, which asks about the weather only when the Weather service is on.
    static func samplePrompt(includesWeather: Bool) -> String {
        includesWeather ? "Where am I right now, and what's the weather there?" : "Where am I right now?"
    }

    /// The prompt to try first: #316's prompt when Location is on,
    /// otherwise one for the first of Calendar, Reminders, and Maps that is on, or nil.
    static func prompt(servicesOn: Set<String>) -> String? {
        if servicesOn.contains("Location") {
            return samplePrompt(includesWeather: servicesOn.contains("Weather"))
        }
        if servicesOn.contains("Calendar") { return "What's on my calendar today?" }
        if servicesOn.contains("Reminders") { return "Which of my reminders are due this week?" }
        if servicesOn.contains("Maps") { return "How long does it take to drive from Boston to New York?" }
        return nil
    }

    /// The examples whose services are all on.
    static func examples(servicesOn: Set<String>) -> [Example] {
        examples.filter { $0.services.isSubset(of: servicesOn) }
    }
}
