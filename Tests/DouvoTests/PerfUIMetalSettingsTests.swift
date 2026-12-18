import AppKit
import Combine
import MetalKit
import XCTest
@testable import Douvo

@MainActor
final class PerfUIMetalSettingsTests: XCTestCase {
    func testMetalUniformLayoutsAre16ByteAligned() {
        XCTAssertEqual(MemoryLayout<GPTFluidOrbUniforms>.stride, 64)
        XCTAssertEqual(MemoryLayout<GPTFluidOrbUniforms>.stride % 16, 0)
        XCTAssertEqual(MemoryLayout<SiriRibbonUniforms>.stride, 64)
        XCTAssertEqual(MemoryLayout<SiriRibbonUniforms>.stride % 16, 0)
        XCTAssertEqual(MemoryLayout<SiriThinkingUniforms>.stride, 96)
        XCTAssertEqual(MemoryLayout<SiriThinkingUniforms>.stride % 16, 0)
    }

    func testGPTFluidOrbMetalResourcesCachePipelineAndQueue() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }

        let pipelineA = try XCTUnwrap(GPTFluidOrbRenderer.makePipeline(device: device))
        let pipelineB = try XCTUnwrap(GPTFluidOrbRenderer.makePipeline(device: device))
        XCTAssertTrue(pipelineA === pipelineB)

        let queueA = try XCTUnwrap(GPTFluidOrbMetalResources.commandQueue(for: device))
        let queueB = try XCTUnwrap(GPTFluidOrbMetalResources.commandQueue(for: device))
        XCTAssertTrue(queueA === queueB)

        let libraryA = try XCTUnwrap(GPTFluidOrbMetalResources.library(for: device))
        let libraryB = try XCTUnwrap(GPTFluidOrbMetalResources.library(for: device))
        XCTAssertTrue(libraryA === libraryB)
    }

    func testSiriMetalPipelineFactoryCachesPipelinesAndSharesCommandQueue() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }

        let waveA = try XCTUnwrap(
            SiriMetalPipelineFactory.makePipeline(
                device: device,
                fragmentFunctionName: "douvoSiriWaveFragment"
            )
        )
        let waveB = try XCTUnwrap(
            SiriMetalPipelineFactory.makePipeline(
                device: device,
                fragmentFunctionName: "douvoSiriWaveFragment",
                sampleCount: 1
            )
        )
        XCTAssertTrue(waveA === waveB)

        let thinkingA = try XCTUnwrap(
            SiriMetalPipelineFactory.makePipeline(
                device: device,
                fragmentFunctionName: "douvoSiriThinkingFragment"
            )
        )
        let thinkingB = try XCTUnwrap(
            SiriMetalPipelineFactory.makePipeline(
                device: device,
                fragmentFunctionName: "douvoSiriThinkingFragment",
                sampleCount: 1
            )
        )
        XCTAssertTrue(thinkingA === thinkingB)
        XCTAssertFalse(waveA === thinkingA)

        let queueA = try XCTUnwrap(SiriMetalPipelineFactory.commandQueue(for: device))
        let queueB = try XCTUnwrap(SiriMetalPipelineFactory.commandQueue(for: device))
        XCTAssertTrue(queueA === queueB)
    }

    func testMetalViewsUseSampleCountOneAndDismantleCleanly() {
        let device = MTLCreateSystemDefaultDevice()

        let gptView = MTKView(frame: .zero, device: device)
        let gptCoordinator = GPTFluidOrbRenderer()
        GPTFluidOrbView.configureMTKView(gptView, delegate: gptCoordinator, animatesMotion: true)
        XCTAssertEqual(gptView.sampleCount, 1)
        XCTAssertFalse(gptView.isPaused)
        GPTFluidOrbView.dismantleNSView(gptView, coordinator: gptCoordinator)
        XCTAssertTrue(gptView.isPaused)
        XCTAssertNil(gptView.delegate)

        let siriView = MTKView(frame: .zero, device: device)
        let siriCoordinator = SiriRibbonRenderer()
        SiriRibbonView.configureMTKView(siriView, delegate: siriCoordinator, animatesMotion: true)
        XCTAssertEqual(siriView.sampleCount, 1)
        XCTAssertFalse(siriView.isPaused)
        SiriRibbonView.dismantleNSView(siriView, coordinator: siriCoordinator)
        XCTAssertTrue(siriView.isPaused)
        XCTAssertNil(siriView.delegate)

        let thinkingView = MTKView(frame: .zero, device: device)
        let thinkingCoordinator = SiriThinkingRenderer()
        SiriRibbonView.configureMTKView(thinkingView, delegate: thinkingCoordinator, animatesMotion: false)
        XCTAssertEqual(thinkingView.sampleCount, 1)
        XCTAssertTrue(thinkingView.isPaused)
        SiriThinkingView.dismantleNSView(thinkingView, coordinator: thinkingCoordinator)
        XCTAssertTrue(thinkingView.isPaused)
        XCTAssertNil(thinkingView.delegate)
    }

    func testMetalRendererStaticChangeDetectionAvoidsRedundantDraws() {
        let gptRenderer = GPTFluidOrbRenderer()
        _ = gptRenderer.update(activity: 0.4, bands: AudioBandLevels(low: 0.2, mid: 0.3, high: 0.4), isActive: true, isThinking: false, animatesMotion: false)
        XCTAssertFalse(
            gptRenderer.update(activity: 0.4, bands: AudioBandLevels(low: 0.2, mid: 0.3, high: 0.4), isActive: true, isThinking: false, animatesMotion: false)
        )
        XCTAssertTrue(
            gptRenderer.update(activity: 0.6, bands: AudioBandLevels(low: 0.2, mid: 0.3, high: 0.4), isActive: true, isThinking: false, animatesMotion: false)
        )

        let siriRenderer = SiriRibbonRenderer()
        _ = siriRenderer.update(activity: 0.5, bands: AudioBandLevels(low: 0.1, mid: 0.2, high: 0.3), isActive: true, animatesMotion: false)
        XCTAssertFalse(
            siriRenderer.update(activity: 0.5, bands: AudioBandLevels(low: 0.1, mid: 0.2, high: 0.3), isActive: true, animatesMotion: false)
        )
        XCTAssertTrue(
            siriRenderer.update(activity: 0.5, bands: AudioBandLevels(low: 0.4, mid: 0.2, high: 0.3), isActive: true, animatesMotion: false)
        )

        let thinkingRenderer = SiriThinkingRenderer()
        _ = thinkingRenderer.update(animatesMotion: false)
        XCTAssertFalse(thinkingRenderer.update(animatesMotion: false))
        XCTAssertTrue(thinkingRenderer.update(animatesMotion: true))
    }

    func testSiriCPUUniformComputationMatchesExpectedRanges() {
        let wave = SiriRibbonRenderer.makeUniforms(
            resolution: SIMD2<Float>(192, 68),
            time: 1.5,
            activity: 0.7,
            isActive: 1.0,
            resolved: 0.95,
            low: 0.5,
            mid: 0.6,
            high: 0.4,
            wavePhase: 2.3
        )
        XCTAssertGreaterThan(wave.a1, 0)
        XCTAssertGreaterThanOrEqual(wave.a2, wave.a1)
        XCTAssertGreaterThan(wave.aberration, 0)
        XCTAssertGreaterThan(wave.intensity, 0)
        XCTAssertGreaterThan(wave.softnessSq, 0)
        XCTAssertGreaterThan(wave.bandAmount, 0)
        XCTAssertEqual(wave.aspect, 192.0 / 68.0, accuracy: 1e-4)

        let thinking = SiriThinkingRenderer.makeUniforms(
            resolution: SIMD2<Float>(84, 84),
            time: 1.2,
            appear: 1.0,
            speed: 1.0
        )
        let radii = [
            thinking.radii.0, thinking.radii.1, thinking.radii.2,
            thinking.radii.3, thinking.radii.4, thinking.radii.5
        ]
        let centers = [
            thinking.centers.0, thinking.centers.1, thinking.centers.2,
            thinking.centers.3, thinking.centers.4, thinking.centers.5
        ]
        for radius in radii {
            XCTAssertGreaterThan(radius, 0.05)
            XCTAssertLessThan(radius, 0.35)
        }
        for center in centers {
            let dist = hypotf(center.x, center.y)
            XCTAssertGreaterThan(dist, 0.30)
            XCTAssertLessThan(dist, 0.55)
        }
        XCTAssertGreaterThan(thinking.pairBlend, 0)
        XCTAssertGreaterThan(thinking.ringBlend, 0)
    }

    func testAudioMeterStateIsolatesHighFrequencyUpdatesFromAppState() {
        let appState = AppState.makeIsolatedForTesting()
        var appStateChanges = 0
        var meterChanges = 0
        var cancellables: Set<AnyCancellable> = []

        appState.objectWillChange
            .sink { _ in appStateChanges += 1 }
            .store(in: &cancellables)
        appState.audioMeter.objectWillChange
            .sink { _ in meterChanges += 1 }
            .store(in: &cancellables)

        for step in 0..<20 {
            let level = Float(step % 5) * 0.2
            appState.pushAudioLevel(
                level,
                bands: AudioBandLevels(low: level, mid: level * 0.8, high: level * 0.5)
            )
        }

        XCTAssertEqual(appStateChanges, 0, "Pushing audio levels must NOT fire AppState.objectWillChange")
        XCTAssertEqual(meterChanges, 20, "Each pushAudioLevel should fire exactly one AudioMeterState.objectWillChange")
        XCTAssertEqual(appState.audioLevels.count, OverlayAppearanceStore.size.waveformBarCount)

        appState.resetAudioLevels()
        XCTAssertEqual(appStateChanges, 0, "resetAudioLevels must NOT fire AppState.objectWillChange")
        XCTAssertEqual(meterChanges, 21)
        XCTAssertEqual(appState.audioBands, .zero)
        XCTAssertTrue(appState.audioLevels.allSatisfy { $0 == 0 })

        // Verify AppState still publishes non-audio state changes normally.
        appState.transcript = "hello"
        XCTAssertEqual(appStateChanges, 1)
    }

    func testAudioMeterLevelsBufferRingOrderAndWraparound() {
        var buffer = AudioMeterLevelsBuffer(repeating: 0, count: 4)
        for index in 1...10 {
            buffer.push(Float(index))
        }
        XCTAssertEqual(buffer.count, 4)
        XCTAssertEqual(buffer.last, 10)
        XCTAssertEqual(buffer.toArray(), [7, 8, 9, 10])
        XCTAssertEqual(buffer, AudioMeterLevelsBuffer(levels: [7, 8, 9, 10]))
    }

    func testOverlayAppearanceStoreCachesHotReadsAndInvalidatesOnChange() {
        let defaults = UserDefaults.standard
        let originalNoiseFloor = defaults.object(forKey: OverlayAppearanceStore.waveformNoiseFloorKey)
        let originalSize = defaults.object(forKey: OverlayAppearanceStore.sizeKey)
        let originalStyle = defaults.object(forKey: OverlayAppearanceStore.waveformStyleKey)
        let originalIntensity = defaults.object(forKey: OverlayAppearanceStore.animationIntensityKey)

        defer {
            if let originalNoiseFloor {
                defaults.set(originalNoiseFloor, forKey: OverlayAppearanceStore.waveformNoiseFloorKey)
            } else {
                defaults.removeObject(forKey: OverlayAppearanceStore.waveformNoiseFloorKey)
            }
            if let originalSize {
                defaults.set(originalSize, forKey: OverlayAppearanceStore.sizeKey)
            } else {
                defaults.removeObject(forKey: OverlayAppearanceStore.sizeKey)
            }
            if let originalStyle {
                defaults.set(originalStyle, forKey: OverlayAppearanceStore.waveformStyleKey)
            } else {
                defaults.removeObject(forKey: OverlayAppearanceStore.waveformStyleKey)
            }
            if let originalIntensity {
                defaults.set(originalIntensity, forKey: OverlayAppearanceStore.animationIntensityKey)
            } else {
                defaults.removeObject(forKey: OverlayAppearanceStore.animationIntensityKey)
            }
            OverlayAppearanceStore.invalidateCache()
        }

        OverlayAppearanceStore.invalidateCache()
        OverlayAppearanceStore.waveformNoiseFloor = 0.25
        OverlayAppearanceStore.size = .medium
        OverlayAppearanceStore.waveformStyle = .siri
        OverlayAppearanceStore.animationIntensity = .reduced

        // Warm all properties
        _ = OverlayAppearanceStore.waveformNoiseFloor
        _ = OverlayAppearanceStore.size
        _ = OverlayAppearanceStore.waveformStyle
        _ = OverlayAppearanceStore.animationIntensity
        _ = OverlayAppearanceStore.surfaceOpacity
        _ = OverlayAppearanceStore.showsCancelControl
        _ = OverlayAppearanceStore.showsSubmitControl
        _ = OverlayAppearanceStore.showsBorderLight

        let baselineLoads = OverlayAppearanceStore.cacheLoadCountForTesting
        for _ in 0..<250 {
            XCTAssertEqual(OverlayAppearanceStore.waveformNoiseFloor, 0.25, accuracy: 1e-6)
            XCTAssertEqual(OverlayAppearanceStore.size, .medium)
            XCTAssertEqual(OverlayAppearanceStore.waveformStyle, .siri)
            XCTAssertEqual(OverlayAppearanceStore.animationIntensity, .reduced)
        }
        XCTAssertEqual(
            OverlayAppearanceStore.cacheLoadCountForTesting,
            baselineLoads,
            "Hot reads should be served from memory without hitting UserDefaults"
        )

        // Direct UserDefaults mutation should invalidate the cache via UserDefaults.didChangeNotification.
        defaults.set(0.35, forKey: OverlayAppearanceStore.waveformNoiseFloorKey)
        XCTAssertEqual(OverlayAppearanceStore.waveformNoiseFloor, 0.35, accuracy: 1e-6)
    }

    func testParticleOrbThinkingViewPrecomputesUnitFibonacciSpherePoints() {
        let points = ParticleOrbThinkingView.unitSpherePoints
        XCTAssertEqual(points.count, ParticleOrbThinkingView.dotCount)
        XCTAssertEqual(points.count, 56)

        for point in points {
            XCTAssertTrue(point.x.isFinite && point.y.isFinite && point.z.isFinite)
            let length = sqrtf(point.x * point.x + point.y * point.y + point.z * point.z)
            XCTAssertEqual(length, 1.0, accuracy: 1e-4)
        }
        XCTAssertEqual(points.first?.y ?? 0, 1.0, accuracy: 1e-5)
        XCTAssertEqual(points.last?.y ?? 0, -1.0, accuracy: 1e-5)
    }
}
