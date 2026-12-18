import Foundation
import CoreGraphics

enum OverlayAppearanceStore {
    enum AnimationIntensity: String, CaseIterable, Identifiable {
        case none
        case reduced
        case normal

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .none:
                L10n.text(en: "None", zh: "无")
            case .reduced:
                L10n.text(en: "Reduced", zh: "降低")
            case .normal:
                L10n.text(en: "Normal", zh: "正常")
            }
        }

        var allowsOpacityAnimation: Bool {
            self != .none
        }

        var allowsMotionAnimation: Bool {
            self == .normal
        }
    }

    enum WaveformStyle: String, CaseIterable, Identifiable {
        case capsules
        case dots
        case particles
        case siri
        case gpt

        var id: String { rawValue }

        init?(rawValue: String) {
            switch rawValue {
            case "ribbon", "siri":
                self = .siri
            case "capsules":
                self = .capsules
            case "dots":
                self = .dots
            case "particles", "helix":
                self = .particles
            case "gpt":
                self = .gpt
            default:
                return nil
            }
        }

        var displayName: String {
            switch self {
            case .capsules:
                L10n.text(en: "Bars", zh: "条形")
            case .dots:
                L10n.text(en: "Dots", zh: "点阵")
            case .particles:
                L10n.text(en: "Helix", zh: "粒子")
            case .siri:
                "Siri"
            case .gpt:
                "GPT"
            }
        }
    }

    enum Size: String, CaseIterable, Identifiable {
        case small
        case medium
        case large

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .small:
                L10n.text(en: "Small", zh: "小")
            case .medium:
                L10n.text(en: "Medium", zh: "中")
            case .large:
                L10n.text(en: "Large", zh: "大")
            }
        }

        var pillWidth: CGFloat {
            switch self {
            case .small:
                58
            case .medium:
                76
            case .large:
                96
            }
        }

        var pillHeight: CGFloat {
            switch self {
            case .small:
                34
            case .medium:
                38
            case .large:
                42
            }
        }

        var controlButtonSize: CGFloat {
            switch self {
            case .small:
                20
            case .medium:
                22
            case .large:
                24
            }
        }

        var controlGap: CGFloat {
            switch self {
            case .small:
                6
            case .medium:
                7
            case .large:
                8
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .small:
                7
            case .medium:
                8
            case .large:
                9
            }
        }

        var waveformBarWidth: CGFloat {
            switch self {
            case .small:
                1
            case .medium:
                2
            case .large:
                2
            }
        }

        var waveformBarCount: Int {
            switch self {
            case .small:
                20
            case .medium:
                20
            case .large:
                24
            }
        }
    }

    static let showCancelControlKey = "overlayShowCancelControl"
    static let showSubmitControlKey = "overlayShowSubmitControl"
    static let showBorderLightKey = "overlayShowBorderLight"
    static let sizeKey = "overlaySize"
    static let waveformStyleKey = "overlayWaveformStyle"
    static let waveformNoiseFloorKey = "overlayWaveformNoiseFloor"
    static let animationIntensityKey = "overlayAnimationIntensity"
    static let surfaceOpacityKey = "overlaySurfaceOpacity"

    static let defaultWaveformNoiseFloor: Double = 0.2
    static let waveformNoiseFloorRange: ClosedRange<Double> = 0.05...0.45
    static let defaultSurfaceOpacity: Double = 0.9
    static let surfaceOpacityRange: ClosedRange<Double> = 0.35...0.9

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var showsCancelControl: Bool?
        private var showsSubmitControl: Bool?
        private var showsBorderLight: Bool?
        private var size: Size?
        private var waveformNoiseFloor: Double?
        private var waveformStyle: WaveformStyle?
        private var animationIntensity: AnimationIntensity?
        private var surfaceOpacity: Double?
        private var loadCount: Int = 0
        private var observer: NSObjectProtocol?

        init() {
            observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.invalidate()
            }
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func invalidate() {
            lock.lock()
            showsCancelControl = nil
            showsSubmitControl = nil
            showsBorderLight = nil
            size = nil
            waveformNoiseFloor = nil
            waveformStyle = nil
            animationIntensity = nil
            surfaceOpacity = nil
            lock.unlock()
        }

        var cacheLoadCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return loadCount
        }

        func getShowsCancelControl() -> Bool {
            lock.lock()
            if let cached = showsCancelControl {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let defaults = UserDefaults.standard
            let value = defaults.object(forKey: showCancelControlKey) == nil
                ? true
                : defaults.bool(forKey: showCancelControlKey)

            lock.lock()
            showsCancelControl = value
            loadCount += 1
            lock.unlock()
            return value
        }

        func setShowsCancelControl(_ value: Bool) {
            UserDefaults.standard.set(value, forKey: showCancelControlKey)
            lock.lock()
            showsCancelControl = value
            lock.unlock()
        }

        func getShowsSubmitControl() -> Bool {
            lock.lock()
            if let cached = showsSubmitControl {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let defaults = UserDefaults.standard
            let value = defaults.object(forKey: showSubmitControlKey) == nil
                ? true
                : defaults.bool(forKey: showSubmitControlKey)

            lock.lock()
            showsSubmitControl = value
            loadCount += 1
            lock.unlock()
            return value
        }

        func setShowsSubmitControl(_ value: Bool) {
            UserDefaults.standard.set(value, forKey: showSubmitControlKey)
            lock.lock()
            showsSubmitControl = value
            lock.unlock()
        }

        func getSize() -> Size {
            lock.lock()
            if let cached = size {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let value: Size
            if let rawValue = UserDefaults.standard.string(forKey: sizeKey),
               let parsed = Size(rawValue: rawValue) {
                value = parsed
            } else {
                value = .large
            }

            lock.lock()
            size = value
            loadCount += 1
            lock.unlock()
            return value
        }

        func setSize(_ value: Size) {
            UserDefaults.standard.set(value.rawValue, forKey: sizeKey)
            lock.lock()
            size = value
            lock.unlock()
        }

        func getWaveformNoiseFloor() -> Double {
            lock.lock()
            if let cached = waveformNoiseFloor {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let defaults = UserDefaults.standard
            let value: Double
            if defaults.object(forKey: waveformNoiseFloorKey) == nil {
                value = defaultWaveformNoiseFloor
            } else {
                let raw = defaults.double(forKey: waveformNoiseFloorKey)
                value = min(waveformNoiseFloorRange.upperBound, max(waveformNoiseFloorRange.lowerBound, raw))
            }

            lock.lock()
            waveformNoiseFloor = value
            loadCount += 1
            lock.unlock()
            return value
        }

        func setWaveformNoiseFloor(_ newValue: Double) {
            let value = min(waveformNoiseFloorRange.upperBound, max(waveformNoiseFloorRange.lowerBound, newValue))
            UserDefaults.standard.set(value, forKey: waveformNoiseFloorKey)
            lock.lock()
            waveformNoiseFloor = value
            lock.unlock()
        }

        func getWaveformStyle() -> WaveformStyle {
            lock.lock()
            if let cached = waveformStyle {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let value: WaveformStyle
            if let rawValue = UserDefaults.standard.string(forKey: waveformStyleKey),
               let parsed = WaveformStyle(rawValue: rawValue) {
                value = parsed
            } else {
                value = .capsules
            }

            lock.lock()
            waveformStyle = value
            loadCount += 1
            lock.unlock()
            return value
        }

        func setWaveformStyle(_ value: WaveformStyle) {
            UserDefaults.standard.set(value.rawValue, forKey: waveformStyleKey)
            lock.lock()
            waveformStyle = value
            lock.unlock()
        }

        func getAnimationIntensity() -> AnimationIntensity {
            lock.lock()
            if let cached = animationIntensity {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let value: AnimationIntensity
            if let rawValue = UserDefaults.standard.string(forKey: animationIntensityKey),
               let parsed = AnimationIntensity(rawValue: rawValue) {
                value = parsed
            } else {
                value = .normal
            }

            lock.lock()
            animationIntensity = value
            loadCount += 1
            lock.unlock()
            return value
        }

        func setAnimationIntensity(_ value: AnimationIntensity) {
            UserDefaults.standard.set(value.rawValue, forKey: animationIntensityKey)
            lock.lock()
            animationIntensity = value
            lock.unlock()
        }

        func getSurfaceOpacity() -> Double {
            lock.lock()
            if let cached = surfaceOpacity {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let defaults = UserDefaults.standard
            let value: Double
            if defaults.object(forKey: surfaceOpacityKey) == nil {
                value = defaultSurfaceOpacity
            } else {
                let raw = defaults.double(forKey: surfaceOpacityKey)
                value = min(surfaceOpacityRange.upperBound, max(surfaceOpacityRange.lowerBound, raw))
            }

            lock.lock()
            surfaceOpacity = value
            loadCount += 1
            lock.unlock()
            return value
        }

        func setSurfaceOpacity(_ newValue: Double) {
            let value = min(surfaceOpacityRange.upperBound, max(surfaceOpacityRange.lowerBound, newValue))
            UserDefaults.standard.set(value, forKey: surfaceOpacityKey)
            lock.lock()
            surfaceOpacity = value
            lock.unlock()
        }

        func getShowsBorderLight() -> Bool {
            lock.lock()
            if let cached = showsBorderLight {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let defaults = UserDefaults.standard
            let value = defaults.object(forKey: showBorderLightKey) == nil
                ? true
                : defaults.bool(forKey: showBorderLightKey)

            lock.lock()
            showsBorderLight = value
            loadCount += 1
            lock.unlock()
            return value
        }

        func setShowsBorderLight(_ value: Bool) {
            UserDefaults.standard.set(value, forKey: showBorderLightKey)
            lock.lock()
            showsBorderLight = value
            lock.unlock()
        }
    }

    private static let cache = Cache()

    static var cacheLoadCountForTesting: Int {
        cache.cacheLoadCount
    }

    static func invalidateCache() {
        cache.invalidate()
    }

    static var showsCancelControl: Bool {
        get { cache.getShowsCancelControl() }
        set { cache.setShowsCancelControl(newValue) }
    }

    static var showsSubmitControl: Bool {
        get { cache.getShowsSubmitControl() }
        set { cache.setShowsSubmitControl(newValue) }
    }

    static var size: Size {
        get { cache.getSize() }
        set { cache.setSize(newValue) }
    }

    static var waveformNoiseFloor: Double {
        get { cache.getWaveformNoiseFloor() }
        set { cache.setWaveformNoiseFloor(newValue) }
    }

    static var waveformStyle: WaveformStyle {
        get { cache.getWaveformStyle() }
        set { cache.setWaveformStyle(newValue) }
    }

    static var animationIntensity: AnimationIntensity {
        get { cache.getAnimationIntensity() }
        set { cache.setAnimationIntensity(newValue) }
    }

    static var surfaceOpacity: Double {
        get { cache.getSurfaceOpacity() }
        set { cache.setSurfaceOpacity(newValue) }
    }

    static var showsBorderLight: Bool {
        get { cache.getShowsBorderLight() }
        set { cache.setShowsBorderLight(newValue) }
    }
}
