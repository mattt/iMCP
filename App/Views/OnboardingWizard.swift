import SwiftUI

// MARK: - Layout scale

/// One spacing scale for every screen, so gaps read as related or separate
/// at a glance: 4 inside a label pair, 8 between a title and its line, 16
/// between items, 24 between groups.
enum OnboardingSpacing {
    static let tight: CGFloat = 4
    static let small: CGFloat = 8
    static let medium: CGFloat = 16
    static let large: CGFloat = 24
    static let gutter: CGFloat = 40
    /// The readable column for body text and cards.
    static let column: CGFloat = 420
}

// MARK: - Window content

/// The setup window: the first-run Welcome, the guided steps that follow it, and Set Up iMCP,
/// which resumes at the first step that is not done.
/// Every step has the same size, with its content at the top and the button row at the bottom.
struct OnboardingView: View {
    /// The size of every step, under the window's transparent title bar.
    ///
    /// The height comes from the tallest step at the default text size, the Services step,
    /// whose content was about 564 points tall when the window fitted each step.
    /// Content that is taller, at accessibility text sizes or with a service warning open, scrolls above the button row.
    static let width: CGFloat = 540
    static let height: CGFloat = 568

    @ObservedObject var model: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                screen
                    .padding(.horizontal, OnboardingSpacing.gutter)
                    .padding(.top, OnboardingSpacing.small)
                    .padding(.bottom, OnboardingSpacing.large)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .frame(width: Self.width, height: Self.height)
        .background(.background)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: model.step)
    }

    @ViewBuilder
    private var screen: some View {
        Group {
            switch model.step {
            case .welcome: WelcomeScreen(model: model)
            case .services: ServicesScreen(model: model, serverController: model.serverController)
            case .connectApps: ConnectAppsScreen(model: model, serverController: model.serverController)
            case .iPhone: IPhoneScreen(model: model)
            case .done: DoneScreen(model: model, serverController: model.serverController)
            }
        }
        .id(model.step)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
    }

    // MARK: Footer

    private var footer: some View {
        OnboardingGlassGroup(spacing: 8) {
            ZStack {
                PageDots(count: model.navigator.pageSteps.count, index: model.navigator.pageIndex)
                HStack(spacing: 8) {
                    leadingButton
                    Spacer(minLength: 12)
                    trailingButton
                }
            }
        }
        .padding(.horizontal, OnboardingSpacing.large)
        .frame(height: 76)
    }

    @ViewBuilder
    private var leadingButton: some View {
        if model.step == .done {
            Button("Open Settings") { model.openSettingsTapped() }
                .onboardingSecondary()
                .accessibilityIdentifier("onboarding.openSettings")
        } else {
            Button(model.navigator.canGoBack ? "Back" : "Not Now") { model.backTapped() }
                .onboardingSecondary()
                .keyboardShortcut(model.navigator.canGoBack ? nil : .cancelAction)
                .accessibilityIdentifier("onboarding.back")
        }
    }

    @ViewBuilder
    private var trailingButton: some View {
        switch model.step {
        case .welcome:
            Button("Set Up iMCP") { model.continueTapped() }
                .onboardingPrimary()
                .accessibilityIdentifier("onboarding.continue")
        case .done:
            Button("Done") { model.closeTapped() }
                .onboardingPrimary()
                .accessibilityIdentifier("onboarding.done")
        case .services:
            Button("Continue") { model.continueTapped() }
                .onboardingPrimary()
                .accessibilityIdentifier("onboarding.continue")
        case .connectApps, .iPhone:
            if model.progress.isComplete(model.step) {
                Button("Continue") { model.continueTapped() }
                    .onboardingPrimary()
                    .accessibilityIdentifier("onboarding.continue")
            } else {
                Button("Skip") { model.continueTapped() }
                    .onboardingSecondary()
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("onboarding.skip")
            }
        }
    }
}

// MARK: - Buttons

extension View {
    /// The screen's one primary action: prominent Liquid Glass on macOS 26,
    /// the bordered prominent style before it.
    @ViewBuilder
    func onboardingPrimary(isDefault: Bool = true) -> some View {
        let base = self.controlSize(.large).keyboardShortcut(isDefault ? .defaultAction : nil)
        if #available(macOS 26, *) {
            base.buttonStyle(.glassProminent)
        } else {
            base.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    func onboardingSecondary() -> some View {
        let base = self.controlSize(.large)
        if #available(macOS 26, *) {
            base.buttonStyle(.glass)
        } else {
            base.buttonStyle(.bordered)
        }
    }
}

struct PageDots: View {
    let count: Int
    let index: Int?

    var body: some View {
        if count > 0, let index {
            HStack(spacing: 7) {
                ForEach(0 ..< count, id: \.self) { dot in
                    Circle()
                        .fill(dot == index ? Color.primary : Color.secondary.opacity(dot < index ? 0.7 : 0.35))
                        .frame(width: 7, height: 7)
                        .scaleEffect(dot == index ? 1.15 : 1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(index + 1) of \(count)")
        }
    }
}

// MARK: - Screens

struct ScreenTitle: View {
    let title: String
    var subtitle: String?
    var large = false

    var body: some View {
        VStack(alignment: .leading, spacing: OnboardingSpacing.small) {
            Text(title)
                .font(large ? .largeTitle : .title)
                .fontWeight(.bold)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: OnboardingSpacing.column, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Caption: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: OnboardingSpacing.column, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LargeAppIcon: View {
    var size: CGFloat = 80

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct WelcomeBenefitRow: View {
    let benefit: OnboardingCopy.Benefit

    var body: some View {
        HStack(alignment: .top, spacing: OnboardingSpacing.medium) {
            Image(systemName: benefit.symbol)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OnboardingSpacing.tight) {
                Text(benefit.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(benefit.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
