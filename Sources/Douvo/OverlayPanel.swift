import AppKit
import SwiftUI

private enum OverlayMetrics {
    static let pillHeight: CGFloat = 40
    static let pillGlowPadding: CGFloat = 5
    static let subtitleMinWidth: CGFloat = 200
    static let subtitleMaxWidth: CGFloat = 360
    static let containerWidth: CGFloat = subtitleMaxWidth
    static let containerHeight: CGFloat = 148
}

private enum OverlayAnimation {
    static let fadeInDuration: TimeInterval = 0.1
    static let fadeOutDuration: TimeInterval = 0.12
    static let contentFadeDuration: TimeInterval = 0.14
    static let reducedFadeInDuration: TimeInterval = 0.06
    static let reducedFadeOutDuration: TimeInterval = 0.05
    static let reducedContentFadeDuration: TimeInterval = 0.06
    static let surfaceDuration: TimeInterval = 0.18
}

private enum OverlaySurfaceStyle {
    static let backgroundOpacity = 0.9

    static func borderGradient(tint: Color) -> LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(0.18),
                tint.opacity(0.07),
                Color.white.opacity(0.1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

private enum OverlaySurfacePhase: Equatable {
    case loading
    case expanded
}

private extension OverlayAppearanceStore.AnimationIntensity {
    var panelFadeInDuration: TimeInterval {
        switch self {
        case .none:
            0
        case .reduced:
            OverlayAnimation.reducedFadeInDuration
        case .normal:
            OverlayAnimation.fadeInDuration
        }
    }

    var panelFadeOutDuration: TimeInterval {
        switch self {
        case .none:
            0
        case .reduced:
            OverlayAnimation.reducedFadeOutDuration
        case .normal:
            OverlayAnimation.fadeOutDuration
        }
    }

    var contentFadeDuration: TimeInterval? {
        switch self {
        case .none:
            nil
        case .reduced:
            OverlayAnimation.reducedContentFadeDuration
        case .normal:
            OverlayAnimation.contentFadeDuration
        }
    }
}

@MainActor
final class AccessibilityMotionPreference: ObservableObject {
    static let shared = AccessibilityMotionPreference()

    @Published private(set) var shouldReduceMotion: Bool
    private nonisolated(unsafe) var observer: NSObjectProtocol?

    private init() {
        self.shouldReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        self.observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func refresh() {
        let updated = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldReduceMotion != updated {
            shouldReduceMotion = updated
        }
    }
}

@MainActor
private final class OverlayVisibilityState: ObservableObject {
    @Published var isDismissing = false
}

@MainActor
final class OverlayPanel {
    private let appState: AppState
    private let visibilityState = OverlayVisibilityState()
    private var panel: NSPanel?
    private var animationGeneration = 0

    init(appState: AppState) {
        self.appState = appState
    }

    func show() {
        visibilityState.isDismissing = false

        if panel == nil {
            let view = OverlayView(appState: appState, visibilityState: visibilityState)
                .environment(\.colorScheme, .dark)
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.frame = NSRect(
                x: 0,
                y: 0,
                width: OverlayMetrics.containerWidth,
                height: OverlayMetrics.containerHeight
            )

            let panel = NSPanel(
                contentRect: hosting.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.contentView = hosting
            panel.isReleasedWhenClosed = false
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.animationBehavior = .none
            panel.ignoresMouseEvents = false
            self.panel = panel
        }

        guard let panel else { return }

        animationGeneration += 1
        panel.setContentSize(NSSize(width: OverlayMetrics.containerWidth, height: OverlayMetrics.containerHeight))
        positionPanel()
        guard shouldAnimate else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }

        if !panel.isVisible {
            panel.alphaValue = 0
        }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationIntensity.panelFadeInDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }

        animationGeneration += 1
        let generation = animationGeneration
        guard shouldAnimate else {
            panel.orderOut(nil)
            panel.alphaValue = 1
            visibilityState.isDismissing = false
            return
        }

        visibilityState.isDismissing = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationIntensity.panelFadeOutDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, let panel, self.panel === panel, self.animationGeneration == generation else { return }
                panel.orderOut(nil)
                panel.alphaValue = 1
                self.visibilityState.isDismissing = false
            }
        }
    }

    private func positionPanel() {
        guard let panel else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let frame = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let origin = NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 28)
        panel.setFrameOrigin(origin)
    }

    private var shouldAnimate: Bool {
        animationIntensity.allowsOpacityAnimation
    }

    private var animationIntensity: OverlayAppearanceStore.AnimationIntensity {
        let selectedIntensity = OverlayAppearanceStore.animationIntensity
        guard selectedIntensity != .none else { return .none }
        return AccessibilityMotionPreference.shared.shouldReduceMotion ? .reduced : selectedIntensity
    }
}

