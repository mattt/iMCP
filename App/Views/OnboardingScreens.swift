import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - Copy

enum OnboardingCopy {
    struct Benefit {
        let symbol: String
        let title: String
        let detail: String
    }

    static let welcomeTitle = "Let your AI apps use your Mac"
    static let welcomeLine = "iMCP gives Claude and other AI apps access to the parts of your Mac that you choose."
    static let welcomeBenefits = [
        Benefit(
            symbol: "lock.shield",
            title: "Your data stays on this Mac",
            detail: "iMCP runs here and shares only what an app you approve asks for."
        ),
        Benefit(
            symbol: "switch.2",
            title: "You choose each service",
            detail: "You pick the services AI apps can use, and macOS asks permission as each one turns on."
        ),
        Benefit(
            symbol: "app.connected.to.app.below.fill",
            title: "Works with Claude and other apps",
            detail: "Any app on this Mac that supports MCP can connect."
        ),
    ]
}

// MARK: - Welcome

/// The Welcome: icon, title, one line, three benefit rows, then the setup button and Not Now.
struct WelcomeScreen: View {
    @ObservedObject var model: OnboardingModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: OnboardingSpacing.large) {
            welcomeContent
                .padding(.horizontal, OnboardingSpacing.gutter)
                .padding(.top, OnboardingSpacing.medium)
                .frame(maxWidth: .infinity)
            actionArea
        }
    }

    private var welcomeContent: some View {
        VStack(spacing: OnboardingSpacing.large) {
            VStack(spacing: 12) {
                LargeAppIcon()
                Text(OnboardingCopy.welcomeTitle)
                    .font(.largeTitle)
                    .fontWeight(.bold)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(OnboardingCopy.welcomeLine)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 20) {
                ForEach(OnboardingCopy.welcomeBenefits, id: \.title) { benefit in
                    WelcomeBenefitRow(benefit: benefit)
                }
            }
            .frame(maxWidth: 400)
        }
    }

    private var actionArea: some View {
        VStack(spacing: 14) {
            Text("macOS asks for permission when a service turns on.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)

            OnboardingGlassGroup(spacing: 12) {
                Button {
                    model.continueTapped()
                } label: {
                    Text("Set Up iMCP")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                }
                .onboardingPrimary()
                .accessibilityIdentifier("onboarding.continue")
            }
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 240)

            Button("Not Now") { model.closeTapped() }
                .buttonStyle(.link)
                .font(.callout)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("onboarding.notNow")
        }
        .padding(.horizontal, OnboardingSpacing.gutter)
        .padding(.top, OnboardingSpacing.small)
        .padding(.bottom, OnboardingSpacing.large)
    }
}

// MARK: - Services

