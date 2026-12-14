import AppKit
import SwiftUI

// MARK: - Shared surfaces

enum OnboardingMetrics {
    static let cardCornerRadius: CGFloat = 14
    static let largeCardCornerRadius: CGFloat = 16
}

/// The project's card surface: Liquid Glass on macOS 26, the regular
/// material before it. Matches the Dashboard's cards.
struct OnboardingCardBackground: ViewModifier {
    var cornerRadius: CGFloat = OnboardingMetrics.largeCardCornerRadius

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
    }
}

/// Groups glass shapes so they render together on macOS 26; a plain
/// container before it.
struct OnboardingGlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - Done step

/// A filled circle whose check mark draws itself, or an X for a failure.
struct DrawnStatusMark: View {
    enum Kind {
        case success
        case attention
        case failure
    }

    let kind: Kind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0

    var body: some View {
        ZStack {
            Circle().fill(fill)
            mark
                .trim(from: 0, to: progress)
                .stroke(.white, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 84, height: 84)
        .accessibilityHidden(true)
        .onAppear {
            if reduceMotion {
                progress = 1
            } else {
                withAnimation(.easeOut(duration: 0.52).delay(0.16)) { progress = 1 }
            }
        }
    }

    private var fill: Color {
        switch kind {
        case .success: return .green
        case .attention: return .orange
        case .failure: return .red
        }
    }

    private var mark: Path {
        var path = Path()
        switch kind {
        case .success, .attention:
            path.move(to: CGPoint(x: 25, y: 43))
            path.addLine(to: CGPoint(x: 37, y: 55))
            path.addLine(to: CGPoint(x: 60, y: 29))
        case .failure:
            path.move(to: CGPoint(x: 29, y: 29))
            path.addLine(to: CGPoint(x: 55, y: 55))
            path.move(to: CGPoint(x: 55, y: 29))
            path.addLine(to: CGPoint(x: 29, y: 55))
        }
        return path
    }
}

// MARK: - Welcome hero

extension EnvironmentValues {
    /// Whether the Welcome hero shows its final arrangement without motion, as the snapshot run needs.
    @Entry var onboardingHeroIsStill = false
}

/// The Welcome screen's hero: the iMCP logo, with the service icons on two arcs above the wordmark.
///
/// The arrangement is the README hero's, from ``OnboardingHeroLayout``, scaled to fit the hero's height.
/// When it appears, the wordmark fades in over 0.4 seconds,
/// and each icon springs from the wordmark to its place in 0.7 seconds,
/// 0.04 seconds after the one to its left.
/// Then each icon drifts up and down by at most 3 points on an 8-second wave, a little behind its neighbor.
/// With Reduce Motion on, it shows the final arrangement and nothing moves.
/// The drift pauses while the window isn't visible.
struct OnboardingHero: View {
    let configs: [ServiceConfig]

    static let height: CGFloat = 150
    private static let arrival: Double = 0.7
    private static let stagger: Double = 0.04
    private static let driftHeight: CGFloat = 3
    private static let driftPeriod: Double = 8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onboardingHeroIsStill) private var isStillForSnapshot
    @State private var hasArrived = false
    /// When the drift began, after the last icon arrived. Nil until then.
    @State private var driftStart: Date?
    @State private var isWindowVisible = true

    /// The logo's icons that have a service here, in the logo's order, each with its config.
    private var placedIcons: [(config: ServiceConfig, center: CGPoint)] {
        OnboardingHeroLayout.icons.compactMap { icon in
            configs.first { $0.name == icon.name }.map { ($0, icon.center) }
        }
    }

    var body: some View {
        let isStill = reduceMotion || isStillForSnapshot
        let isPlaced = isStill || hasArrived
        let icons = placedIcons
        GeometryReader { geometry in
            let layout = OnboardingHeroLayout.self
            let scale = min(geometry.size.width / layout.bounds.width, geometry.size.height / layout.bounds.height)
            // The logo is centered in the hero.
            let origin = CGPoint(
                x: (geometry.size.width - layout.bounds.width * scale) / 2 - layout.bounds.minX * scale,
                y: (geometry.size.height - layout.bounds.height * scale) / 2 - layout.bounds.minY * scale
            )
            let place = { (point: CGPoint) in CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale) }
            let wordmark = layout.wordmark
            let wordmarkCenter = place(CGPoint(x: wordmark.midX, y: wordmark.midY))
            TimelineView(.animation(paused: isStill || driftStart == nil || !isWindowVisible)) { context in
                ZStack {
                    Image("Wordmark")
                        .resizable()
                        .foregroundStyle(.primary)
                        .frame(width: wordmark.width * scale, height: wordmark.height * scale)
                        .opacity(isPlaced ? 1 : 0)
                        .animation(isStill ? nil : .easeOut(duration: 0.4), value: hasArrived)
                        .position(wordmarkCenter)
                    ForEach(Array(icons.enumerated()), id: \.element.config.id) { index, icon in
                        ServiceIcon(config: icon.config, isOn: true, size: layout.iconSize * scale)
                            .scaleEffect(isPlaced ? 1 : 0.4)
                            .opacity(isPlaced ? 1 : 0)
                            .position(isPlaced ? place(icon.center) : wordmarkCenter)
                            .animation(isStill ? nil : arrivalAnimation(index: index), value: hasArrived)
                            // The drift is an offset, so that it never interrupts the arrival's spring.
                            .offset(y: isStill ? 0 : drift(index: index, at: context.date))
                    }
                }
            }
        }
        .frame(height: Self.height)
        .background(WindowVisibilityReader(isVisible: $isWindowVisible))
        .task {
            guard !isStill else { return }
            hasArrived = true
            let last = Self.stagger * Double(max(icons.count - 1, 0))
            try? await Task.sleep(for: .seconds(Self.arrival + last))
            driftStart = .now
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("iMCP, with its service icons above the name")
    }

    /// The spring that moves the icon at `index` to its place, after the icons before it.
    private func arrivalAnimation(index: Int) -> Animation {
        .spring(duration: Self.arrival, bounce: 0).delay(Self.stagger * Double(index))
    }

    /// The vertical drift of the icon at `index`, which grows from nothing over the first 2 seconds.
    private func drift(index: Int, at date: Date) -> CGFloat {
        guard let driftStart else { return 0 }
        let elapsed = date.timeIntervalSince(driftStart)
        let ramp = min(max(elapsed / 2, 0), 1)
        let phase = 2 * Double.pi * elapsed / Self.driftPeriod - Double(index) * 0.7
        return Self.driftHeight * ramp * sin(phase)
    }
}

/// Reports whether the window that holds it is visible on screen.
private struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = { isVisible = $0 }
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = { isVisible = $0 }
    }

    final class ReaderView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: (any NSObjectProtocol)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        private func report() {
            guard let window else { return }
            let isVisible = window.occlusionState.contains(.visible)
            // Not during the view update that moved this view into the window.
            DispatchQueue.main.async { [weak self] in self?.onChange?(isVisible) }
        }
    }
}