private struct OverlayView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var visibilityState: OverlayVisibilityState
    @ObservedObject private var motionPreference = AccessibilityMotionPreference.shared
    @AppStorage(OverlayAppearanceStore.showCancelControlKey) private var showCancelControl = true
    @AppStorage(OverlayAppearanceStore.showSubmitControlKey) private var showSubmitControl = true
    @AppStorage(OverlayAppearanceStore.showBorderLightKey) private var showBorderLight = true
    @AppStorage(OverlayAppearanceStore.sizeKey) private var overlaySizeRawValue = OverlayAppearanceStore.Size.large.rawValue
    @AppStorage(OverlayAppearanceStore.waveformStyleKey) private var waveformStyleRawValue = OverlayAppearanceStore.WaveformStyle.capsules.rawValue
    @AppStorage(OverlayAppearanceStore.animationIntensityKey) private var animationIntensityRawValue = OverlayAppearanceStore.AnimationIntensity.normal.rawValue
    @AppStorage(OverlayAppearanceStore.surfaceOpacityKey) private var overlaySurfaceOpacity = OverlayAppearanceStore.defaultSurfaceOpacity
    @State private var showSpinner = false
    @State private var spinnerGeneration = 0
    @State private var showPillContent = false
    @State private var pillContentGeneration = 0
    @State private var surfacePhase: OverlaySurfacePhase

    init(appState: AppState, visibilityState: OverlayVisibilityState) {
        self.appState = appState
        self.visibilityState = visibilityState
        let usesCompactLoadingSurface = Self.usesCompactLoadingSurface(
            for: appState.recordingState,
            animationIntensity: Self.initialAnimationIntensity
        )
        _surfacePhase = State(initialValue: usesCompactLoadingSurface ? .loading : .expanded)
        _showPillContent = State(initialValue: !usesCompactLoadingSurface)
    }

    var body: some View {
        VStack(spacing: 8) {
            if isMessageOnly {
                if let error = errorText {
                    SubtitleView(
                        text: error,
                        maxWidth: subtitleMaxWidth,
                        backgroundOpacity: subtitleBackgroundOpacity,
                        materialOpacity: overlayMaterialOpacity,
                        allowsMultipleLines: true
                    )
                        .frame(minHeight: pillOuterHeight, alignment: .center)
                        .id("message-subtitle")
                        .transition(.opacity)
                }
            } else {
                if let error = errorText {
                    SubtitleView(
                        text: error,
                        maxWidth: subtitleMaxWidth,
                        backgroundOpacity: subtitleBackgroundOpacity,
                        materialOpacity: overlayMaterialOpacity,
                        allowsMultipleLines: true
                    )
                        .id("live-subtitle")
                        .transition(.opacity)
                } else if let subtitle = transcriptText {
                    SubtitleView(
                        text: subtitle,
                        maxWidth: subtitleMaxWidth,
                        backgroundOpacity: subtitleBackgroundOpacity,
                        materialOpacity: overlayMaterialOpacity
                    )
                        .id("live-subtitle")
                        .transition(.opacity)
                }
                if shouldShowPill {
                    pill
                        .transition(.opacity)
                }
            }
        }
        .frame(
            width: OverlayMetrics.containerWidth,
            height: OverlayMetrics.containerHeight,
            alignment: .bottom
        )
        .animation(contentFadeAnimation, value: hasMessage)
        .animation(contentFadeAnimation, value: isMessageOnly)
        .onAppear {
            updateSurfacePhase(for: appState.recordingState)
            scheduleSpinnerVisibility(for: appState.recordingState)
        }
        .onChange(of: appState.recordingState) { _, newValue in
            updateSurfacePhase(for: newValue)
            scheduleSpinnerVisibility(for: newValue)
            schedulePillContentVisibility(isLoading: newValue == .starting || newValue == .stopping)
        }
        .onChange(of: appState.errorMessage) {
            updateSurfacePhase(for: appState.recordingState)
        }
        .onChange(of: appState.transcript) {
            updateSurfacePhase(for: appState.recordingState)
        }
        .onChange(of: visibilityState.isDismissing) { _, isDismissing in
            guard !isDismissing else { return }
            updateSurfacePhase(for: appState.recordingState)
        }
        .onChange(of: overlaySizeRawValue) {
            appState.resetAudioLevels()
        }
        .onChange(of: animationIntensityRawValue) {
            updateSurfacePhase(for: appState.recordingState)
            scheduleSpinnerVisibility(for: appState.recordingState)
            if !isLoading {
                showPillContent = true
            }
        }
    }

    private var pill: some View {
        ZStack {
            Capsule()
                .fill(Color.black.opacity(0.16))
                .frame(width: overlaySurfaceWidth + 2.4, height: overlaySurfaceHeight + 2.4)
                .blur(radius: 1.5)
                .allowsHitTesting(false)

            Capsule()
                .stroke(overlayTint.opacity(0.035), lineWidth: 1.4)
                .frame(width: overlaySurfaceWidth + 2.2, height: overlaySurfaceHeight + 2.2)
                .blur(radius: 3.2)
                .allowsHitTesting(false)

            Color.clear
                .frame(width: overlaySurfaceWidth, height: overlaySurfaceHeight)
                .overlaySurface(
                    Capsule(),
                    backgroundOpacity: overlayBackgroundOpacity,
                    materialOpacity: overlayMaterialOpacity,
                    tint: overlayTint
                )

            if waveformStyle == .gpt {
                LiveGPTFluidOrbView(
                    audioMeter: appState.audioMeter,
                    isLoading: isLoading,
                    isRecording: appState.recordingState == .recording,
                    animatesMotion: allowsAmbientMotion
                )
                    .frame(width: overlaySurfaceWidth, height: overlaySurfaceHeight)
                    .clipShape(Capsule())
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            Group {
                if isLoading, surfacePhase == .loading {
                    spinnerOrPlaceholder(
                        accessibilityLabel: loadingAccessibilityLabel,
                        isCompactSurface: true
                    )
                        .frame(width: overlaySurfaceWidth, height: overlaySurfaceHeight)
                        .transition(.opacity)
                } else if isLoading || showPillContent {
                    expandedPillContent
                        .transition(expandedContentTransition)
                } else {
                    Color.clear
                        .frame(width: overlaySurfaceWidth, height: overlaySurfaceHeight)
                }
            }

            if showBorderLight {
                Group {
                    if allowsAmbientMotion {
                        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                            BorderFlowLightView(angle: borderLightAngle(at: timeline.date), tint: overlayTint)
                        }
                    } else {
                        BorderFlowLightView(angle: .degrees(70), tint: overlayTint)
                    }
                }
                .frame(width: overlaySurfaceWidth, height: overlaySurfaceHeight)
                .allowsHitTesting(false)
            }
        }
        .frame(
            width: overlaySurfaceWidth + OverlayMetrics.pillGlowPadding * 2,
            height: overlaySurfaceHeight + OverlayMetrics.pillGlowPadding * 2
        )
        .animation(surfaceAnimation, value: isLoading)
        .animation(surfaceAnimation, value: overlaySizeRawValue)
        .animation(surfaceAnimation, value: waveformStyleRawValue)
        .animation(surfaceAnimation, value: showCancelControl)
        .animation(surfaceAnimation, value: showSubmitControl)
        .animation(surfaceAnimation, value: appState.overlayMode)
        .animation(surfaceAnimation, value: surfacePhase)
        .animation(contentFadeAnimation, value: overlaySurfaceOpacity)
    }

    private var expandedPillContent: some View {
        HStack(spacing: overlayControlGap) {
            if showCancelControl {
                Group {
                    if isLoading {
                        Color.clear
                    } else {
                        Button(action: { appState.onCancelTapped?() }) {
                            Image(systemName: "xmark")
                                .font(.system(size: overlayControlIconSize + 1, weight: .bold))
                                .foregroundColor(Color.white.opacity(waveformStyle == .gpt ? 0.90 : 0.76))
                                .shadow(
                                    color: waveformStyle == .gpt ? Color.black.opacity(0.28) : .clear,
                                    radius: waveformStyle == .gpt ? 2 : 0,
                                    y: 0.5
                                )
                                .frame(width: overlayControlButtonSize, height: overlayControlButtonSize)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.text(en: "Cancel (Esc)", zh: "取消 (Esc)"))
                    }
                }
                .frame(width: overlayControlButtonSize, height: overlayControlButtonSize)
            }

            if waveformStyle == .gpt {
                Color.clear
                    .frame(width: overlayWaveformWidth, height: overlayWaveformHeight)
            } else {
                LiveWaveformView(
                    audioMeter: appState.audioMeter,
                    isLoading: isLoading,
                    isRecording: appState.recordingState == .recording,
                    style: waveformStyle,
                    barCount: overlaySize.waveformBarCount,
                    barWidth: overlaySize.waveformBarWidth,
                    maxHeight: overlayWaveformHeight,
                    animatesMotion: allowsMotionAnimation
                )
                    .frame(width: overlayWaveformWidth)
            }

            if showSubmitControl {
                Group {
                    if isLoading {
                        spinnerOrPlaceholder(accessibilityLabel: loadingAccessibilityLabel)
                    } else {
                        Button(action: { appState.onSubmitTapped?() }) {
                            Group {
                                if allowsAmbientMotion {
                                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                                        OverlayIconCircle(
                                            systemName: submitButtonSystemName,
                                            fallbackSystemName: submitButtonFallbackSystemName,
                                            iconSize: submitButtonIconSize,
                                            iconWeight: .bold,
                                            isPrimary: true,
                                            sheenAngle: borderLightAngle(at: timeline.date),
                                            diameter: overlayControlButtonSize,
                                            tint: overlayTint
                                        )
                                    }
                                } else {
                                    OverlayIconCircle(
                                        systemName: submitButtonSystemName,
                                        fallbackSystemName: submitButtonFallbackSystemName,
                                        iconSize: submitButtonIconSize,
                                        iconWeight: .bold,
                                        isPrimary: true,
                                        sheenAngle: .degrees(70),
                                        diameter: overlayControlButtonSize,
                                        tint: overlayTint
                                    )
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .help(L10n.text(en: "Submit (Enter)", zh: "提交 (Enter)"))
                    }
                }
                .frame(width: overlayControlButtonSize, height: overlayControlButtonSize)
            }
        }
        .padding(.horizontal, overlayHorizontalPadding)
        .frame(width: overlaySurfaceWidth, height: overlaySurfaceHeight)
    }

    @ViewBuilder
    private func spinnerOrPlaceholder(
        accessibilityLabel: String,
        isCompactSurface: Bool = false
    ) -> some View {
        let siriThinkingSize = isCompactSurface
            ? max(overlayControlButtonSize, overlaySurfaceHeight - 4)
            : overlayControlButtonSize
        if showSpinner {
            if waveformStyle == .siri {
                SiriThinkingView(animatesMotion: allowsAmbientMotion)
                    .frame(width: siriThinkingSize, height: siriThinkingSize)
                    .clipShape(Circle())
                    .accessibilityLabel(accessibilityLabel)
                    .transition(.opacity)
            } else if waveformStyle == .capsules {
                CapsuleBarsThinkingView(
                    barWidth: overlaySize.waveformBarWidth,
                    maxHeight: isCompactSurface
                        ? max(12, overlaySurfaceHeight * 0.44)
                        : max(10, overlayControlButtonSize * 0.66),
                    animatesMotion: allowsAmbientMotion
                )
                    .frame(
                        width: isCompactSurface ? overlaySurfaceHeight : overlayControlButtonSize,
                        height: isCompactSurface ? overlaySurfaceHeight : overlayControlButtonSize
                    )
                    .accessibilityLabel(accessibilityLabel)
                    .transition(.opacity)
            } else if waveformStyle == .dots {
                HalftoneDotsThinkingView(
                    diameter: isCompactSurface ? max(20, overlaySurfaceHeight * 0.56) : max(14, overlayControlButtonSize * 0.78),
                    animatesMotion: allowsAmbientMotion
                )
                    .frame(
                        width: isCompactSurface ? overlaySurfaceHeight : overlayControlButtonSize,
                        height: isCompactSurface ? overlaySurfaceHeight : overlayControlButtonSize
                    )
                    .accessibilityLabel(accessibilityLabel)
                    .transition(.opacity)
            } else if waveformStyle == .particles {
                ParticleOrbThinkingView(
                    radius: isCompactSurface ? max(10, overlaySurfaceHeight * 0.31) : max(7, overlayControlButtonSize * 0.36),
                    animatesMotion: allowsAmbientMotion
                )
                    .frame(
                        width: isCompactSurface ? overlaySurfaceHeight : overlayControlButtonSize,
                        height: isCompactSurface ? overlaySurfaceHeight : overlayControlButtonSize
                    )
                    .accessibilityLabel(accessibilityLabel)
                    .transition(.opacity)
            } else if waveformStyle == .gpt, isCompactSurface {
                // In compact 42x42 loading mode, the full-bleed GPT sky-cloud orb itself animates thinking.
                Color.clear
                    .frame(width: overlaySurfaceHeight, height: overlaySurfaceHeight)
                    .accessibilityLabel(accessibilityLabel)
                    .transition(.opacity)
            } else {
                ProcessingIndicatorView(
                    accessibilityLabel: accessibilityLabel,
                    showsLightEffect: showBorderLight,
                    tint: overlayTint,
                    diameter: loadingIndicatorDiameter,
                    lineWidth: loadingIndicatorLineWidth,
                    animatesMotion: allowsAmbientMotion
                )
                    .frame(width: overlayControlButtonSize, height: overlayControlButtonSize)
                    .transition(.opacity)
            }
        } else {
            Color.clear
                .frame(width: overlayControlButtonSize, height: overlayControlButtonSize)
        }
    }

    private var overlayPillWidth: CGFloat {
        overlaySize.pillWidth
    }

    private var overlaySize: OverlayAppearanceStore.Size {
        OverlayAppearanceStore.Size(rawValue: overlaySizeRawValue) ?? .large
    }

    private var waveformStyle: OverlayAppearanceStore.WaveformStyle {
        OverlayAppearanceStore.WaveformStyle(rawValue: waveformStyleRawValue) ?? .capsules
    }

    private var selectedAnimationIntensity: OverlayAppearanceStore.AnimationIntensity {
        OverlayAppearanceStore.AnimationIntensity(rawValue: animationIntensityRawValue) ?? .normal
    }

    private var animationIntensity: OverlayAppearanceStore.AnimationIntensity {
        guard selectedAnimationIntensity != .none else { return .none }
        return motionPreference.shouldReduceMotion ? .reduced : selectedAnimationIntensity
    }

    private static var initialAnimationIntensity: OverlayAppearanceStore.AnimationIntensity {
        let selectedIntensity = OverlayAppearanceStore.animationIntensity
        guard selectedIntensity != .none else { return .none }
        return AccessibilityMotionPreference.shared.shouldReduceMotion ? .reduced : selectedIntensity
    }

    private var allowsOpacityAnimation: Bool {
        animationIntensity.allowsOpacityAnimation
    }

    private var allowsMotionAnimation: Bool {
        animationIntensity.allowsMotionAnimation
    }

    private var allowsAmbientMotion: Bool {
        selectedAnimationIntensity != .none && systemAllowsMotion
    }

    private var systemAllowsMotion: Bool {
        !motionPreference.shouldReduceMotion
    }

    private func usesCompactLoadingSurface(for state: RecordingState) -> Bool {
        Self.usesCompactLoadingSurface(for: state, animationIntensity: animationIntensity)
    }

    private static func usesCompactLoadingSurface(
        for state: RecordingState,
        animationIntensity: OverlayAppearanceStore.AnimationIntensity
    ) -> Bool {
        (state == .starting || state == .stopping) && animationIntensity.allowsMotionAnimation
    }

    private var overlayBackgroundOpacity: Double {
        min(
            OverlayAppearanceStore.surfaceOpacityRange.upperBound,
            max(OverlayAppearanceStore.surfaceOpacityRange.lowerBound, overlaySurfaceOpacity)
        )
    }

    private var subtitleBackgroundOpacity: Double {
        overlayBackgroundOpacity * (0.6 / OverlayAppearanceStore.defaultSurfaceOpacity)
    }

    private var overlayMaterialOpacity: Double {
        let lowerBound = OverlayAppearanceStore.surfaceOpacityRange.lowerBound
        let upperBound = OverlayAppearanceStore.defaultSurfaceOpacity
        guard upperBound > lowerBound else { return 1 }
        return min(1, max(0, (overlayBackgroundOpacity - lowerBound) / (upperBound - lowerBound)))
    }

    private var overlayWaveformWidth: CGFloat {
        overlayPillWidth
    }

    private var overlayWaveformHeight: CGFloat {
        switch waveformStyle {
        case .siri, .gpt:
            max(overlayControlButtonSize, overlaySurfaceHeight - 8)
        case .particles:
            max(overlayControlButtonSize, overlaySurfaceHeight - 10)
        case .capsules, .dots:
            overlayControlButtonSize
        }
    }

    private var overlaySurfaceWidth: CGFloat {
        surfacePhase == .loading
            ? overlaySurfaceHeight
            : overlayWaveformWidth + overlayHorizontalPadding * 2 + overlayControlsWidth
    }

    private var overlaySurfaceHeight: CGFloat {
        overlaySize.pillHeight
    }

    private var overlayControlsWidth: CGFloat {
        let visibleControlCount = [showCancelControl, showSubmitControl].filter { $0 }.count
        guard visibleControlCount > 0 else { return 0 }
        return CGFloat(visibleControlCount) * overlayControlButtonSize
            + CGFloat(visibleControlCount) * overlayControlGap
    }

    private var overlayControlButtonSize: CGFloat {
        overlaySize.controlButtonSize
    }

    private var overlayControlIconSize: CGFloat {
        max(10, overlayControlButtonSize - 12)
    }

    private var loadingIndicatorDiameter: CGFloat {
        max(14, overlayControlButtonSize - 6)
    }

    private var loadingIndicatorLineWidth: CGFloat {
        max(1, (loadingIndicatorDiameter / 9).rounded(.toNearestOrAwayFromZero))
    }

    private var overlayControlGap: CGFloat {
        overlaySize.controlGap
    }

    private var overlayHorizontalPadding: CGFloat {
        overlaySize.horizontalPadding
    }

    private var subtitleMaxWidth: CGFloat {
        min(max(overlaySurfaceWidth * 2, OverlayMetrics.subtitleMinWidth), OverlayMetrics.subtitleMaxWidth)
    }

    private var pillOuterHeight: CGFloat {
        OverlayMetrics.pillHeight + OverlayMetrics.pillGlowPadding * 2
    }

    private var isLoading: Bool {
        appState.recordingState == .starting || appState.recordingState == .stopping
    }

    private var loadingAccessibilityLabel: String {
        appState.recordingState == .starting
            ? L10n.text(en: "Starting", zh: "准备中")
            : L10n.text(en: "Processing", zh: "处理中")
    }

    private var submitButtonSystemName: String {
        switch appState.overlayMode {
        case .dictation:
            "checkmark"
        case .selectionEditing:
            "character.cursor.ibeam"
        case .translation:
            "translate"
        }
    }

    private var submitButtonFallbackSystemName: String {
        switch appState.overlayMode {
        case .translation:
            "globe"
        default:
            submitButtonSystemName
        }
    }

    private var submitButtonIconSize: CGFloat {
        let baseSize = overlayControlIconSize + 1
        return switch appState.overlayMode {
        case .dictation:
            baseSize
        case .selectionEditing:
            max(9, baseSize - 2)
        case .translation:
            max(8, baseSize - 4)
        }
    }

    private var overlayTint: Color {
        switch appState.overlayMode {
        case .dictation:
            .cyan
        case .selectionEditing:
            .purple
        case .translation:
            .green
        }
    }

    private func borderLightAngle(at date: Date) -> Angle {
        let duration: TimeInterval = 5.2
        let progress = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: duration) / duration
        return .degrees(progress * 360)
    }

    private func scheduleSpinnerVisibility(for state: RecordingState) {
        spinnerGeneration += 1
        let generation = spinnerGeneration

        guard state == .starting || state == .stopping else {
            showSpinner = false
            return
        }

        showSpinner = false
        let delay = allowsMotionAnimation ? OverlayAnimation.fadeInDuration : 0
        Task { @MainActor in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard spinnerGeneration == generation else { return }
            guard appState.recordingState == state else { return }
            withAnimation(spinnerAppearanceAnimation) {
                showSpinner = true
            }
        }
    }

    private func updateSurfacePhase(for state: RecordingState) {
        if usesCompactLoadingSurface(for: state) {
            surfacePhase = .loading
            showPillContent = false
        } else if state == .idle, !hasMessage {
            if !visibilityState.isDismissing {
                surfacePhase = .loading
            }
            showPillContent = false
        } else {
            surfacePhase = .expanded
            if state == .starting || state == .stopping {
                showPillContent = false
            }
        }
    }

    private func schedulePillContentVisibility(isLoading: Bool) {
        pillContentGeneration += 1
        let generation = pillContentGeneration

        guard !isLoading else {
            showPillContent = false
            return
        }

        let delay = allowsMotionAnimation ? OverlayAnimation.surfaceDuration : 0
        guard delay > 0 else {
            withAnimation(contentFadeAnimation) {
                showPillContent = true
            }
            return
        }

        showPillContent = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard pillContentGeneration == generation else { return }
            guard !self.isLoading else { return }
            withAnimation(contentFadeAnimation) {
                showPillContent = true
            }
        }
    }

    private var errorText: String? {
        if let error = appState.errorMessage, !error.isEmpty {
            return error
        }
        return nil
    }

    private var transcriptText: String? {
        let transcript = appState.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        return transcript.isEmpty ? nil : transcript
    }

    private var hasMessage: Bool {
        errorText != nil || transcriptText != nil
    }

    private var isMessageOnly: Bool {
        appState.recordingState == .idle && appState.errorMessage?.isEmpty == false
    }

    private var shouldShowPill: Bool {
        appState.recordingState != .idle || (visibilityState.isDismissing && !isMessageOnly)
    }

    private var contentFadeAnimation: Animation? {
        guard let duration = animationIntensity.contentFadeDuration else { return nil }
        return .easeOut(duration: duration)
    }

    private var surfaceAnimation: Animation? {
        allowsMotionAnimation
            ? .timingCurve(0.16, 0.84, 0.24, 1, duration: OverlayAnimation.surfaceDuration)
            : nil
    }

    private var expandedContentTransition: AnyTransition {
        allowsMotionAnimation ? .opacity : .identity
    }

    private var spinnerAppearanceAnimation: Animation? {
        guard let duration = animationIntensity.contentFadeDuration else { return nil }
        return .easeOut(duration: min(0.08, duration))
    }
}

