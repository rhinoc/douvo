import AppKit
import MetalKit
import QuartzCore
import SwiftUI

struct SiriRibbonView: NSViewRepresentable {
    let activity: CGFloat
    var bands: AudioBandLevels = .zero
    let isActive: Bool
    let animatesMotion: Bool

    func makeCoordinator() -> SiriRibbonRenderer {
        SiriRibbonRenderer()
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.isPaused = !animatesMotion
        view.preferredFramesPerSecond = 60
        view.autoResizeDrawable = true
        view.sampleCount = 4
        Self.configureTransparentLayer(for: view)
        context.coordinator.update(
            activity: activity,
            bands: bands,
            isActive: isActive,
            animatesMotion: animatesMotion
        )
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.update(
            activity: activity,
            bands: bands,
            isActive: isActive,
            animatesMotion: animatesMotion
        )
        view.isPaused = !animatesMotion
        if !animatesMotion {
            view.draw()
        }
    }

    static func configureTransparentLayer(for view: MTKView) {
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        (view.layer as? CAMetalLayer)?.isOpaque = false
    }
}

struct SiriThinkingView: NSViewRepresentable {
    let animatesMotion: Bool

    func makeCoordinator() -> SiriThinkingRenderer {
        SiriThinkingRenderer()
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.isPaused = !animatesMotion
        view.preferredFramesPerSecond = 60
        view.autoResizeDrawable = true
        view.sampleCount = 4
        SiriRibbonView.configureTransparentLayer(for: view)
        context.coordinator.update(animatesMotion: animatesMotion)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.update(animatesMotion: animatesMotion)
        view.isPaused = !animatesMotion
        if !animatesMotion {
            view.draw()
        }
    }
}

struct SiriRibbonUniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var activity: Float
    var isActive: Float
    var resolved: Float
    var low: Float
    var mid: Float
    var high: Float
    var wavePhase: Float
}

struct SiriThinkingUniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var appear: Float
    var speed: Float
    var padding: Float = 0
}

enum SiriMetalPipelineFactory {
    private final class LibraryCache: @unchecked Sendable {
        private let lock = NSLock()
        private var deviceID: UInt64?
        private var library: MTLLibrary?

        func library(for device: MTLDevice) -> MTLLibrary? {
            lock.lock()
            defer { lock.unlock() }
            if deviceID == device.registryID, let library {
                return library
            }
            guard
                let sourceURL = DouvoResourceLocator.url(forResource: "SiriRibbonShaders", withExtension: "metal"),
                let source = try? String(contentsOf: sourceURL, encoding: .utf8),
                let compiled = try? device.makeLibrary(source: source, options: nil)
            else {
                return nil
            }
            deviceID = device.registryID
            library = compiled
            return compiled
        }
    }

    private static let cache = LibraryCache()

    static func makeLibrary(device: MTLDevice) -> MTLLibrary? {
        cache.library(for: device)
    }

    static func makePipeline(
        device: MTLDevice?,
        fragmentFunctionName: String,
        sampleCount: Int = 4
    ) -> MTLRenderPipelineState? {
        guard
            let device,
            let library = makeLibrary(device: device),
            let vertexFunction = library.makeFunction(name: "douvoSiriFullscreenVertex"),
            let fragmentFunction = library.makeFunction(name: fragmentFunctionName)
        else {
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.rasterSampleCount = sampleCount
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }
}

final class SiriRibbonRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice?

    private let commandQueue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?
    private let startTime = CACurrentMediaTime()
    private var lastFrameTime: CFTimeInterval?

    private var targetActivity: Float = 0
    private var targetBands: AudioBandLevels = .zero
    private var targetIsActive: Float = 0
    private var animatesMotion = true

    private var smoothedActivity: Float = 0
    private var smoothedLow: Float = 0
    private var smoothedMid: Float = 0
    private var smoothedHigh: Float = 0
    private var smoothedResolved: Float = 0.22
    private var smoothedIsActive: Float = 0
    private var wavePhase: Float = 0

