import AppKit
import MetalKit
import QuartzCore
import SwiftUI

struct GPTFluidOrbView: NSViewRepresentable {
    let activity: CGFloat
    let bands: AudioBandLevels
    let isActive: Bool
    let isThinking: Bool
    let animatesMotion: Bool

    init(
        activity: CGFloat,
        bands: AudioBandLevels = .zero,
        isActive: Bool,
        isThinking: Bool = false,
        animatesMotion: Bool
    ) {
        self.activity = activity
        self.bands = bands
        self.isActive = isActive
        self.isThinking = isThinking
        self.animatesMotion = animatesMotion
    }

    func makeCoordinator() -> GPTFluidOrbRenderer {
        GPTFluidOrbRenderer()
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        Self.configureMTKView(view, delegate: context.coordinator, animatesMotion: animatesMotion)
        context.coordinator.update(
            activity: activity,
            bands: bands,
            isActive: isActive,
            isThinking: isThinking,
            animatesMotion: animatesMotion
        )
        return view
    }

    static func configureMTKView(_ view: MTKView, delegate: MTKViewDelegate, animatesMotion: Bool) {
        view.delegate = delegate
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.isPaused = !animatesMotion
        view.preferredFramesPerSecond = 60
        view.autoResizeDrawable = true
        view.sampleCount = 1
        configureTransparentLayer(for: view)
    }

    func updateNSView(_ view: MTKView, context: Context) {
        let changed = context.coordinator.update(
            activity: activity,
            bands: bands,
            isActive: isActive,
            isThinking: isThinking,
            animatesMotion: animatesMotion
        )
        view.isPaused = !animatesMotion
        if !animatesMotion, changed || !context.coordinator.hasDrawnStaticFrame {
            view.draw()
        }
    }

    static func dismantleNSView(_ view: MTKView, coordinator: GPTFluidOrbRenderer) {
        view.isPaused = true
        view.delegate = nil
        view.releaseDrawables()
    }

    static func configureTransparentLayer(for view: MTKView) {
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        (view.layer as? CAMetalLayer)?.isOpaque = false
    }
}

struct GPTFluidOrbUniforms {
    var resolution: SIMD2<Float>
    var flow1: SIMD2<Float>
    var flow2: SIMD2<Float>
    var time: Float
    var phase: Float
    var activity: Float
    var lowBand: Float
    var midBand: Float
    var highBand: Float
    var isActive: Float
    var isThinking: Float
    var rotCos: Float
    var rotSin: Float
}

enum GPTFluidOrbMetalResources {
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var defaultDevice: MTLDevice?
        private var resolvedDefaultDevice = false
        private var commandQueues: [UInt64: MTLCommandQueue] = [:]
        private var libraries: [UInt64: MTLLibrary] = [:]
        private var pipelines: [UInt64: MTLRenderPipelineState] = [:]

        func sharedDevice() -> MTLDevice? {
            lock.lock()
            defer { lock.unlock() }
            if !resolvedDefaultDevice {
                defaultDevice = MTLCreateSystemDefaultDevice()
                resolvedDefaultDevice = true
            }
            return defaultDevice
        }

        func commandQueue(for device: MTLDevice) -> MTLCommandQueue? {
            lock.lock()
            defer { lock.unlock() }
            let key = device.registryID
            if let existing = commandQueues[key] {
                return existing
            }
            guard let queue = device.makeCommandQueue() else {
                return nil
            }
            commandQueues[key] = queue
            return queue
        }

        func library(for device: MTLDevice) -> MTLLibrary? {
            lock.lock()
            defer { lock.unlock() }
            return unlockedLibrary(for: device)
        }

        func pipeline(for device: MTLDevice) -> MTLRenderPipelineState? {
            lock.lock()
            defer { lock.unlock() }
            let key = device.registryID
            if let existing = pipelines[key] {
                return existing
            }
            guard
                let library = unlockedLibrary(for: device),
                let vertexFunction = library.makeFunction(name: "douvoGPTFullscreenVertex"),
                let fragmentFunction = library.makeFunction(name: "douvoGPTOrbFragment")
            else {
                return nil
            }

            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            descriptor.rasterSampleCount = 1
            descriptor.colorAttachments[0].isBlendingEnabled = true
            descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

            guard let compiled = try? device.makeRenderPipelineState(descriptor: descriptor) else {
                return nil
            }
            pipelines[key] = compiled
            return compiled
        }

        private func unlockedLibrary(for device: MTLDevice) -> MTLLibrary? {
            let key = device.registryID
            if let existing = libraries[key] {
                return existing
            }
            guard
                let sourceURL = DouvoResourceLocator.url(forResource: "GPTFluidOrbShaders", withExtension: "metal"),
                let source = try? String(contentsOf: sourceURL, encoding: .utf8),
                let compiled = try? device.makeLibrary(source: source, options: nil)
            else {
                return nil
            }
            libraries[key] = compiled
            return compiled
        }
    }

    private static let cache = Cache()

    static func sharedDevice() -> MTLDevice? {
        cache.sharedDevice()
    }

    static func commandQueue(for device: MTLDevice?) -> MTLCommandQueue? {
        guard let device else { return nil }
        return cache.commandQueue(for: device)
    }

    static func library(for device: MTLDevice?) -> MTLLibrary? {
        guard let device else { return nil }
        return cache.library(for: device)
    }

    static func pipeline(for device: MTLDevice?) -> MTLRenderPipelineState? {
        guard let device else { return nil }
        return cache.pipeline(for: device)
    }
}