private struct LiveGPTFluidOrbView: View {
    @ObservedObject var audioMeter: AudioMeterState
    let isLoading: Bool
    let isRecording: Bool
    let animatesMotion: Bool

    var body: some View {
        let activity: CGFloat = isLoading
            ? 0.15
            : WaveformSamples(levelsBuffer: audioMeter.snapshot.levelsBuffer, isActive: isRecording).globalLevel
        GPTFluidOrbView(
            activity: activity,
            bands: isLoading ? .zero : audioMeter.snapshot.bands,
            isActive: isRecording,
            isThinking: isLoading,
            animatesMotion: animatesMotion
        )
    }
}

private struct LiveWaveformView: View {
    @ObservedObject var audioMeter: AudioMeterState
    let isLoading: Bool
    let isRecording: Bool
    let style: OverlayAppearanceStore.WaveformStyle
    let barCount: Int
    let barWidth: CGFloat
    let maxHeight: CGFloat
    let animatesMotion: Bool

    var body: some View {
        let levelsBuffer = isLoading
            ? AudioMeterLevelsBuffer(repeating: 0, count: max(audioMeter.snapshot.levelsBuffer.count, barCount))
            : audioMeter.snapshot.levelsBuffer
        WaveformView(
            levelsBuffer: levelsBuffer,
            bands: isLoading ? .zero : audioMeter.snapshot.bands,
            isActive: isRecording,
            style: style,
            barWidth: barWidth,
            maxHeight: maxHeight,
            animatesMotion: animatesMotion
        )
    }
}

