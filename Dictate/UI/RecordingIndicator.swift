import AppKit
import DictateKit
import Observation
import SwiftUI

/// Small pill at the bottom centre of the active window's screen, visible only while `fn` is
/// held and while the dictation is processed.
final class RecordingIndicator {
    enum Flash: Equatable {
        /// No field had focus: the text waits in the pasteboard.
        case copied
        /// Nothing was heard: silence, or speech too faint to transcribe.
        case unheard
        /// Why the dictation failed, so a press that does nothing explains itself.
        case failed(String)
        /// `fn` pressed before the engine's model is in memory.
        case loading(TranscriptionEngine)
        /// The key was pressed while a call is being recorded.
        case pausedForMeeting
        /// The chosen reviewer cannot answer until the user acts or its limit
        /// resets (`problem`: "Claude déconnecté", "Clé OpenAI refusée"…):
        /// Apple Intelligence reviewed the text instead, or it went in raw.
        case reviewerUnavailable(problem: String, raw: Bool)
    }

    @Observable
    final class State {
        var flash: Flash?
        /// Set once the microphone has taken longer than `startingDelay` to open.
        var isStartingSlowly = false
    }

    private let controller: DictationController
    private let meeting: MeetingController
    private let detector: MeetingDetector
    private let state = State()
    /// Where the visible panel was put, see `Placement`.
    private var placement = Placement.bottom
    /// Created on the first presentation and replaced on every later one, see
    /// `presentOnActiveScreen`.
    private var panel: IndicatorPanel?
    private let content: IndicatorHostingView
    private var flashTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var visibilityTask: Task<Void, Never>?
    private var startingTask: Task<Void, Never>?

    /// Wide enough for the loading and error messages; the panel is transparent around the pill.
    private static let size = CGSize(width: 340, height: 56)
    /// Long enough for the fade-out in `IndicatorView` to finish.
    private static let hideDelay: Duration = .milliseconds(450)
    /// The microphone usually opens in 10 to 40 ms: the spinner shows only when
    /// it takes longer, so a normal press goes straight to the waves.
    private static let startingDelay: Duration = .milliseconds(300)

    init(controller: DictationController, recorder: AudioRecorder, meeting: MeetingController, detector: MeetingDetector) {
        self.controller = controller
        self.meeting = meeting
        self.detector = detector
        content = IndicatorHostingView(
            rootView: IndicatorView(controller: controller, recorder: recorder, meeting: meeting, detector: detector, state: state)
        )
        observeVisibility()
    }

    deinit {
        visibilityTask?.cancel()
        flashTask?.cancel()
        hideTask?.cancel()
        startingTask?.cancel()
    }

    /// Briefly shows how a finished dictation ended, when it needs attention.
    /// A dictation that went well leaves an earlier one's flash in place.
    /// An unavailable reviewer wins over the rest: it degrades every
    /// dictation until the user acts. `reviewerProblem` says what is wrong.
    func show(_ outcome: DictationOutcome, reviewerProblem: String? = nil) {
        let flash: Flash? =
            switch outcome {
            case .pasted(let raw) where reviewerProblem != nil, .copied(let raw) where reviewerProblem != nil:
                .reviewerUnavailable(problem: reviewerProblem ?? "", raw: raw)
            case .copied: .copied
            case .unheard: .unheard
            case .failed(let message): .failed(message)
            case .modelLoading(let engine): .loading(engine)
            case .pausedForMeeting: .pausedForMeeting
            case .pasted, .discarded: nil
            }
        guard let flash else { return }
        flashTask?.cancel()
        state.flash = flash
        flashTask = Task {
            // A sentence takes longer to read than a symbol.
            let duration: Duration =
                switch flash {
                case .copied, .unheard: .seconds(1.6)
                case .loading, .pausedForMeeting: .seconds(2.5)
                case .failed: .seconds(3)
                case .reviewerUnavailable: .seconds(4)
                }
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            state.flash = nil
        }
    }