final class GPTFluidOrbRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice?

    private let commandQueue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?
    private let startTime = CACurrentMediaTime()
    private var lastFrameTime: CFTimeInterval?
    private var phase: Float = 0

    private var targetActivity: Float = 0
    private var targetBands: AudioBandLevels = .zero
    private var targetIsActive: Float = 0
    private var targetIsThinking: Float = 0
    private var animatesMotion = true
    private(set) var hasDrawnStaticFrame = false

    private var smoothedActivity: Float = 0
    private var smoothedLow: Float = 0
    private var smoothedMid: Float = 0
    private var smoothedHigh: Float = 0
    private var smoothedThinking: Float = 0

    override init() {
        let device = GPTFluidOrbMetalResources.sharedDevice()
        self.device = device
        self.commandQueue = GPTFluidOrbMetalResources.commandQueue(for: device)
        self.pipeline = GPTFluidOrbMetalResources.pipeline(for: device)
        super.init()
    }

    @discardableResult
    func update(
        activity: CGFloat,
        bands: AudioBandLevels,
        isActive: Bool,
        isThinking: Bool,
        animatesMotion: Bool = true
    ) -> Bool {
        let nextActivity = Float(max(0, min(1, activity)))
        let nextIsActive: Float = isActive ? 1 : 0
        let nextIsThinking: Float = isThinking ? 1 : 0
        let changed = abs(nextActivity - targetActivity) > 1e-4
            || bands != targetBands
            || nextIsActive != targetIsActive
            || nextIsThinking != targetIsThinking
            || animatesMotion != self.animatesMotion

        targetActivity = nextActivity
        targetBands = bands
        targetIsActive = nextIsActive
        targetIsThinking = nextIsThinking
        if animatesMotion {
            hasDrawnStaticFrame = false
        } else if changed {
            hasDrawnStaticFrame = false
        }
        self.animatesMotion = animatesMotion
        return changed
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard !animatesMotion else { return }
        hasDrawnStaticFrame = false
        if size.width > 0, size.height > 0 {
            view.draw()
        }
    }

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
        let effectiveActivity: Float
        let lowBand: Float
        let midBand: Float
        let highBand: Float
        let thinking: Float
        let currentPhase: Float
        let elapsed: Float

        if animatesMotion {
            let dt: Float
            if let lastFrameTime {
                dt = Float(max(1.0 / 240.0, min(0.05, now - lastFrameTime)))
            } else {
                dt = 1.0 / 60.0
            }
            lastFrameTime = now

            let actTau: Float = targetActivity > smoothedActivity ? 0.045 : 0.14
            smoothedActivity += (targetActivity - smoothedActivity) * (1 - exp(-dt / actTau))
            smoothedLow += (targetBands.low - smoothedLow) * (1 - exp(-dt / 0.08))
            smoothedMid += (targetBands.mid - smoothedMid) * (1 - exp(-dt / 0.08))
            smoothedHigh += (targetBands.high - smoothedHigh) * (1 - exp(-dt / 0.07))
            smoothedThinking += (targetIsThinking - smoothedThinking) * (1 - exp(-dt / 0.16))

            effectiveActivity = smoothedActivity * (1 - smoothedThinking * 0.7)
            phase += dt * (0.95 + effectiveActivity * 2.2 + smoothedThinking * 0.45)
            if phase > 10_000 {
                phase.formTruncatingRemainder(dividingBy: Float.pi * 2)
            }
            lowBand = smoothedLow * (1 - smoothedThinking)
            midBand = smoothedMid * (1 - smoothedThinking)
            highBand = smoothedHigh * (1 - smoothedThinking)
            thinking = smoothedThinking
            currentPhase = phase
            elapsed = Float(now - startTime)
        } else {
            lastFrameTime = nil
            thinking = targetIsThinking
            effectiveActivity = targetActivity * (1 - thinking * 0.7)
            lowBand = targetBands.low * (1 - thinking)
            midBand = targetBands.mid * (1 - thinking)
            highBand = targetBands.high * (1 - thinking)
            currentPhase = 0.4
            elapsed = 0
        }

        let clampedThinking = max(0, min(1, thinking))
        let rotAng = sinf(currentPhase * 0.22) * 0.06 * (1 - clampedThinking)
            + sinf(currentPhase * 0.35) * 0.22 * clampedThinking
        let rotCos = cosf(rotAng)
        let rotSin = sinf(rotAng)
        let flow1 = SIMD2<Float>(-currentPhase * 0.20, -sinf(currentPhase * 0.32) * 0.10)
        let flow2 = SIMD2<Float>(currentPhase * 0.13 + 2.4, cosf(currentPhase * 0.26) * 0.08)

        var uniforms = GPTFluidOrbUniforms(
            resolution: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            flow1: flow1,
            flow2: flow2,
            time: elapsed,
            phase: currentPhase,
            activity: effectiveActivity,
            lowBand: lowBand,
            midBand: midBand,
            highBand: highBand,
            isActive: targetIsActive,
            isThinking: clampedThinking,
            rotCos: rotCos,
            rotSin: rotSin
        )

        commandEncoder.setRenderPipelineState(pipeline)
        commandEncoder.setFragmentBytes(
            &uniforms,
            length: MemoryLayout<GPTFluidOrbUniforms>.stride,
            index: 0
        )
        commandEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        commandEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()

        if !animatesMotion {
            hasDrawnStaticFrame = true
        }
    }

    static func makePipeline(device: MTLDevice?) -> MTLRenderPipelineState? {
        GPTFluidOrbMetalResources.pipeline(for: device)
    }
}
