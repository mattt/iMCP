import AppKit
import SwiftUI

/// Drives the setup window: the current step, what is already done, and the live
/// state of the optional steps. The step order and Back logic are `OnboardingNavigator`.
@MainActor
final class OnboardingModel: ObservableObject {
    struct Actions {
        var close: () -> Void = {}
        var openSettings: () -> Void = {}
    }

    let serverController: ServerController
    let isEnabled: Binding<Bool>
    var actions = Actions()

    @Published private(set) var navigator: OnboardingNavigator
    @Published private(set) var pairedDevices: [MobileDevice] = []
    @Published private(set) var connectedDevice: MobileDevice?
    @Published private(set) var pairingCode: MobilePairingCode?
    @Published private(set) var pairingExpires: Date?
    @Published private(set) var pairingError: String?
    /// Re-read after Claude Desktop or Claude Code is set up.
    @Published private(set) var appsRevision = 0

    private var pairedAtStart: Set<String> = []
    private var pollTask: Task<Void, Never>?

    var mode: OnboardingMode { navigator.mode }
    var step: OnboardingStep { navigator.step }

    init(mode: OnboardingMode, serverController: ServerController, isEnabled: Binding<Bool>) {
        self.serverController = serverController
        self.isEnabled = isEnabled
        self.navigator = OnboardingNavigator(mode: mode, progress: OnboardingProgress())
        reset(mode: mode)
    }

    /// Starts over in `mode`, reading what is already set up.
    func reset(mode: OnboardingMode) {
        navigator = OnboardingNavigator(mode: mode, progress: progress)
        Task { await refreshDevices() }
        updatePolling()
    }

    // MARK: What is set up

    var servicesOn: [ServiceConfig] {
        serverController.computedServiceConfigs.filter { $0.binding.wrappedValue }
    }

    var progress: OnboardingProgress {
        OnboardingProgress(
            hasServices: serverController.computedServiceConfigs.contains {
                $0.name != "Maps" && $0.name != "Utilities" && $0.binding.wrappedValue
            },
            hasConnectedApp: ClaudeDesktop.isConfigured || ClaudeCode.isConfigured,
            hasPairedDevice: !pairedDevices.isEmpty
        )
    }

    /// The public address that apps in the cloud connect to, or `nil` if there is none.
    /// iMCP has no remote access, so this is always `nil`,
    /// and Connect Apps hides the apps that need a public address.
    var publicURL: String? { nil }

    /// The recommended services: everything except Home, which asks for more than a
    /// permission and stays off until the person turns it on.
    var recommendedConfigs: [ServiceConfig] {
        serverController.computedServiceConfigs.filter { !($0.service is HomeService) }
    }

    var recommendedAreOn: Bool {
        isEnabled.wrappedValue && recommendedConfigs.allSatisfy { $0.binding.wrappedValue }
    }

    // MARK: Navigation

    func continueTapped() {
        navigator.advance()
        updatePolling()
    }

    func backTapped() {
        if navigator.canGoBack {
            navigator.goBack()
            updatePolling()
        } else {
            actions.close()
        }
    }

    /// Shows `step` directly. Debug screenshots use it.
    func jump(to step: OnboardingStep) {
        navigator.show(step)
        updatePolling()
    }

    func closeTapped() { actions.close() }

    func openSettingsTapped() {
        actions.close()
        actions.openSettings()
    }

    // MARK: Services

    func turnOnRecommended() {
        isEnabled.wrappedValue = true
        for config in recommendedConfigs where !config.binding.wrappedValue {
            serverController.setService(config, enabled: true)
        }
    }

    // MARK: Connect apps

    /// The state of Claude Desktop's row in Connect Apps.
    var claudeDesktopState: AppConnectionState {
        connectionState(of: .claudeDesktop, isConfigured: ClaudeDesktop.isConfigured)
    }

    /// The state of Claude Code's row in Connect Apps.
    var claudeCodeState: AppConnectionState { connectionState(of: .claudeCode, isConfigured: ClaudeCode.isConfigured) }

    private func connectionState(of app: KnownClient, isConfigured: Bool) -> AppConnectionState {
        AppConnectionState(
            isConfigured: isConfigured,
            hasConnected: AppConnectionState.hasConnected(app, names: serverController.connectedClientNames)
        )
    }

    func setUpClaudeDesktop() {
        ClaudeDesktop.showConfigurationPanel()
        appsRevision += 1
    }

    func setUpClaudeCode() {
        ClaudeCode.showConfigurationPanel()
        appsRevision += 1
    }

    /// Turns a service on or off, and turns the server on with the first service.
    func setService(_ config: ServiceConfig, enabled: Bool) {
        if enabled { isEnabled.wrappedValue = true }
        serverController.setService(config, enabled: enabled)
    }

    // MARK: iPhone and iPad

    func beginPairing() {
        Task {
            do {
                pairingCode = try await MobileService.shared.beginPairing()
                pairingExpires = Date().addingTimeInterval(MobileService.pairingLifetime)
                pairingError = nil
            } catch {
                pairingError = error.localizedDescription
            }
        }
    }

    private func refreshDevices() async {
        let devices = await MobileService.shared.devices
        pairedDevices = devices
        connectedDevice = await MobileService.shared.connectedDevice
    }

    /// While the iPhone step is showing, watch for a phone to pair and move on by itself when one does.
    private func updatePolling() {
        pollTask?.cancel()
        pollTask = nil
        guard step == .iPhone else { return }
        pairedAtStart = Set(pairedDevices.map(\.id))
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                await self.refreshDevices()
                if self.step == .iPhone, !Set(self.pairedDevices.map(\.id)).subtracting(self.pairedAtStart).isEmpty {
                    self.navigator.show(.done)
                    self.pollTask = nil
                    return
                }
            }
        }
    }

    func windowWillClose() {
        pollTask?.cancel()
        pollTask = nil
    }
}