    /// A call offered for recording, while nothing else is shown.
    private var isOffering: Bool {
        detector.offer != nil && !meeting.isActive && controller.phase == .idle && controller.pending.isEmpty
    }

    /// At the bottom, near the text being dictated; at the top during a call,
    /// whose controls (microphone, leave) sit at the bottom of its window.
    private enum Placement { case bottom, top }

    private var wantedPlacement: Placement {
        meeting.isActive || isOffering ? .top : .bottom
    }

    private var shouldBeVisible: Bool {
        if meeting.isActive || isOffering { return true }
        return switch controller.phase {
        case .idle: state.flash != nil
        case .starting: state.isStartingSlowly || !controller.pending.isEmpty || state.flash != nil
        case .recording, .transcribing, .enhancing: true
        }
    }

    /// A single long-lived subscription: a `withObservationTracking` chain that
    /// re-registers itself after each change can drop a link and leave the pill
    /// hidden for the rest of the session.
    private func observeVisibility() {
        let changes = Observations { [controller, state, meeting, detector] in
            (controller.phase, controller.pending.isEmpty, state.flash, state.isStartingSlowly, meeting.phase, detector.offer)
        }
        visibilityTask = Task { [weak self] in
            var previous = DictationPhase.idle
            for await (phase, _, _, _, _, _) in changes {
                guard let self else { return }
                let startingFromIdle = phase == .starting && previous == .idle
                // A new press clears what is left of an earlier flash; one
                // that comes during the recording stays beside the waves.
                if phase == .starting, previous != .starting, state.flash != nil {
                    flashTask?.cancel()
                    state.flash = nil
                }
                previous = phase
                updateStartingDelay(phase: phase)
                updateVisibility(reposition: startingFromIdle)
                updateClicks()
            }
        }
    }

    private func updateStartingDelay(phase: DictationPhase) {
        guard phase == .starting else {
            startingTask?.cancel()
            startingTask = nil
            if state.isStartingSlowly { state.isStartingSlowly = false }
            return
        }
        guard startingTask == nil, !state.isStartingSlowly else { return }
        startingTask = Task {
            try? await Task.sleep(for: Self.startingDelay)
            guard !Task.isCancelled, controller.phase == .starting else { return }
            state.isStartingSlowly = true
        }
    }

    /// The window exists only while something is shown: an invisible panel at
    /// status-bar level would still appear in screen recordings and Mission Control.
    private func updateVisibility(reposition: Bool = false) {
        if shouldBeVisible {
            hideTask?.cancel()
            hideTask = nil
            Log.indicator.info(
                """
                show for \(String(describing: self.controller.phase)), flash \(String(describing: self.state.flash)), \
                panel visible: \(self.panel?.isVisible ?? false), \
                on screen: \(self.panel?.occlusionState.contains(.visible) ?? false)
                """)
            if !reposition, let panel, panel.isVisible, placement == wantedPlacement {
                // AppKit may keep reporting the panel as visible after the window
                // server dropped it (suspected after a long session with sleeps):
                // bring it back on every show, without moving it mid-dictation.
                panel.orderFrontRegardless()
            } else {
                presentOnActiveScreen()
            }
        } else if hideTask == nil {
            hideTask = Task {
                try? await Task.sleep(for: Self.hideDelay)
                defer { hideTask = nil }
                guard !Task.isCancelled, !shouldBeVisible else { return }
                panel?.orderOut(nil)
                Log.indicator.info("hidden")
            }
        }
    }

    /// The pill lets clicks through, so it never stands between the user and
    /// their field, except while a call records: its stop button must work.
    private func updateClicks() {
        panel?.ignoresMouseEvents = !(meeting.isActive || isOffering)
    }

