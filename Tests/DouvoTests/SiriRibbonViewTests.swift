import AppKit
import MetalKit
import XCTest
@testable import Douvo

@MainActor
final class SiriRibbonViewTests: XCTestCase {
    func testLegacyRibbonStyleMapsToSiri() {
        XCTAssertEqual(OverlayAppearanceStore.WaveformStyle(rawValue: "ribbon"), .siri)
        XCTAssertEqual(OverlayAppearanceStore.WaveformStyle(rawValue: "siri"), .siri)
        XCTAssertEqual(OverlayAppearanceStore.WaveformStyle.siri.displayName, "Siri")
    }

    func testGPTStyleIsAvailable() {
        XCTAssertEqual(OverlayAppearanceStore.WaveformStyle.gpt.displayName, "GPT")
        XCTAssertTrue(OverlayAppearanceStore.WaveformStyle.allCases.contains(.gpt))
    }

    func testParticlesStyleIsAvailable() {
        XCTAssertEqual(OverlayAppearanceStore.WaveformStyle(rawValue: "particles"), .particles)
        XCTAssertEqual(OverlayAppearanceStore.WaveformStyle(rawValue: "helix"), .particles)
        XCTAssertTrue(OverlayAppearanceStore.WaveformStyle.allCases.contains(.particles))
    }

    func testMetalLayerIsTransparent() {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())

        SiriRibbonView.configureTransparentLayer(for: view)

        XCTAssertFalse(view.layer?.isOpaque ?? true)
        XCTAssertEqual(view.layer?.backgroundColor, NSColor.clear.cgColor)
    }

    func testShaderResourcesAreResolvableWithoutBundleModule() {
        XCTAssertNotNil(
            DouvoResourceLocator.url(forResource: "SiriRibbonShaders", withExtension: "metal")
        )
        XCTAssertNotNil(
            DouvoResourceLocator.url(forResource: "GPTFluidOrbShaders", withExtension: "metal")
        )
    }

    func testSiriWaveAndThinkingMetalPipelinesCompile() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        XCTAssertNotNil(
            SiriMetalPipelineFactory.makePipeline(
                device: device,
                fragmentFunctionName: "douvoSiriWaveFragment"
            )
        )
        XCTAssertNotNil(
            SiriMetalPipelineFactory.makePipeline(
                device: device,
                fragmentFunctionName: "douvoSiriThinkingFragment"
            )
        )
        XCTAssertEqual(MemoryLayout<SiriRibbonUniforms>.stride, 64)
        XCTAssertEqual(MemoryLayout<SiriRibbonUniforms>.stride % 16, 0)
        XCTAssertEqual(MemoryLayout<SiriThinkingUniforms>.stride, 96)
        XCTAssertEqual(MemoryLayout<SiriThinkingUniforms>.stride % 16, 0)
        XCTAssertNotNil(GPTFluidOrbRenderer.makePipeline(device: device))
        XCTAssertEqual(MemoryLayout<GPTFluidOrbUniforms>.stride, 64)
        XCTAssertEqual(MemoryLayout<GPTFluidOrbUniforms>.stride % 16, 0)
    }

    func testAudioBandAnalyzerSeparatesLowMidAndHighFrequencies() {
        func sineSamples(frequencyHz: Float, count: Int = 1024, sampleRate: Float = 16_000) -> [Float] {
            (0..<count).map { index in
                0.25 * sinf(2 * .pi * frequencyHz * Float(index) / sampleRate)
            }
        }

        var lowAnalyzer = AudioBandAnalyzer()
        _ = lowAnalyzer.analyze(sineSamples(frequencyHz: 140))
        let lowBands = lowAnalyzer.analyze(sineSamples(frequencyHz: 140))
        XCTAssertGreaterThan(lowBands.low, lowBands.high)

        var midAnalyzer = AudioBandAnalyzer()
        _ = midAnalyzer.analyze(sineSamples(frequencyHz: 1_000))
        let midBands = midAnalyzer.analyze(sineSamples(frequencyHz: 1_000))
        XCTAssertGreaterThan(midBands.mid, lowBands.mid * 0.5)
        XCTAssertGreaterThan(midBands.mid, 0.2)

        var highAnalyzer = AudioBandAnalyzer()
        _ = highAnalyzer.analyze(sineSamples(frequencyHz: 5_000))
        let highBands = highAnalyzer.analyze(sineSamples(frequencyHz: 5_000))
        XCTAssertGreaterThan(highBands.high, highBands.low)
    }
}
