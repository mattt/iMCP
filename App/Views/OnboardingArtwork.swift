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
/// The entrance plays once each time the hero appears, and is still after about 1.9 seconds.
/// ``OnboardingHeroEntrance`` describes it.
/// With Reduce Motion on, the hero shows the final logo and nothing moves.
/// The entrance pauses while the window isn't visible and goes on from there when it is.
struct OnboardingHero: View {
    static let height: CGFloat = 150

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onboardingHeroIsStill) private var isStillForSnapshot
    /// When the entrance would have started had it never paused. Nil until it starts and while it's paused.
    @State private var start: Date?
    /// How far the entrance got before the window was hidden.
    @State private var elapsedBeforePause: Double = 0
    @State private var isFinished = false
    @State private var isWindowVisible = true

    var body: some View {
        let isStill = reduceMotion || isStillForSnapshot
        TimelineView(.animation(paused: isStill || isFinished || start == nil)) { context in
            OnboardingLogo(time: entranceTime(at: context.date, isStill: isStill))
        }
        .frame(height: Self.height)
        .background(WindowVisibilityReader(isVisible: $isWindowVisible))
        .task(id: isWindowVisible) {
            guard !isStill, !isFinished else { return }
            guard isWindowVisible else {
                if let start { elapsedBeforePause = Date.now.timeIntervalSince(start) }
                start = nil
                return
            }
            start = Date.now.addingTimeInterval(-elapsedBeforePause)
            try? await Task.sleep(for: .seconds(OnboardingHeroEntrance.duration - elapsedBeforePause))
            if !Task.isCancelled { isFinished = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("iMCP, with its service icons above the name")
    }

    /// The time into the entrance to draw, or nil for the final logo.
    private func entranceTime(at date: Date, isStill: Bool) -> Double? {
        if isStill || isFinished { return nil }
        guard let start else { return elapsedBeforePause }
        return date.timeIntervalSince(start)
    }
}

/// The logo at one time into the Welcome hero's entrance, or at rest, scaled to fit its frame.
///
/// It draws only SwiftUI views, so `ImageRenderer` can draw it too.
struct OnboardingLogo: View {
    /// The time into the entrance, in seconds, or nil for the final logo.
    let time: Double?

    /// Every icon of the logo, with its style and its place in the layout,
    /// whether or not this build has the service.
    private static let icons: [(style: ServiceIconStyle, index: Int)] =
        OnboardingHeroLayout.icons.indices.compactMap { index in
            let name = OnboardingHeroLayout.icons[index].name
            guard let style = ServiceIconStyle.byName[name] else {
                assertionFailure("No icon for \(name)")
                return nil
            }
            return (style, index)
        }

    var body: some View {
        GeometryReader { geometry in
            logo(in: geometry.size, at: time)
        }
    }

    /// The logo at `time` seconds into the entrance, or at rest when `time` is nil.
    private func logo(in size: CGSize, at time: Double?) -> some View {
        let layout = OnboardingHeroLayout.self
        let scale = min(size.width / layout.bounds.width, size.height / layout.bounds.height)
        // The logo is centered in the hero.
        let origin = CGPoint(
            x: (size.width - layout.bounds.width * scale) / 2 - layout.bounds.minX * scale,
            y: (size.height - layout.bounds.height * scale) / 2 - layout.bounds.minY * scale
        )
        let place = { (point: CGPoint) in CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale) }
        let wordmark = OnboardingHeroEntrance.wordmark(at: time)
        let poses = Self.icons.map { icon in
            (icon: icon, pose: OnboardingHeroEntrance.pose(ofIcon: icon.index, at: time))
        }
        let iconSize = layout.iconSize * scale

        return ZStack {
            Image("Wordmark")
                .resizable()
                .foregroundStyle(.primary)
                .frame(width: layout.wordmark.width * scale, height: layout.wordmark.height * scale)
                .opacity(wordmark.opacity)
                .position(place(CGPoint(x: layout.wordmark.midX, y: layout.wordmark.midY + wordmark.offset)))
            if time != nil {
                ForEach(poses, id: \.icon.index) { entry in
                    let shadow = entry.pose.shadow
                    Circle()
                        .fill(.black.opacity(shadow.opacity))
                        .frame(width: iconSize * entry.pose.scale, height: iconSize * entry.pose.scale)
                        .scaleEffect(shadow.scale)
                        .blur(radius: shadow.blur * scale)
                        .position(place(entry.pose.center))
                }
                // The icons nearest the viewer go on top.
                ForEach(poses.sorted { $0.pose.height < $1.pose.height }, id: \.icon.index) { entry in
                    let pose = entry.pose
                    ServiceIcon(style: entry.icon.style, isOn: true, size: iconSize)
                        // SwiftUI's y-axis points down, so a negated angle raises the outer edge.
                        .rotation3DEffect(
                            .radians(-pose.tilt),
                            axis: (x: pose.tangent.dx, y: pose.tangent.dy, z: 0),
                            perspective: layout.iconSize / OnboardingHeroEntrance.cameraDistance
                        )
                        .scaleEffect(pose.scale * pose.perspective)
                        .opacity(pose.opacity)
                        .position(place(pose.projectedCenter))
                }
            } else {
                ForEach(Self.icons, id: \.index) { icon in
                    ServiceIcon(style: icon.style, isOn: true, size: iconSize)
                        .position(place(layout.icons[icon.index].center))
                }
            }
        }
    }
}