    /// Follows the screen the user is typing on: the one holding the focused
    /// window, else the one under the mouse.
    private func presentOnActiveScreen() {
        let screens = NSScreen.screens
        let index = ActiveWindow.screenIndex(
            for: ActiveWindow.frame(), mouse: NSEvent.mouseLocation, screens: screens.map(\.frame)
        )
        guard let screen = index.map({ screens[$0] }) ?? NSScreen.main else {
            Log.indicator.error("no screen to present on")
            ErrorReporter.capture(message: "no screen to present the indicator on", category: "indicator")
            return
        }
        let visible = screen.visibleFrame
        placement = wantedPlacement
        let y = placement == .top ? visible.maxY - Self.size.height - 4 : visible.minY + 16
        let origin = CGPoint(x: visible.midX - Self.size.width / 2, y: y)
        let panel = replacePanel()
        panel.ignoresMouseEvents = !(meeting.isActive || isOffering)
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        Log.indicator.info("presented at \(origin.x), \(origin.y) on \(screen.localizedName)")
    }

    /// A fresh window for every presentation. When an app leaves full screen
    /// while the panel is hidden, the window server moves the panel to the
    /// desktop space for good: it no longer joins the other spaces, so the pill
    /// shows on the desktop but not over full-screen apps. Setting the collection
    /// behaviour again does not bring it back; only a new window does.
    private func replacePanel() -> IndicatorPanel {
        let old = panel
        let new = IndicatorPanel(size: Self.size)
        new.contentView = content
        panel = new
        old?.close()
        return new
    }
}