struct ServicesScreen: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var serverController: ServerController
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The service whose warning shows its details, as in the menu.
    @State private var expandedWarning: String?

    var body: some View {
        let configs = serverController.computedServiceConfigs
        let half = (configs.count + 1) / 2

        VStack(spacing: OnboardingSpacing.large) {
            ScreenTitle(
                title: "Choose what AI apps can reach",
                subtitle: "Turn on the services you want AI apps to use."
            )

            OnboardingGlassGroup(spacing: 12) {
                Button {
                    model.turnOnRecommended()
                } label: {
                    Text(model.recommendedAreOn ? "Recommended Services Are On" : "Turn On Recommended")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                }
                .onboardingPrimary(isDefault: false)
                .disabled(model.recommendedAreOn)
                .accessibilityIdentifier("onboarding.turnOnRecommended")
            }
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 240)

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    column(configs)
                } else {
                    HStack(alignment: .top, spacing: OnboardingSpacing.large) {
                        column(Array(configs[..<half]))
                        column(Array(configs[half...]))
                    }
                }
            }
            .padding(.horizontal, OnboardingSpacing.medium)
            .frame(maxWidth: .infinity)

            Caption("macOS asks for permission when each service turns on. Home stays off until you turn it on.")
        }
    }

    private func column(_ configs: [ServiceConfig]) -> some View {
        VStack(spacing: 10) {
            ForEach(configs) { config in
                let error = serverController.activationErrors[config.id]
                VStack(alignment: .leading, spacing: OnboardingSpacing.small) {
                    HStack(spacing: 8) {
                        HStack(spacing: 8) {
                            ServiceIcon(config: config, isOn: config.binding.wrappedValue, size: 22)
                            Text(config.name)
                                .font(.callout)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            Toggle(
                                config.name,
                                isOn: Binding(
                                    get: { config.binding.wrappedValue },
                                    set: {
                                        expandedWarning = nil
                                        model.setService(config, enabled: $0)
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityIdentifier("onboarding.service.\(config.id)")
                        }
                        .accessibilityElement(children: .combine)

                        if error != nil {
                            let isExpanded = expandedWarning == config.id
                            Button {
                                expandedWarning = isExpanded ? nil : config.id
                            } label: {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(config.name) needs attention")
                            .accessibilityValue(isExpanded ? "Details shown" : "Details hidden")
                            .help(isExpanded ? "Hide details" : "Show details")
                            .accessibilityIdentifier("onboarding.service.\(config.id).warning")
                        }
                    }

                    if let error, expandedWarning == config.id {
                        ServiceActivationWarning(
                            serviceName: config.name,
                            error: error,
                            retry: "turn \(config.name) on again"
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Connect apps

struct ConnectAppsScreen: View {
    @ObservedObject var model: OnboardingModel
    /// Observed so that a row shows Connected as soon as its app connects.
    @ObservedObject var serverController: ServerController

    private static let logoSize: CGFloat = 32

    /// The agents that connect over a public address, with how each adds a connector.
    private static let cloudAgents: [(id: String, name: String, logo: String, steps: (String) -> String)] = [
        (
            "claudeWeb", "Claude Web", "ConnectorClaude",
            { _ in "At claude.ai, open Settings, then Connectors, add a custom connector and paste the URL." }
        ),
        (
            "claudeDuet", "Claude Duet", "ConnectorClaudeDuet",
            { _ in "Add a custom MCP connector, paste the URL, then approve once in iMCP." }
        ),
        (
            "muse", "Muse", "ConnectorMuse",
            { _ in "Add an MCP server with the URL. It signs in with OAuth 2.1." }
        ),
        (
            "gemini", "Gemini", "ConnectorGemini",
            { _ in "Add a custom MCP connector, paste the URL, then approve once in iMCP." }
        ),
    ]

    var body: some View {
        // Read again after a setup panel closes.
        let _ = model.appsRevision
        let publicURL = model.publicURL

        VStack(spacing: OnboardingSpacing.large) {
            ScreenTitle(
                title: "Connect your AI agent",
                subtitle: publicURL == nil
                    ? "Add iMCP to Claude on this Mac."
                    : "Add iMCP to Claude on this Mac, or copy your connector URL for Claude Web, Claude Duet, Muse and Gemini."
            )

            VStack(spacing: 0) {
                appRow(
                    logo: "ConnectorClaude",
                    name: "Claude Desktop",
                    detail: nil,
                    state: model.claudeDesktopState,
                    id: "claudeDesktop",
                    buttonTitle: ClaudeDesktop.isConfigured ? "Set Up Again…" : "Set Up…",
                    action: model.setUpClaudeDesktop
                )
                Divider().padding(.horizontal, OnboardingSpacing.medium)
                appRow(
                    logo: "ConnectorClaudeCode",
                    name: "Claude Code",
                    detail: nil,
                    state: model.claudeCodeState,
                    id: "claudeCode",
                    buttonTitle: ClaudeCode.isConfigured ? "Set Up Again…" : "Set Up…",
                    action: model.setUpClaudeCode
                )
                // The apps in the cloud need a public address, so their rows show only when there is one.
                if let publicURL {
                    ForEach(Self.cloudAgents, id: \.id) { agent in
                        Divider().padding(.horizontal, OnboardingSpacing.medium)
                        appRow(
                            logo: agent.logo,
                            name: agent.name,
                            detail: agent.steps(publicURL),
                            state: nil,
                            id: agent.id,
                            buttonTitle: "Copy URL",
                            action: { copyForOnboarding(publicURL) }
                        )
                    }
                }
            }
            .frame(maxWidth: OnboardingSpacing.column)

            Caption("The first time an app connects, iMCP asks whether to allow it.")
        }
    }

    /// `state` is nil for an agent that connects from its own side, so there is nothing to check here.
    private func appRow(
        symbol: String? = nil,
        logo: String? = nil,
        name: String,
        detail: String?,
        state: AppConnectionState?,
        id: String,
        buttonTitle: String,
        action: @escaping () -> Void,
        isEnabled: Bool = true
    ) -> some View {
        HStack(spacing: OnboardingSpacing.medium) {
            Group {
                if let logo {
                    Image(logo)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: Self.logoSize, height: Self.logoSize)
                        // The App Store artwork is a full square. Apple's app icon shape has a corner
                        // radius of 22.37 percent of its width, with continuous corners.
                        .clipShape(RoundedRectangle(cornerRadius: Self.logoSize * 0.2237, style: .continuous))
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: 32, height: 32)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OnboardingSpacing.tight) {
                Text(name).font(.headline)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } else if state == .connected {
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                } else if state == .setUp {
                    // Set up but not connected yet, so it stays quieter than Connected.
                    Label("Set up", systemImage: "checkmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Not set up")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(buttonTitle, action: action)
                .onboardingSecondary()
                .disabled(!isEnabled)
                .accessibilityIdentifier("onboarding.setUp.\(id)")
        }
        .padding(OnboardingSpacing.medium)
    }
}

// MARK: - iPhone and iPad

struct IPhoneScreen: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: OnboardingSpacing.large) {
            ScreenTitle(
                title: "Pair your iPhone or iPad",
                subtitle: "The iMCP app shares Health and Alarms from your iPhone or iPad with AI apps on this Mac."
            )

            VStack(spacing: OnboardingSpacing.medium) {
                if let code = model.pairingCode, let expires = model.pairingExpires {
                    if let qr = Self.qrImage(code.url.absoluteString) {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 180)
                            .accessibilityLabel("Pairing code")
                    }
                    Text(
                        "Scan this in the iMCP app. It expires at \(expires.formatted(date: .omitted, time: .shortened))."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    Button("Copy Pairing Link") { copyForOnboarding(code.url.absoluteString) }
                        .onboardingSecondary()
                } else {
                    ForEach(model.pairedDevices) { device in
                        Label(
                            device.name + (model.connectedDevice?.id == device.id ? ", connected" : ", paired"),
                            systemImage: "iphone"
                        )
                        .font(.headline)
                    }
                    Button(model.pairedDevices.isEmpty ? "Show Pairing Code" : "Pair Another Device") {
                        model.beginPairing()
                    }
                    .onboardingSecondary()
                    .accessibilityIdentifier("onboarding.pair")
                }
                if let error = model.pairingError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(OnboardingSpacing.medium)
            .frame(maxWidth: OnboardingSpacing.column)

            Caption("This step moves on by itself when a device pairs. Skip it if you do not use an iPhone.")
        }
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 7, y: 7)),
            let cgImage = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}

// MARK: - Done

struct DoneScreen: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var serverController: ServerController

    var body: some View {
        let progress = model.progress
        let servicesOn = Set(model.servicesOn.map(\.name))
        let prompt = OnboardingSuggestions.prompt(servicesOn: servicesOn)
        let examples = OnboardingSuggestions.examples(servicesOn: servicesOn)
        let hasSuggestions = prompt != nil || !examples.isEmpty
        // With something to try, the screen leaves out the large check mark and uses tighter gaps,
        // so that it stays about as tall as the other steps instead of scrolling.
        VStack(spacing: hasSuggestions ? OnboardingSpacing.medium : OnboardingSpacing.large) {
            if !hasSuggestions {
                DrawnStatusMark(kind: .success)
            }
            ScreenTitle(
                title: "iMCP is ready",
                subtitle: "Your AI apps can use what you turned on. iMCP lives in the menu bar.",
                large: true
            )

            VStack(alignment: .leading, spacing: OnboardingSpacing.small) {
                summaryRow(
                    "\(model.servicesOn.count) \(model.servicesOn.count == 1 ? "service is" : "services are") on",
                    isDone: !model.servicesOn.isEmpty
                )
                summaryRow(appsSummary, isDone: progress.hasConnectedApp || !connectedApps.isEmpty)
                summaryRow(
                    progress.hasPairedDevice ? "iPhone or iPad paired" : "No iPhone or iPad paired",
                    isDone: progress.hasPairedDevice
                )
            }
            .padding(.horizontal, OnboardingSpacing.medium)
            .frame(maxWidth: OnboardingSpacing.column, alignment: .leading)

            if hasSuggestions {
                suggestions(prompt: prompt, examples: examples)
            }

            Button("Go Through Setup Again") { model.reset(mode: .firstRun) }
                .buttonStyle(.link)
                .font(.callout)
                .accessibilityIdentifier("onboarding.restart")
        }
    }

    /// A prompt to try in an AI app, with a button that copies it,
    /// then the examples of what the services that are on can do together.
    private func suggestions(prompt: String?, examples: [OnboardingSuggestions.Example]) -> some View {
        VStack(alignment: .leading, spacing: OnboardingSpacing.small) {
            if let prompt {
                HStack(alignment: .center, spacing: OnboardingSpacing.small) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Try asking your AI app")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(prompt)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Copy Prompt") { copyForOnboarding(prompt) }
                        .controlSize(.small)
                        .accessibilityIdentifier("onboarding.copyPrompt")
                }
            }
            ForEach(examples, id: \.prompt) { example in
                VStack(alignment: .leading, spacing: 2) {
                    Text(example.prompt)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(example.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: OnboardingSpacing.column)
    }

    /// The apps on this Mac that have connected, in the order Connect Apps lists them.
    private var connectedApps: [String] {
        [("Claude Desktop", model.claudeDesktopState), ("Claude Code", model.claudeCodeState)]
            .filter { $0.1 == .connected }
            .map(\.0)
    }

    /// Whether an app has connected, or is only set up.
    private var appsSummary: String {
        switch connectedApps.count {
        case 0:
            model.progress.hasConnectedApp
                ? "Claude is set up on this Mac but hasn't connected yet" : "No AI app is set up yet"
        case 1: "\(connectedApps[0]) is connected"
        default: "\(connectedApps.joined(separator: " and ")) are connected"
        }
    }

    private func summaryRow(_ text: String, isDone: Bool) -> some View {
        Label {
            Text(text).font(.subheadline)
        } icon: {
            Image(systemName: isDone ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(isDone ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
        }
        .accessibilityElement(children: .combine)
    }
}

func copyForOnboarding(_ string: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(string, forType: .string)
    _ = NSSound.play(.pop)
}