/// The Welcome hero's entrance, from the logo motion study.
///
/// The wordmark fades in and rises 14 units into place.
/// The icons enter from left to right, each starting later the farther right it is:
/// each starts 70 units toward the arcs' center, at half size, 160 units above the page,
/// with its outer edge raised 35°, and a soft shadow on the page below it.
/// The place spring moves and scales it into place with a little bounce;
/// the land spring lowers it onto the page and turns it flat without one, and the shadow fades as it lands.
/// Nothing moves after the entrance.
///
/// Times are in seconds. Distances are in the units of ``OnboardingHeroLayout``, the README hero's,
/// which the hero scales to its size, so the motion keeps the study's proportions.
@MainActor
enum OnboardingHeroEntrance {
    /// When the entrance is still: the springs are within a pixel of rest.
    static let duration: Double = 1.9

    static let wordmarkFadeDuration: Double = 0.4
    static let wordmarkRise: Double = 14
    static let wordmarkSpring = Spring(duration: 0.8, bounce: 0)

    /// The leftmost icon starts at this time, and the rightmost icon this much later.
    static let firstDelay: Double = 0.15
    static let delaySpread: Double = 0.6
    static let fadeDuration: Double = 0.18
    static let placeSpring = Spring(duration: 0.6, bounce: 0.22)
    /// No bounce, so an icon never passes through the page.
    static let landSpring = Spring(duration: 0.75, bounce: 0)
    static let startInset: Double = 70
    static let startScale: Double = 0.5
    nonisolated static let startHeight: Double = 160
    static let startTilt: Double = 35 * .pi / 180

    /// The distance from a camera that looks straight down at the page, with a 30° vertical field of view.
    ///
    /// In the study, the page fills a 1080 × 1200 frame with the hero 1080 pixels wide,
    /// so the frame is 1200 × 1012 / 1080 units tall, and the distance is half that over tan 15°.
    static let cameraDistance: Double = 1200 * 1012 / 1080 / 2 / tan(15 * .pi / 180)
    /// The point of the page under the camera: the middle of the logo.
    static let focus = CGPoint(x: OnboardingHeroLayout.bounds.midX, y: OnboardingHeroLayout.bounds.midY)