/// Takes the click that brings the panel forward, which never becomes key:
/// otherwise the stop button would need two.
private final class IndicatorHostingView: NSHostingView<IndicatorView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Never takes focus and lets clicks through, so `Cmd+V` reaches the user's field.
private final class IndicatorPanel: NSPanel {
    init(size: CGSize) {
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        // Closed and dropped by `RecordingIndicator`, not freed by AppKit.
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct IndicatorView: View {
    let controller: DictationController
    let recorder: AudioRecorder
    let meeting: MeetingController
    let detector: MeetingDetector
    let state: RecordingIndicator.State

    private struct Mode: Equatable {
        /// `meeting` carries the recording's start, nil while it opens.
        enum Main: Equatable {
            case none, recording, processing
            case meeting(since: Date?)
            /// A Meet call in front, offered for recording.
            case offer
        }
        var main: Main
        /// Earlier dictations still processed while this one records.
        var processingBehind = false
        var flash: RecordingIndicator.Flash?

        var isHidden: Bool { main == .none && flash == nil }
    }

    private var mode: Mode {
        let processing = !controller.pending.isEmpty
        if meeting.isActive {
            let since: Date? = if case .recording(let since) = meeting.phase { since } else { nil }
            return Mode(main: .meeting(since: since), processingBehind: processing, flash: state.flash)
        }
        if detector.offer != nil, controller.phase == .idle, !processing {
            return Mode(main: .offer, flash: state.flash)
        }
        let main: Mode.Main =
            switch controller.phase {
            case .recording: .recording
            case .starting: state.isStartingSlowly || processing ? .processing : .none
            case .transcribing, .enhancing: .processing
            case .idle: .none
            }
        return Mode(main: main, processingBehind: main == .recording && processing, flash: state.flash)
    }

    private static var pillTransition: some Transition {
        .blurReplace.combined(with: .scale(0.7))
    }

    var body: some View {
        let mode = self.mode
        let hidden = mode.isHidden
        HStack(spacing: 10) {
            content(for: mode)
        }
        .frame(height: 32)
        .padding(.horizontal, 16)
        .foregroundStyle(.primary)
        .glassEffect(.regular, in: .capsule)
        .opacity(hidden ? 0 : 1)
        .scaleEffect(hidden ? 0.85 : 1, anchor: .bottom)
        .offset(y: hidden ? 10 : 0)
        .animation(.spring(duration: 0.35, bounce: 0.3), value: mode)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func content(for mode: Mode) -> some View {
        switch mode.main {
        case .none:
            if mode.flash == nil { Color.clear.frame(width: 30) }
        case .recording:
            LevelWaves(recorder: recorder)
                .id("recording")
                .transition(Self.pillTransition)
        case .processing:
            Spinner().id("processing")
                .transition(Self.pillTransition)
        case .meeting(let since):
            MeetingRecordingView(since: since) { meeting.stop() }
                .id("meeting")
                .transition(Self.pillTransition)
        case .offer:
            MeetingOfferView(
                record: {
                    detector.accept()
                    meeting.start()
                },
                dismiss: { detector.dismiss() }
            )
            .id("offer")
            .transition(Self.pillTransition)
        }
        if mode.processingBehind {
            Spinner().id("behind")
                .transition(Self.pillTransition)
        }
        if let flash = mode.flash {
            // Beside the waves or the call there is only room for the symbol.
            flashView(flash, compact: mode.main != .none && mode.main != .processing)
                .transition(Self.pillTransition)
        }
    }

    @ViewBuilder
    private func flashView(_ flash: RecordingIndicator.Flash, compact: Bool) -> some View {
        switch flash {
        case .copied:
            if Distribution.isAppStore && !compact {
                // No paste here: tell how the text gets to the field.
                HStack(spacing: 8) {
                    BouncingSymbol(name: "doc.on.clipboard", color: .primary)
                    Text("Copié, collez avec ⌘V")
                        .font(.callout)
                        .lineLimit(1)
                }
                .id("copied")
            } else {
                BouncingSymbol(name: "doc.on.clipboard", color: .primary)
                    .id("copied")
            }
        case .unheard:
            BouncingSymbol(name: "speaker.slash.fill", color: .primary)
                .accessibilityLabel(Text("Rien entendu"))
                .id("unheard")
        case .failed(let message):
            warningFlash(message: message, compact: compact)
                .id("failed")
        case .reviewerUnavailable(let problem, let raw):
            warningFlash(
                message: raw ? String(localized: "\(problem) · texte brut") : String(localized: "\(problem) · relu par Apple"),
                compact: compact
            )
            .id("reviewerUnavailable")
        case .pausedForMeeting:
            HStack(spacing: 8) {
                BouncingSymbol(name: "pause.circle.fill", color: .primary)
                if !compact {
                    Text("Dictée en pause pendant l'enregistrement")
                        .font(.callout)
                        .lineLimit(1)
                }
            }
            .accessibilityLabel(Text("Dictée en pause pendant l'enregistrement"))
            .id("pausedForMeeting")
        case .loading(let engine):
            HStack(spacing: 8) {
                Spinner()
                if !compact {
                    Text("Chargement de \(engine.displayName)…")
                        .font(.callout)
                        .lineLimit(1)
                }
            }
            .id("loading")
        }
    }

    private func warningFlash(message: String, compact: Bool) -> some View {
        HStack(spacing: 8) {
            BouncingSymbol(name: "exclamationmark.triangle.fill", color: .orange)
            if !compact {
                Text(message)
                    .font(.callout)
                    .lineLimit(1)
            }
        }
    }
}

/// A Meet call in front: record it, or not.
private struct MeetingOfferView: View {
    let record: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "video.fill")
                .foregroundStyle(.primary)
            Text("Appel Meet")
                .font(.callout)
                .lineLimit(1)
            Button(action: record) {
                HStack(spacing: 5) {
                    Circle().fill(.red).frame(width: 7, height: 7)
                    Text("Enregistrer")
                        .font(.callout.weight(.medium))
                }
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(.white.opacity(0.18), in: .capsule)
            }
            .buttonStyle(.plain)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(.white.opacity(0.12), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Ne pas enregistrer"))
            .help(Text("Ne pas enregistrer"))
        }
    }
}

/// A call being recorded: a pulsing dot, the time since it started, and stop.
private struct MeetingRecordingView: View {
    /// Nil while the microphone and the tap open.
    let since: Date?
    let stop: () -> Void
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 10) {
            if let since {
                Circle()
                    .fill(.red)
                    .frame(width: 9, height: 9)
                    .opacity(pulsing ? 0.35 : 1)
                    .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulsing)
                    .onAppear { pulsing = true }
                TimelineView(.periodic(from: since, by: 1)) { context in
                    Text(Self.elapsed(from: since, to: context.date))
                        .font(.callout.monospacedDigit())
                }
            } else {
                Spinner()
                Text("Enregistrement de l'appel…")
                    .font(.callout)
                    .lineLimit(1)
            }
            Button(action: stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(.white.opacity(0.18), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Arrêter l'enregistrement"))
            .help(Text("Arrêter l'enregistrement"))
        }
    }