private struct OverlayIconCircle: View {
    let systemName: String
    var fallbackSystemName: String?
    let iconSize: CGFloat
    let iconWeight: Font.Weight
    var isPrimary = false
    var sheenAngle: Angle?
    var diameter: CGFloat = 24
    var tint: Color = .cyan

    @MainActor
    private static var symbolImageCache: [String: NSImage] = [:]

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(isPrimary ? 0.18 : 0.08))

            if let sheenAngle {
                Circle()
                    .fill(
                        AngularGradient(
                            stops: [
                                .init(color: Color.white.opacity(0.02), location: 0.00),
                                .init(color: tint.opacity(0.10), location: 0.38),
                                .init(color: Color.white.opacity(0.18), location: 0.50),
                                .init(color: tint.opacity(0.08), location: 0.62),
                                .init(color: Color.white.opacity(0.02), location: 1.00)
                            ],
                            center: .center,
                            angle: sheenAngle
                        )
                    )
                    .opacity(0.72)
                    .blendMode(.screen)
            }

            Image(nsImage: Self.cachedSymbolImage(systemName: systemName, fallbackSystemName: fallbackSystemName))
                .font(.system(size: iconSize, weight: iconWeight))
                .foregroundColor(Color.white.opacity(isPrimary ? 0.96 : 0.82))
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
    }

    @MainActor
    private static func cachedSymbolImage(systemName: String, fallbackSystemName: String?) -> NSImage {
        let cacheKey = "\(systemName)|\(fallbackSystemName ?? "")"
        if let cached = symbolImageCache[cacheKey] {
            return cached
        }
        let names = [systemName, fallbackSystemName].compactMap { $0 }
        for name in names {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
                image.isTemplate = true
                symbolImageCache[cacheKey] = image
                return image
            }
        }
        let empty = NSImage()
        symbolImageCache[cacheKey] = empty
        return empty
    }
}