    override init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        self.commandQueue = device?.makeCommandQueue()
        self.pipeline = SiriMetalPipelineFactory.makePipeline(
            device: device,
            fragmentFunctionName: "douvoSiriWaveFragment"
        )
        super.init()
    }

    func update(
        activity: CGFloat,
        bands: AudioBandLevels,
        isActive: Bool,
        animatesMotion: Bool
    ) {
        let clampedActivity = Float(max(0, min(1, activity)))
        self.targetActivity = clampedActivity
        if bands == .zero, clampedActivity > 0.001 {
            self.targetBands = AudioBandLevels.synthesized(from: clampedActivity)
        } else {
            self.targetBands = bands
        }
        self.targetIsActive = isActive ? 1 : 0
        self.animatesMotion = animatesMotion
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard
            let pipeline,
            let commandQueue,
            let drawable = view.currentDrawable,
            let renderPassDescriptor = view.currentRenderPassDescriptor,
            let commandBuffer = commandQueue.makeCommandBuffer(),
            let commandEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor)
        else {
            return
        }

        let now = CACurrentMediaTime()
        let rawDT = lastFrameTime.map { now - $0 } ?? (1.0 / 60.0)
        lastFrameTime = now
        let dt = Float(max(1.0 / 240.0, min(0.05, rawDT)))
        let elapsed = Float(now - startTime)

        var uniforms: SiriRibbonUniforms
        if animatesMotion {
            let targetResolved: Float = targetIsActive > 0.5
                ? max(0.72, min(1.0, 0.78 + targetActivity * 0.35))
                : 0.16
            smoothedActivity = Self.damp(smoothedActivity, to: targetActivity, attackRate: 18, releaseRate: 7, dt: dt)
            smoothedLow = Self.damp(smoothedLow, to: targetBands.low, attackRate: 20, releaseRate: 8, dt: dt)
            smoothedMid = Self.damp(smoothedMid, to: targetBands.mid, attackRate: 22, releaseRate: 9, dt: dt)
            smoothedHigh = Self.damp(smoothedHigh, to: targetBands.high, attackRate: 24, releaseRate: 10, dt: dt)
            smoothedIsActive = Self.damp(smoothedIsActive, to: targetIsActive, attackRate: 14, releaseRate: 5, dt: dt)
            smoothedResolved = Self.damp(smoothedResolved, to: targetResolved, attackRate: 11, releaseRate: 3.4, dt: dt)

            let speed: Float = 1.65 + smoothedActivity * 2.1 + smoothedMid * 0.85
            wavePhase = (wavePhase + dt * speed).truncatingRemainder(dividingBy: 20 * .pi)

            uniforms = SiriRibbonUniforms(
                resolution: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
                time: elapsed,
                activity: smoothedActivity,
                isActive: smoothedIsActive,
                resolved: smoothedResolved,
                low: smoothedLow,
                mid: smoothedMid,
                high: smoothedHigh,
                wavePhase: wavePhase
            )
        } else {
            let staticResolved: Float = targetIsActive > 0.5 ? 1.0 : 0.22
            uniforms = SiriRibbonUniforms(
                resolution: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
                time: 0,
                activity: targetActivity,
                isActive: targetIsActive,
                resolved: staticResolved,
                low: targetBands.low,
                mid: targetBands.mid,
                high: targetBands.high,
                wavePhase: 0.8
            )
        }

        commandEncoder.setRenderPipelineState(pipeline)
        commandEncoder.setFragmentBytes(
            &uniforms,
            length: MemoryLayout<SiriRibbonUniforms>.stride,
            index: 0
        )
        commandEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        commandEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private static func damp(
        _ current: Float,
        to target: Float,
        attackRate: Float,
        releaseRate: Float,
        dt: Float
    ) -> Float {
        let rate = target > current ? attackRate : releaseRate
        let factor = 1 - exp(-dt * rate)
        return current + (target - current) * factor
    }
}

final class SiriThinkingRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice?

    private let commandQueue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?
    private let startTime = CACurrentMediaTime()
    private var animatesMotion = true

    override init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        self.commandQueue = device?.makeCommandQueue()
        self.pipeline = SiriMetalPipelineFactory.makePipeline(
            device: device,
            fragmentFunctionName: "douvoSiriThinkingFragment"
        )
        super.init()
    }

    func update(animatesMotion: Bool) {
        self.animatesMotion = animatesMotion
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard
            let pipeline,
            let commandQueue,
            let drawable = view.currentDrawable,
            let renderPassDescriptor = view.currentRenderPassDescriptor,
            let commandBuffer = commandQueue.makeCommandBuffer(),
            let commandEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor)
        else {
            return
        }

        let elapsed = Float(CACurrentMediaTime() - startTime)
        let appear = animatesMotion ? min(1.0, elapsed / 0.42) : 1.0
        var uniforms = SiriThinkingUniforms(
            resolution: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            time: animatesMotion ? elapsed : 0.65,
            appear: appear,
            speed: animatesMotion ? 1.0 : 0.0
        )

        commandEncoder.setRenderPipelineState(pipeline)
        commandEncoder.setFragmentBytes(
            &uniforms,
            length: MemoryLayout<SiriThinkingUniforms>.stride,
            index: 0
        )
        commandEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        commandEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