    /// 4:07, then 1:04:07 past an hour.
    static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

/// Plays the symbol's bounce once when it comes on screen.
private struct BouncingSymbol: View {
    let name: String
    let color: Color
    @State private var appeared = false

    var body: some View {
        Image(systemName: name)
            .foregroundStyle(color)
            .symbolEffect(.bounce, options: .nonRepeating, value: appeared)
            .onAppear { appeared = true }
    }
}

/// Rotating arc shown while Claude corrects the text.
private struct Spinner: View {
    @State private var rotation: Angle = .zero

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.7)
            .stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 14, height: 14)
            .rotationEffect(rotation)
            .onAppear {
                withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) {
                    rotation = .degrees(360)
                }
            }
    }
}

/// Three overlapping waves in the colours of the app icon, one per frequency
/// band: magenta for the lows, blue for the mids, cyan for the highs. Each sits
/// a little off centre, lows to the left and highs to the right, and the whole
/// group leans towards whichever end the voice favours.
///
/// Rendered in a single Canvas so `IndicatorView` does not invalidate at the
/// audio callback rate (~47 Hz), each wave's path is built once for both glow
/// and stroke, and all three glows share one blur layer.
private struct LevelWaves: View {
    let recorder: AudioRecorder
    @State private var smoother = Smoother()

    private final class Smoother {
        var spectrum = VoiceSpectrum.silent
        var lastTime: TimeInterval?

        func advance(toward target: VoiceSpectrum, at time: TimeInterval) -> VoiceSpectrum {
            let dt = lastTime.map { min(0.1, max(0, time - $0)) } ?? (1.0 / 60.0)
            lastTime = time
            // Matches the responsiveness of a 70 ms spring without SwiftUI's Animatable overhead.
            let blend = Float(1 - exp(-dt / 0.035))
            spectrum.level += (target.level - spectrum.level) * blend
            spectrum.low += (target.low - spectrum.low) * blend
            spectrum.mid += (target.mid - spectrum.mid) * blend
            spectrum.high += (target.high - spectrum.high) * blend
            spectrum.tilt += (target.tilt - spectrum.tilt) * blend
            return spectrum
        }
    }

    private struct Wave {
        let gradient: Gradient
        /// Full periods across the width, already multiplied by `frequencyScale`.
        let frequency: Double
        /// Radians per second; the sign sets the travel direction.
        let speed: Double
        let phase: Double
        /// Resting centre, already pulled inward by `spread`.
        let rest: Double
        let band: KeyPath<VoiceSpectrum, Float>

        init(colors: [Color], frequency: Double, speed: Double, phase: Double, center: Double, band: KeyPath<VoiceSpectrum, Float>) {
            gradient = Gradient(colors: [colors[0], colors[1], colors[0]])
            self.frequency = frequency * LevelWaves.frequencyScale
            self.speed = speed
            self.phase = phase
            rest = 0.5 + (center - 0.5) * LevelWaves.spread
            self.band = band
        }
    }