private struct BorderFlowLightView: View {
    let angle: Angle
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            guard rect.width > 2, rect.height > 2 else { return }
            let center = CGPoint(x: rect.midX, y: rect.midY)

            let outerRect = rect.insetBy(dx: 2.0, dy: 2.0)
            let outerPath = Path(
                roundedRect: outerRect,
                cornerRadius: min(outerRect.width, outerRect.height) * 0.5
            )
            context.stroke(
                outerPath,
                with: .conicGradient(outerGlowGradient, center: center, angle: angle),
                lineWidth: 4.0
            )

            let innerRect = rect.insetBy(dx: 1.6, dy: 1.6)
            let innerPath = Path(
                roundedRect: innerRect,
                cornerRadius: min(innerRect.width, innerRect.height) * 0.5
            )
            context.stroke(
                innerPath,
                with: .conicGradient(innerGlowGradient, center: center, angle: angle),
                lineWidth: 1.9
            )

            let coreRect = rect.insetBy(dx: 0.575, dy: 0.575)
            let corePath = Path(
                roundedRect: coreRect,
                cornerRadius: min(coreRect.width, coreRect.height) * 0.5
            )
            context.stroke(
                corePath,
                with: .conicGradient(coreGradient, center: center, angle: angle),
                lineWidth: 1.15
            )
        }
        .blendMode(.screen)
        .clipShape(Capsule(), style: FillStyle(antialiased: true))
        .allowsHitTesting(false)
    }

    private var outerGlowGradient: Gradient {
        Gradient(stops: gradientStops(base: 0.01, cyan: 0.05, white: 0.09))
    }

    private var innerGlowGradient: Gradient {
        Gradient(stops: gradientStops(base: 0.008, cyan: 0.123, white: 0.23))
    }

    private var coreGradient: Gradient {
        Gradient(stops: gradientStops(base: 0.035, cyan: 0.16, white: 0.32))
    }

    private func gradientStops(
        base: Double,
        cyan: Double,
        white: Double
    ) -> [Gradient.Stop] {
        [
            .init(color: Color.white.opacity(base), location: 0.00),
            .init(color: Color.white.opacity(base), location: 0.18),
            .init(color: tint.opacity(cyan * 0.55), location: 0.30),
            .init(color: tint.opacity(cyan), location: 0.40),
            .init(color: Color.white.opacity(white), location: 0.50),
            .init(color: tint.opacity(cyan), location: 0.60),
            .init(color: tint.opacity(cyan * 0.55), location: 0.70),
            .init(color: Color.white.opacity(base), location: 0.82),
            .init(color: Color.white.opacity(base), location: 1.00)
        ]
    }
}

private struct ProcessingIndicatorView: View {
    let accessibilityLabel: String
    let showsLightEffect: Bool
    let tint: Color
    let diameter: CGFloat
    let lineWidth: CGFloat
    let animatesMotion: Bool
    @State private var rotation: Double = 0
    @State private var pulse = false

    var body: some View {
        ZStack {
            if showsLightEffect {
                Circle()
                    .stroke(tint.opacity(0.12), lineWidth: 1.4)
                    .blur(radius: 2)
                    .scaleEffect(pulse ? 1.02 : 0.86)
                    .opacity(pulse ? 0.46 : 0.18)
            }

            Circle()
                .trim(from: 0, to: showsLightEffect ? 0.68 : 0.58)
                .stroke(spinnerStroke, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(rotation))
        }
        .frame(width: diameter, height: diameter)
        .accessibilityLabel(accessibilityLabel)
        .onAppear {
            updateAnimation()
        }
        .onChange(of: animatesMotion) {
            updateAnimation()
        }
    }

    private func updateAnimation() {
        rotation = 0
        pulse = false
        guard animatesMotion else { return }
        withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) {
            rotation = 360
        }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
            pulse = true
        }
    }

    private var spinnerStroke: AnyShapeStyle {
        if showsLightEffect {
            AnyShapeStyle(
                AngularGradient(
                    stops: [
                        .init(color: Color.white.opacity(0), location: 0),
                        .init(color: tint.opacity(0.26), location: 0.42),
                        .init(color: Color.white.opacity(0.5), location: 0.72),
                        .init(color: Color.white.opacity(0), location: 1)
                    ],
                    center: .center
                )
            )
        } else {
            AnyShapeStyle(Color.white.opacity(0.86))
        }
    }
}

private struct SubtitleView: View {
    let text: String
    let maxWidth: CGFloat
    let backgroundOpacity: Double
    let materialOpacity: Double
    var allowsMultipleLines = false

    var body: some View {
        // Live subtitles stay single-line with the newest tail visible; status
        // messages reuse the same surface while allowing multiple lines.
        Text(text)
            .font(.system(size: 12, weight: .regular))
            .foregroundColor(Color.white.opacity(0.9))
            .lineLimit(allowsMultipleLines ? nil : 1)
            .truncationMode(allowsMultipleLines ? .tail : .head)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .overlaySurface(
                RoundedRectangle(cornerRadius: 10, style: .continuous),
                backgroundOpacity: backgroundOpacity,
                materialOpacity: materialOpacity
            )
            .frame(maxWidth: maxWidth)
            .fixedSize(horizontal: false, vertical: allowsMultipleLines)
            .transition(.opacity)
    }
}

private struct OverlaySurfaceModifier<SurfaceShape: InsettableShape>: ViewModifier {
    let shape: SurfaceShape
    let backgroundOpacity: Double
    let materialOpacity: Double
    let tint: Color