    /// The wordmark's opacity and how far below its place it is.
    static func wordmark(at time: Double?) -> (opacity: Double, offset: Double) {
        guard let time else { return (1, 0) }
        guard time > 0 else { return (0, wordmarkRise) }
        let rise = wordmarkSpring.value(target: 1.0, time: time)
        return (easeOut(min(time / wordmarkFadeDuration, 1)), wordmarkRise * (1 - rise))
    }

    /// The progress of an icon's two springs and its fade, each from 0 to 1.
    struct Progress {
        var place: Double = 0
        var land: Double = 0
        var opacity: Double = 0
    }

    /// Where an icon is and how it looks, at one time.
    struct Pose {
        /// The icon's center on the page.
        var center: CGPoint
        /// The center as the camera sees it, farther from the middle of the logo while the icon is raised.
        var projectedCenter: CGPoint
        var scale: Double
        /// How much larger the camera shows the icon at its height.
        var perspective: Double
        /// The height above the page, toward the viewer.
        var height: Double
        /// The rotation about the arc's tangent, in radians. A positive angle raises the outer edge.
        var tilt: Double
        var opacity: Double
        /// A unit vector along the arc, toward the right of the logo.
        var tangent: CGVector

        var shadow: (opacity: Double, scale: Double, blur: Double) {
            let lift = height / startHeight
            return (0.22 * opacity * min(lift * 4, 1), 1 + 0.25 * lift, 4 + 20 * lift)
        }
    }

    /// The pose of the layout's icon at `index`, at `time` seconds into the entrance, or at rest when nil.
    static func pose(ofIcon index: Int, at time: Double?) -> Pose {
        let progress = time.map { timelines[index].value(time: $0) } ?? Progress(place: 1, land: 1, opacity: 1)
        let place = OnboardingHeroLayout.icons[index].center
        let angle = angles[index]
        let inset = (1 - progress.place) * startInset
        // Toward the center of the arcs, with y pointing down.
        let center = CGPoint(x: place.x - sin(angle) * inset, y: place.y + cos(angle) * inset)
        let height = startHeight * (1 - progress.land)
        let perspective = cameraDistance / (cameraDistance - height)
        return Pose(
            center: center,
            projectedCenter: CGPoint(
                x: focus.x + (center.x - focus.x) * perspective,
                y: focus.y + (center.y - focus.y) * perspective
            ),
            scale: startScale + (1 - startScale) * progress.place,
            perspective: perspective,
            height: height,
            tilt: startTilt * (1 - progress.land),
            opacity: progress.opacity,
            tangent: CGVector(dx: cos(angle), dy: sin(angle))
        )
    }

    /// Each icon's angle from the middle of the arcs, in radians, positive to the right.
    private static let angles: [Double] = OnboardingHeroLayout.icons.map { icon in
        let center = OnboardingHeroLayout.arcCenter
        return atan2(icon.center.x - center.x, center.y - icon.center.y)
    }

    /// Each icon's springs and fade, after a delay in proportion to its distance from the leftmost icon,
    /// so that the icons enter from left to right.
    private static let timelines: [KeyframeTimeline<Progress>] = {
        let xs = OnboardingHeroLayout.icons.map(\.center.x)
        let left = xs.min() ?? 0
        let width = max((xs.max() ?? 0) - left, 1)
        return xs.map { x in
            let delay = firstDelay + delaySpread * (x - left) / width
            return KeyframeTimeline(initialValue: Progress()) {
                KeyframeTrack(\.place) {
                    LinearKeyframe(0, duration: delay)
                    SpringKeyframe(1, duration: 4, spring: placeSpring)
                }
                KeyframeTrack(\.land) {
                    LinearKeyframe(0, duration: delay)
                    SpringKeyframe(1, duration: 4, spring: landSpring)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(0, duration: delay)
                    CubicKeyframe(1, duration: fadeDuration, startVelocity: 3 / fadeDuration, endVelocity: 0)
                }
            }
        }
    }()

    private static func easeOut(_ x: Double) -> Double {
        1 - (1 - x) * (1 - x) * (1 - x)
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