    /// Drawn in order, so the magenta wave sits on top like in the icon.
    private static let waves = [
        Wave(
            colors: [Color(red: 0.08, green: 0.82, blue: 0.8), Color(red: 0.55, green: 0.96, blue: 0.92)],
            frequency: 2.0, speed: 6.6, phase: 2.6, center: 0.6, band: \.high
        ),
        Wave(
            colors: [Color(red: 0.1, green: 0.42, blue: 0.95), Color(red: 0.5, green: 0.7, blue: 1)],
            frequency: 1.5, speed: -4.3, phase: 1.3, center: 0.5, band: \.mid
        ),
        Wave(
            colors: [Color(red: 0.93, green: 0.09, blue: 0.78), Color(red: 1, green: 0.5, blue: 0.88)],
            frequency: 1.0, speed: 5.5, phase: 0, center: 0.4, band: \.low
        ),
    ]

    /// How far the tilt moves the peaks, as a fraction of the width.
    private static let lean = 0.15
    /// Pulls the three resting centres, and the lean, towards the middle.
    private static let spread = 0.4
    /// Extra periods across the width.
    private static let frequencyScale = 1.8
    private static let leanOffset = lean * spread
    private static let strokeStyle = StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let target = recorder.spectrum
            Canvas { graphics, size in
                let current = smoother.advance(toward: target, at: time)
                let midY = size.height / 2
                let startPoint = CGPoint(x: 0, y: midY)
                let endPoint = CGPoint(x: size.width, y: midY)
                let steps = max(24, Int(size.width / 2))
                let tiltShift = Self.leanOffset * Double(current.tilt)

                // Build each wave path once, then draw all glows in a single blurred layer.
                var strokePaths: [Path] = []
                strokePaths.reserveCapacity(Self.waves.count)
                var shadings: [GraphicsContext.Shading] = []
                shadings.reserveCapacity(Self.waves.count)

                for wave in Self.waves {
                    let amplitude = 1 + 11 * min(1, CGFloat(current[keyPath: wave.band]))
                    let center = min(0.75, max(0.25, wave.rest + tiltShift))
                    let phase = wave.phase + time * wave.speed
                    strokePaths.append(Self.wavePath(size: size, steps: steps, amplitude: amplitude, center: center, frequency: wave.frequency, phase: phase))
                    shadings.append(.linearGradient(wave.gradient, startPoint: startPoint, endPoint: endPoint))
                }

                graphics.drawLayer { layer in
                    layer.opacity = 0.35
                    layer.addFilter(.blur(radius: 3))
                    for index in strokePaths.indices {
                        var closed = strokePaths[index]
                        closed.addLine(to: endPoint)
                        closed.addLine(to: startPoint)
                        closed.closeSubpath()
                        layer.fill(closed, with: shadings[index])
                    }
                }
                for index in strokePaths.indices {
                    graphics.stroke(strokePaths[index], with: shadings[index], style: Self.strokeStyle)
                }
            }
        }
        // Wider than tall, like the ribbon, so the flat tails have room.
        .frame(width: 96, height: 26)
    }

    /// One sine wave across `size`, flat at both ends and widest at `center`.
    private static func wavePath(
        size: CGSize, steps: Int, amplitude: CGFloat, center: Double, frequency: Double, phase: Double
    ) -> Path {
        var path = Path()
        let midY = size.height / 2
        let invSteps = 1.0 / Double(steps)
        let twoPiFreq = 2 * .pi * frequency
        // Warps the width so the envelope's peak lands on `center` while both
        // ends stay pinned to the edges.
        let warp = log(0.5) / log(center)
        for step in 0...steps {
            let u = Double(step) * invSteps
            let v = pow(u, warp)
            // focus == 5: three multiplications instead of `pow(base, 5.0)`.
            let base = 4 * v * (1 - v)
            let b2 = base * base
            let envelope = b2 * b2 * base
            let y = midY - amplitude * envelope * sin(twoPiFreq * u + phase)
            let point = CGPoint(x: u * size.width, y: y)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