    func body(content: Content) -> some View {
        content
            .background {
                if materialOpacity > 0.001 {
                    shape
                        .fill(.ultraThinMaterial, style: FillStyle(antialiased: true))
                        .opacity(materialOpacity)
                }

                shape
                    .fill(Color.black.opacity(backgroundOpacity), style: FillStyle(antialiased: true))
            }
            .overlay(
                ZStack {
                    shape
                        .inset(by: 0.5)
                        .strokeBorder(Color.white.opacity(0.035), lineWidth: 1)
                        .blur(radius: 0.45)

                    shape
                        .strokeBorder(OverlaySurfaceStyle.borderGradient(tint: tint), lineWidth: 1, antialiased: true)
                }
            )
    }
}

private extension View {
    func overlaySurface<SurfaceShape: InsettableShape>(
        _ shape: SurfaceShape,
        backgroundOpacity: Double = OverlaySurfaceStyle.backgroundOpacity,
        materialOpacity: Double = 1,
        tint: Color = Color.cyan
    ) -> some View {
        modifier(OverlaySurfaceModifier(
            shape: shape,
            backgroundOpacity: backgroundOpacity,
            materialOpacity: materialOpacity,
            tint: tint
        ))
    }
}

private struct WaveformView: View {
    let levelsBuffer: AudioMeterLevelsBuffer
    let bands: AudioBandLevels
    let isActive: Bool
    let style: OverlayAppearanceStore.WaveformStyle
    let barWidth: CGFloat
    let maxHeight: CGFloat
    let animatesMotion: Bool

    var body: some View {
        let samples = WaveformSamples(levelsBuffer: levelsBuffer, isActive: isActive)
        GeometryReader { geo in
            switch style {
            case .capsules:
                capsuleBars(in: geo.size, samples: samples)
            case .dots:
                halftoneDotMatrix(in: geo.size, samples: samples)
            case .particles:
                ParticleHelixView(
                    samples: samples,
                    animatesMotion: animatesMotion
                )
                .frame(width: geo.size.width, height: geo.size.height)
            case .siri:
                SiriRibbonView(
                    activity: samples.globalLevel,
                    bands: bands,
                    isActive: samples.hasSound,
                    animatesMotion: animatesMotion
                )
            case .gpt:
                Color.clear
            }
        }
        .frame(height: maxHeight)
        .mask(waveformEdgeFade)
    }

    private func dynamicSpacing(for width: CGFloat, itemWidth: CGFloat, sampleCount: Int) -> CGFloat {
        2
    }

    private func capsuleBars(in size: CGSize, samples: WaveformSamples) -> some View {
        let spacing = dynamicSpacing(for: size.width, itemWidth: barWidth, sampleCount: samples.count)
        return Canvas { context, canvasSize in
            let count = samples.count
            guard count > 0 else { return }
            let totalWidth = CGFloat(count) * barWidth + CGFloat(max(0, count - 1)) * spacing
            let startX = (canvasSize.width - totalWidth) * 0.5
            let centerY = canvasSize.height * 0.5
            let cornerRadius = barWidth * 0.5

            for index in 0..<count {
                let level = samples.clampedLevel(at: index)
                let activity = visualActivity(for: level)
                let opacity = WaveformResponse.inactivePrimaryOpacity
                    + (WaveformResponse.activePrimaryOpacity - WaveformResponse.inactivePrimaryOpacity) * Double(activity)
                let barHeight = WaveformResponse.barHeight(
                    for: level,
                    in: canvasSize.height,
                    minimumHeight: barWidth,
                    activity: activity
                )
                let rect = CGRect(
                    x: startX + CGFloat(index) * (barWidth + spacing),
                    y: centerY - barHeight * 0.5,
                    width: barWidth,
                    height: barHeight
                )
                let path = Path(
                    roundedRect: rect,
                    cornerRadius: min(cornerRadius, barHeight * 0.5)
                )
                context.fill(path, with: .color(Color.white.opacity(opacity)))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func halftoneDotMatrix(in size: CGSize, samples: WaveformSamples) -> some View {
        let rows = 5
        let midRow = CGFloat(rows - 1) / 2
        let pitchY = min(4.5, max(3.4, size.height / (CGFloat(rows) + 0.5)))
        let pitchX = pitchY
        let columnCount = max(8, min(samples.count, Int(((size.width - pitchX * 0.4) / pitchX).rounded(.down)) + 1))
        let sizeScale = max(0.76, min(1.05, pitchY / 4.3))

        return Canvas { context, canvasSize in
            let totalW = CGFloat(max(0, columnCount - 1)) * pitchX
            let totalH = CGFloat(rows - 1) * pitchY
            let startX = (canvasSize.width - totalW) * 0.5
            let startY = (canvasSize.height - totalH) * 0.5

            for col in 0..<columnCount {
                let u = columnCount > 1 ? CGFloat(col) / CGFloat(columnCount - 1) : 0.5
                let level = samples.suffixLevel(at: col, suffixCount: columnCount)
                let edge = max(0.25, min(1, min(u / 0.10, (1 - u) / 0.10)))
                let cx = startX + CGFloat(col) * pitchX

                for row in 0..<rows {
                    let cy = startY + CGFloat(row) * pitchY
                    let distR = abs(CGFloat(row) - midRow) / max(midRow, 1)
                    let reach = 0.18 + level * 1.05
                    let coverage = max(0, min(1, (reach - distR) / 0.52))
                    let restCenter: CGFloat = row == Int(midRow) ? 0.24 : 0.08
                    let weight = max(restCenter, coverage * (0.30 + 0.70 * level)) * edge

                    let diameter = (0.85 + weight * 2.25) * sizeScale
                    let alpha = Double(0.20 + 0.78 * weight)
                    let rect = CGRect(
                        x: cx - diameter * 0.5,
                        y: cy - diameter * 0.5,
                        width: diameter,
                        height: diameter
                    )
                    context.fill(Path(ellipseIn: rect), with: .color(Color.white.opacity(alpha)))
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func smoothstep(edge0: CGFloat, edge1: CGFloat, x: CGFloat) -> CGFloat {
        guard edge0 != edge1 else { return x < edge0 ? 0 : 1 }
        let t = max(0, min(1, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    private func visualActivity(for level: CGFloat) -> CGFloat {
        smoothstep(
            edge0: WaveformResponse.soundThreshold,
            edge1: WaveformResponse.residualActivityThreshold,
            x: level
        )
    }

    private var waveformEdgeFade: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.00),
                .init(color: .black.opacity(0.45), location: 0.035),
                .init(color: .black, location: 0.075),
                .init(color: .black, location: 0.925),
                .init(color: .black.opacity(0.45), location: 0.965),
                .init(color: .clear, location: 1.00)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

private struct CapsuleBarsThinkingView: View {
    let barWidth: CGFloat
    let maxHeight: CGFloat
    let animatesMotion: Bool

    private static let barCount = 5
    private static let staticProfile: [CGFloat] = [0.22, 0.56, 0.92, 0.56, 0.22]

    var body: some View {
        if animatesMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                bars(at: timeline.date.timeIntervalSinceReferenceDate)
            }
        } else {
            bars(profile: Self.staticProfile)
        }
    }

    private func bars(at time: TimeInterval) -> some View {
        let phase = (time * 1.45).truncatingRemainder(dividingBy: 1.0)
        let profile = (0..<Self.barCount).map { index -> CGFloat in
            let u = Double(index) / Double(max(1, Self.barCount - 1))
            let distance = abs(u - phase)
            let wrappedDistance = min(distance, 1.0 - distance)
            let pulse = exp(-pow(wrappedDistance / 0.24, 2.0))
            return CGFloat(0.14 + 0.86 * pulse)
        }
        return bars(profile: profile)
    }

    private func bars(profile: [CGFloat]) -> some View {
        let spacing = max(1.8, barWidth * 1.15)
        let minHeight = barWidth
        return HStack(alignment: .center, spacing: spacing) {
            ForEach(Array(profile.enumerated()), id: \.offset) { _, value in
                let clamped = max(0, min(1, value))
                let opacity = WaveformResponse.inactivePrimaryOpacity
                    + (WaveformResponse.activePrimaryOpacity - WaveformResponse.inactivePrimaryOpacity) * Double(clamped)
                Capsule()
                    .fill(Color.white.opacity(opacity))
                    .frame(
                        width: barWidth,
                        height: minHeight + clamped * max(0, maxHeight - minHeight)
                    )
            }
        }
    }
}

private struct HalftoneDotsThinkingView: View {
    let diameter: CGFloat
    let animatesMotion: Bool

    private static let gridSize = 5

    var body: some View {
        if animatesMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                canvas(time: timeline.date.timeIntervalSinceReferenceDate)
            }
        } else {
            canvas(time: 0.35)
        }
    }

    private func canvas(time: TimeInterval) -> some View {
        Canvas { context, size in
            let step = diameter / CGFloat(Self.gridSize - 1)
            let scale = max(0.72, min(1.05, step / 4.4))
            let originX = (size.width - diameter) * 0.5
            let originY = (size.height - diameter) * 0.5
            let t = Float(time)

            for col in 0..<Self.gridSize {
                for row in 0..<Self.gridSize {
                    let dx = (Float(col) - 2.0) / 2.0
                    let dy = (Float(row) - 2.0) / 2.0
                    let radial = sqrtf(dx * dx + dy * dy)
                    guard radial <= 1.25 else { continue }

                    let weight: Float
                    if animatesMotion {
                        let ripple = 0.5 + 0.5 * sin(t * 5.2 - radial * 4.2)
                        weight = 0.18 + 0.82 * pow(ripple, 1.8)
                    } else {
                        weight = max(0.22, 0.92 - radial * 0.52)
                    }

                    let dotDiameter = (0.85 + CGFloat(weight) * 2.25) * scale
                    let alpha = Double(0.20 + 0.78 * weight)
                    let cx = originX + CGFloat(col) * step
                    let cy = originY + CGFloat(row) * step
                    let rect = CGRect(
                        x: cx - dotDiameter * 0.5,
                        y: cy - dotDiameter * 0.5,
                        width: dotDiameter,
                        height: dotDiameter
                    )
                    context.fill(Path(ellipseIn: rect), with: .color(Color.white.opacity(alpha)))
                }
            }
        }
    }
}

@MainActor
private final class ParticleHelixPhaseState: ObservableObject {
    var phase: Float = 0
    var smoothedLevel: Float = 0
    var lastDate: Date?

    func advance(to date: Date, targetLevel: Float) -> Float {
        let dt: Float
        if let lastDate {
            dt = Float(max(1.0 / 240.0, min(0.05, date.timeIntervalSince(lastDate))))
        } else {
            dt = 1.0 / 60.0
        }
        lastDate = date

        let tau: Float = targetLevel > smoothedLevel ? 0.035 : 0.10
        smoothedLevel += (targetLevel - smoothedLevel) * (1 - exp(-dt / tau))
        phase += dt * (2.6 + smoothedLevel * 7.2)
        if phase > 10_000 {
            phase.formTruncatingRemainder(dividingBy: Float.pi * 2)
        }
        return phase
    }
}

private struct ParticleHelixView: View {
    let samples: WaveformSamples
    let animatesMotion: Bool

    @StateObject private var phaseState = ParticleHelixPhaseState()

    private struct ProjectedDot {
        let x: CGFloat
        let y: CGFloat
        let z: Float
        let radius: CGFloat
        let alpha: Double
    }

    var body: some View {
        if animatesMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                canvas(date: timeline.date)
            }
        } else {
            canvas(date: nil)
        }
    }

    private func canvas(date: Date?) -> some View {
        let targetLevel = Float(samples.globalLevel)
        return Canvas { context, size in
            let phase: Float = if let date {
                phaseState.advance(to: date, targetLevel: targetLevel)
            } else {
                0.4
            }
            let cols = max(18, min(28, Int((size.width / 3.4).rounded())))
            let strands = 3
            let spanW = max(10, size.width - 4)
            let maxAmp = max(4, size.height * 0.5 - 2.2)
            let sizeScale = max(0.75, min(1.05, size.height / 26))
            let centerY = size.height * 0.5

            var dots: [ProjectedDot] = []
            dots.reserveCapacity(cols * strands)

            for col in 0..<cols {
                let u = cols > 1 ? Float(col) / Float(cols - 1) : 0.5
                let level = Float(samples.level(at: CGFloat(u)))
                let edge = sin(u * Float.pi)
                let x = size.width * 0.5 + CGFloat(u - 0.5) * spanW

                for strand in 0..<strands {
                    let strandOffset = Float(strand) * (Float.pi * 2 / Float(strands))
                    let angle = u * 7.5 - phase * 1.05 + strandOffset
                    let radius = (0.14 + level * 0.92) * (0.28 + 0.72 * edge)
                    let yNorm = sin(angle) * radius
                    let zNorm = cos(angle)
                    let depth = (zNorm + 1) * 0.5

                    let dotRadius = (0.72 + CGFloat(depth) * 1.02 + CGFloat(level) * 0.34) * sizeScale
                    let alpha = Double((0.16 + 0.80 * pow(depth, 1.25)) * max(0.25, edge))
                    dots.append(ProjectedDot(
                        x: x,
                        y: centerY + CGFloat(yNorm) * maxAmp,
                        z: zNorm,
                        radius: dotRadius,
                        alpha: alpha
                    ))
                }
            }

            dots.sort { $0.z < $1.z }
            for dot in dots {
                let rect = CGRect(
                    x: dot.x - dot.radius,
                    y: dot.y - dot.radius,
                    width: dot.radius * 2,
                    height: dot.radius * 2
                )
                context.fill(Path(ellipseIn: rect), with: .color(Color.white.opacity(dot.alpha)))
            }
        }
    }
}

struct ParticleOrbThinkingView: View {
    let radius: CGFloat
    let animatesMotion: Bool

    static let dotCount = 56
    private static let goldenAngle = Float.pi * (3.0 - sqrtf(5.0))
    static let unitSpherePoints: [SIMD3<Float>] = (0..<dotCount).map { index in
        let y0 = 1.0 - (Float(index) / Float(dotCount - 1)) * 2.0
        let sliceRadius = sqrtf(max(0, 1.0 - y0 * y0))
        let theta = goldenAngle * Float(index)
        return SIMD3<Float>(cosf(theta) * sliceRadius, y0, sinf(theta) * sliceRadius)
    }

    private struct SphereDot {
        let x: CGFloat
        let y: CGFloat
        let z: Float
        let radius: CGFloat
        let alpha: Double
    }

    var body: some View {
        if animatesMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                canvas(time: timeline.date.timeIntervalSinceReferenceDate)
            }
        } else {
            canvas(time: 0.45)
        }
    }

    private func canvas(time: TimeInterval) -> some View {
        Canvas { context, size in
            let t = Float(time)
            let rotY = animatesMotion ? t * 1.35 : 0.45
            let rotX = animatesMotion ? sin(t * 0.7) * 0.45 : 0.25
            let breathe: Float = animatesMotion ? (1.0 + 0.08 * sin(t * 3.8)) : 1.0
            let cosY = cos(rotY)
            let sinY = sin(rotY)
            let cosX = cos(rotX)
            let sinX = sin(rotX)
            let centerX = size.width * 0.5
            let centerY = size.height * 0.5
            let scale = max(0.68, min(1.05, radius / 13.0))

            var dots: [SphereDot] = []
            dots.reserveCapacity(Self.dotCount)

            for point in Self.unitSpherePoints {
                let x0 = point.x
                let y0 = point.y
                let z0 = point.z

                let x1 = x0 * cosY + z0 * sinY
                let z1 = -x0 * sinY + z0 * cosY
                let y2 = y0 * cosX - z1 * sinX
                let z2 = y0 * sinX + z1 * cosX

                let depth = (z2 + 1.0) * 0.5
                let dotRadius = (0.72 + CGFloat(depth) * 1.10) * scale
                let alpha = Double(0.14 + 0.84 * pow(depth, 1.3))
                dots.append(SphereDot(
                    x: centerX + CGFloat(x1 * breathe) * radius,
                    y: centerY + CGFloat(y2 * breathe) * radius,
                    z: z2,
                    radius: dotRadius,
                    alpha: alpha
                ))
            }

            dots.sort { $0.z < $1.z }
            for dot in dots {
                let rect = CGRect(
                    x: dot.x - dot.radius,
                    y: dot.y - dot.radius,
                    width: dot.radius * 2,
                    height: dot.radius * 2
                )
                context.fill(Path(ellipseIn: rect), with: .color(Color.white.opacity(dot.alpha)))
            }
        }
    }
}

private enum WaveformResponse {
    static let recentSampleCount = 5
    static let soundThreshold: CGFloat = 0.001
    static let activePrimaryOpacity = 0.96
    static let inactivePrimaryOpacity = 0.36

    static let inactiveDotCenterOpacity = 0.30
    static let activeDotCenterBaselineOpacity = 0.42
    static let residualActivityThreshold: CGFloat = 0.08
    static let dotCoverageBaseOpacity = 0.36
    static let dotCoverageOpacityScale = 0.62
    static let maximumDotOpacity = 0.98

    static let globalRecentPeakWeight: CGFloat = 0.70
    static let globalCurrentWeight: CGFloat = 0.28
    static let globalRecentAverageWeight: CGFloat = 0.20

    static func hasSound(isActive: Bool, recentPeak: CGFloat) -> Bool {
        isActive && recentPeak > soundThreshold
    }

    static func recentLevels(from levels: [CGFloat]) -> ArraySlice<CGFloat> {
        levels.suffix(min(recentSampleCount, levels.count))
    }

    static func globalLevel(recentPeak: CGFloat, current: CGFloat, recentAverage: CGFloat) -> CGFloat {
        min(
            1,
            recentPeak * globalRecentPeakWeight
                + current * globalCurrentWeight
                + recentAverage * globalRecentAverageWeight
        )
    }

    static func barHeight(
        for level: CGFloat,
        in maxHeight: CGFloat,
        minimumHeight: CGFloat,
        activity: CGFloat
    ) -> CGFloat {
        let eased = pow(level, 0.90)
        let activeHeight = minimumHeight + eased * (maxHeight - minimumHeight)
        return minimumHeight + (activeHeight - minimumHeight) * activity
    }

}

private struct WaveformSamples {
    let levelsBuffer: AudioMeterLevelsBuffer
    let hasSound: Bool
    let peak: CGFloat
    let average: CGFloat
    let current: CGFloat
    let recentPeak: CGFloat
    let recentAverage: CGFloat

    var count: Int {
        levelsBuffer.count
    }

    var globalLevel: CGFloat {
        WaveformResponse.globalLevel(
            recentPeak: recentPeak,
            current: current,
            recentAverage: recentAverage
        )
    }

    init(levels: [Float], isActive: Bool) {
        self.init(levelsBuffer: AudioMeterLevelsBuffer(levels: levels), isActive: isActive)
    }

    init(levelsBuffer: AudioMeterLevelsBuffer, isActive: Bool) {
        self.levelsBuffer = levelsBuffer
        let totalCount = levelsBuffer.count
        let recentCount = min(WaveformResponse.recentSampleCount, totalCount)
        let recentStart = totalCount - recentCount

        var maxVal: CGFloat = 0
        var sumVal: CGFloat = 0
        var recentMaxVal: CGFloat = 0
        var recentSumVal: CGFloat = 0
        var lastVal: CGFloat = 0

        for index in 0..<totalCount {
            let value = CGFloat(max(0, min(1, levelsBuffer[index])))
            if value > maxVal { maxVal = value }
            sumVal += value
            if index >= recentStart {
                if value > recentMaxVal { recentMaxVal = value }
                recentSumVal += value
            }
            if index == totalCount - 1 {
                lastVal = value
            }
        }

        self.peak = maxVal
        self.average = sumVal / CGFloat(max(totalCount, 1))
        self.current = lastVal
        self.recentPeak = recentMaxVal
        self.recentAverage = recentSumVal / CGFloat(max(recentCount, 1))
        self.hasSound = WaveformResponse.hasSound(isActive: isActive, recentPeak: recentMaxVal)
    }

    func clampedLevel(at index: Int) -> CGFloat {
        guard index >= 0, index < levelsBuffer.count else { return 0 }
        return CGFloat(max(0, min(1, levelsBuffer[index])))
    }

    func suffixLevel(at column: Int, suffixCount: Int) -> CGFloat {
        guard levelsBuffer.count > 0 else { return 0 }
        let count = max(1, min(suffixCount, levelsBuffer.count))
        let start = levelsBuffer.count - count
        let clampedCol = min(count - 1, max(0, column))
        return clampedLevel(at: start + clampedCol)
    }

    func level(at column: Int, count columnCount: Int) -> CGFloat {
        guard columnCount > 1 else { return clampedLevel(at: 0) }
        let progress = CGFloat(column) / CGFloat(columnCount - 1)
        return level(at: progress)
    }

    func level(at progress: CGFloat) -> CGFloat {
        let count = levelsBuffer.count
        guard count > 0 else { return 0 }
        guard count > 1 else { return clampedLevel(at: 0) }

        let clampedProgress = max(0, min(1, progress))
        let scaledIndex = clampedProgress * CGFloat(count - 1)
        let lowerIndex = min(count - 1, max(0, Int(floor(scaledIndex))))
        let upperIndex = min(count - 1, lowerIndex + 1)
        let fraction = scaledIndex - CGFloat(lowerIndex)
        let lowerValue = clampedLevel(at: lowerIndex)
        let upperValue = clampedLevel(at: upperIndex)
        return lowerValue + (upperValue - lowerValue) * fraction
    }
}
