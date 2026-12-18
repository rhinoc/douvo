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
        Self.configureMTKView(view, delegate: context.coordinator, animatesMotion: animatesMotion)
        context.coordinator.update(
            activity: activity,
            bands: bands,
            isActive: isActive,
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
            animatesMotion: animatesMotion
        )
        view.isPaused = !animatesMotion
        if !animatesMotion, changed || !context.coordinator.hasDrawnStaticFrame {
            view.draw()
        }
    }

    static func dismantleNSView(_ view: MTKView, coordinator: SiriRibbonRenderer) {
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

struct SiriThinkingView: NSViewRepresentable {
    let animatesMotion: Bool

    func makeCoordinator() -> SiriThinkingRenderer {
        SiriThinkingRenderer()
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        SiriRibbonView.configureMTKView(view, delegate: context.coordinator, animatesMotion: animatesMotion)
        context.coordinator.update(animatesMotion: animatesMotion)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        let changed = context.coordinator.update(animatesMotion: animatesMotion)
        view.isPaused = !animatesMotion
        if !animatesMotion, changed || !context.coordinator.hasDrawnStaticFrame {
            view.draw()
        }
    }

    static func dismantleNSView(_ view: MTKView, coordinator: SiriThinkingRenderer) {
        view.isPaused = true
        view.delegate = nil
        view.releaseDrawables()
    }
}

struct SiriRibbonUniforms {
    var resolution: SIMD2<Float>
    var wavePhase: Float
    var colorReveal: Float
    var a1: Float
    var a2: Float
    var aberration: Float
    var thickness: Float
    var intensity: Float
    var softnessSq: Float
    var bandAmount: Float
    var harmonicAmp: Float
    var coreBoost: Float
    var aspect: Float
    var invMaxAspect: Float
    var padding: Float = 0
}

struct SiriThinkingUniforms {
    var resolution: SIMD2<Float>
    var pairBlend: Float
    var ringBlend: Float
    var centers: (
        SIMD2<Float>, SIMD2<Float>, SIMD2<Float>,
        SIMD2<Float>, SIMD2<Float>, SIMD2<Float>
    )
    var radii: (Float, Float, Float, Float, Float, Float)
    var chromaShift: Float
    var aa: Float
}

enum SiriMetalPipelineFactory {
    private struct PipelineKey: Hashable {
        let deviceID: UInt64
        let fragmentFunctionName: String
        let sampleCount: Int
    }

    private final class ResourceCache: @unchecked Sendable {
        private let lock = NSLock()
        private var defaultDevice: MTLDevice?
        private var resolvedDefaultDevice = false
        private var commandQueues: [UInt64: MTLCommandQueue] = [:]
        private var libraries: [UInt64: MTLLibrary] = [:]
        private var pipelines: [PipelineKey: MTLRenderPipelineState] = [:]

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

        func pipeline(
            for device: MTLDevice,
            fragmentFunctionName: String,
            sampleCount: Int
        ) -> MTLRenderPipelineState? {
            lock.lock()
            defer { lock.unlock() }
            let key = PipelineKey(
                deviceID: device.registryID,
                fragmentFunctionName: fragmentFunctionName,
                sampleCount: sampleCount
            )
            if let existing = pipelines[key] {
                return existing
            }
            guard
                let library = unlockedLibrary(for: device),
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
                let sourceURL = DouvoResourceLocator.url(forResource: "SiriRibbonShaders", withExtension: "metal"),
                let source = try? String(contentsOf: sourceURL, encoding: .utf8),
                let compiled = try? device.makeLibrary(source: source, options: nil)
            else {
                return nil
            }
            libraries[key] = compiled
            return compiled
        }
    }

    private static let cache = ResourceCache()

    static func sharedDevice() -> MTLDevice? {
        cache.sharedDevice()
    }

    static func commandQueue(for device: MTLDevice?) -> MTLCommandQueue? {
        guard let device else { return nil }
        return cache.commandQueue(for: device)
    }

    static func makeLibrary(device: MTLDevice) -> MTLLibrary? {
        cache.library(for: device)
    }

    static func makePipeline(
        device: MTLDevice?,
        fragmentFunctionName: String,
        sampleCount: Int = 1
    ) -> MTLRenderPipelineState? {
        guard let device else { return nil }
        return cache.pipeline(
            for: device,
            fragmentFunctionName: fragmentFunctionName,
            sampleCount: sampleCount
        )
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
    private(set) var hasDrawnStaticFrame = false

    private var smoothedActivity: Float = 0
    private var smoothedLow: Float = 0
    private var smoothedMid: Float = 0
    private var smoothedHigh: Float = 0
    private var smoothedResolved: Float = 0.22
    private var smoothedIsActive: Float = 0
    private var wavePhase: Float = 0

    override init() {
        let device = SiriMetalPipelineFactory.sharedDevice()
        self.device = device
        self.commandQueue = SiriMetalPipelineFactory.commandQueue(for: device)
        self.pipeline = SiriMetalPipelineFactory.makePipeline(
            device: device,
            fragmentFunctionName: "douvoSiriWaveFragment",
            sampleCount: 1
        )
        super.init()
    }

    @discardableResult
    func update(
        activity: CGFloat,
        bands: AudioBandLevels,
        isActive: Bool,
        animatesMotion: Bool
    ) -> Bool {
        let clampedActivity = Float(max(0, min(1, activity)))
        let nextBands: AudioBandLevels
        if bands == .zero, clampedActivity > 0.001 {
            nextBands = AudioBandLevels.synthesized(from: clampedActivity)
        } else {
            nextBands = bands
        }
        let nextIsActive: Float = isActive ? 1 : 0
        let changed = abs(clampedActivity - targetActivity) > 1e-4
            || nextBands != targetBands
            || nextIsActive != targetIsActive
            || animatesMotion != self.animatesMotion

        self.targetActivity = clampedActivity
        self.targetBands = nextBands
        self.targetIsActive = nextIsActive
        if animatesMotion || changed {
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
        let resolution = SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height))
        var uniforms: SiriRibbonUniforms

        if animatesMotion {
            let rawDT = lastFrameTime.map { now - $0 } ?? (1.0 / 60.0)
            lastFrameTime = now
            let dt = Float(max(1.0 / 240.0, min(0.05, rawDT)))
            let elapsed = Float(now - startTime)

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

            uniforms = Self.makeUniforms(
                resolution: resolution,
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
            lastFrameTime = nil
            let staticResolved: Float = targetIsActive > 0.5 ? 1.0 : 0.22
            uniforms = Self.makeUniforms(
                resolution: resolution,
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

        if !animatesMotion {
            hasDrawnStaticFrame = true
        }
    }

    static func makeUniforms(
        resolution: SIMD2<Float>,
        time: Float,
        activity: Float,
        isActive: Float,
        resolved: Float,
        low rawLow: Float,
        mid rawMid: Float,
        high rawHigh: Float,
        wavePhase: Float
    ) -> SiriRibbonUniforms {
        let clampedResolved = clamp(resolved, min: 0, max: 1)
        let energy = clamp(activity, min: 0, max: 1)
        let activeMix = clamp(isActive, min: 0, max: 1)

        let idleCarrierLow: Float = 0.16 + 0.10 * sinf(time * 1.1) * sinf(time * 0.43 + 0.8)
        let idleCarrierMid: Float = 0.12 + 0.08 * sinf(time * 1.8 + 1.9) * sinf(time * 0.57)
        let idleCarrierHigh: Float = 0.08 + 0.06 * sinf(time * 2.7 + 3.4) * sinf(time * 0.73 + 1.2)

        let low = clamp(rawLow * 0.88 + idleCarrierLow * mix(0.65, 0.35, t: activeMix), min: 0, max: 1.2)
        let mid = clamp(rawMid * 0.90 + idleCarrierMid * mix(0.55, 0.30, t: activeMix), min: 0, max: 1.2)
        let high = clamp(rawHigh * 0.92 + idleCarrierHigh * mix(0.45, 0.25, t: activeMix), min: 0, max: 1.2)

        let colorReveal = smoothstep(edge0: 0.18, edge1: 0.92, x: clampedResolved)
        let waveOpen = smoothstep(edge0: 0.05, edge1: 0.85, x: clampedResolved)

        let baseAmp: Float = 0.34 * mix(0.18, 1.22, t: mix(0.25, 1.0, t: energy) * waveOpen)
        let a1: Float = baseAmp + 0.01 * low * 9.5 * waveOpen
        let a2: Float = a1 + (mid * 0.075 + high * 0.065) * waveOpen

        let aberration: Float = 2.85 * mix(0.12, 1.0, t: colorReveal)
            + mid * 1.15 * colorReveal
            + high * 0.72 * colorReveal

        let thickness: Float = mix(0.055, 0.01 * 2.8, t: waveOpen)
        let intensity: Float = mix(
            0.032,
            0.01 * (2.25 + low * 2.1) * mix(0.62, 1.15, t: energy),
            t: waveOpen
        )
        let softness: Float = 0.01 * mix(1.3, max(0.2, 2.4 + mid * 0.55), t: waveOpen)
        let bandAmount: Float = 1e-4 * 34000.0 * intensity * mix(0.25, 1.0, t: colorReveal)
        let harmonicAmp: Float = 0.18 * high * waveOpen
        let coreBoost: Float = mix(0.68, 0.56 + 0.30 * energy, t: waveOpen)

        let aspect = resolution.x / max(resolution.y, 1.0)
        let invMaxAspect = 1.0 / max(aspect, 1.0)

        return SiriRibbonUniforms(
            resolution: resolution,
            wavePhase: wavePhase,
            colorReveal: colorReveal,
            a1: a1,
            a2: a2,
            aberration: aberration,
            thickness: thickness,
            intensity: intensity,
            softnessSq: softness * softness,
            bandAmount: bandAmount,
            harmonicAmp: harmonicAmp,
            coreBoost: coreBoost,
            aspect: aspect,
            invMaxAspect: invMaxAspect
        )
    }

    private static func clamp(_ value: Float, min lower: Float, max upper: Float) -> Float {
        Swift.max(lower, Swift.min(upper, value))
    }

    private static func mix(_ a: Float, _ b: Float, t: Float) -> Float {
        a + (b - a) * t
    }

    private static func smoothstep(edge0: Float, edge1: Float, x: Float) -> Float {
        let t = clamp((x - edge0) / (edge1 - edge0), min: 0, max: 1)
        return t * t * (3 - 2 * t)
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
    private(set) var hasDrawnStaticFrame = false

    override init() {
        let device = SiriMetalPipelineFactory.sharedDevice()
        self.device = device
        self.commandQueue = SiriMetalPipelineFactory.commandQueue(for: device)
        self.pipeline = SiriMetalPipelineFactory.makePipeline(
            device: device,
            fragmentFunctionName: "douvoSiriThinkingFragment",
            sampleCount: 1
        )
        super.init()
    }

    @discardableResult
    func update(animatesMotion: Bool) -> Bool {
        let changed = animatesMotion != self.animatesMotion
        if animatesMotion || changed {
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

        let elapsed = Float(CACurrentMediaTime() - startTime)
        let appear: Float = animatesMotion ? min(1.0, elapsed / 0.42) : 1.0
        var uniforms = Self.makeUniforms(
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

        if !animatesMotion {
            hasDrawnStaticFrame = true
        }
    }

    static func makeUniforms(
        resolution: SIMD2<Float>,
        time: Float,
        appear: Float,
        speed: Float
    ) -> SiriThinkingUniforms {
        let minDim = max(min(resolution.x, resolution.y), 1.0)
        let t = time * max(speed, 0.0)
        let clampedAppear = max(0, min(1, appear))
        let appearEase = clampedAppear * clampedAppear * (3.0 - 2.0 * clampedAppear)

        let cycle = t / 4.6
        let cyclePhase = cycle - floorf(cycle)
        let kissWindow = smoothstep(edge0: 0.60, edge1: 0.74, x: cyclePhase)
            * (1.0 - smoothstep(edge0: 0.78, edge1: 0.94, x: cyclePhase))
        let pairSplitFactor = appearEase * (1.0 - 0.86 * kissWindow)
        let halfPairAngle = (Float.pi / 6.0) * pairSplitFactor
        let baseRingRadius = 0.44 * appearEase * (1.0 - 0.10 * kissWindow)
        let baseRotation = t * 1.18 + 0.35 * sinf(t * 0.72)

        let twoPi = Float.pi * 2.0
        var c = [SIMD2<Float>](repeating: .zero, count: 6)
        var r = [Float](repeating: 0, count: 6)

        for pair in 0..<3 {
            let pairCenterAngle = Float(pair) * (twoPi / 3.0) + baseRotation
            for side in 0..<2 {
                let idx = pair * 2 + side
                let signDir: Float = side == 0 ? -1.0 : 1.0
                let angle = pairCenterAngle + signDir * halfPairAngle

                let pulsePhase = t * 2.55 - Float(idx) * (twoPi / 6.0)
                let breath = 0.5 + 0.5 * sinf(pulsePhase)
                let breathEased = breath * breath * (3.0 - 2.0 * breath)

                let mergeBoost = 1.0 + 0.24 * (1.0 - appearEase) + 0.16 * kissWindow
                let radius = (0.086 + (0.164 - 0.086) * breathEased) * mergeBoost
                let radialBreath = baseRingRadius * (1.0 + 0.045 * (breathEased - 0.5))

                c[idx] = SIMD2<Float>(cosf(angle), sinf(angle)) * radialBreath
                r[idx] = radius
            }
        }

        let pairBlend = 0.24 + (0.135 - 0.24) * pairSplitFactor
        let ringBlend = 0.22 + (0.085 - 0.22) * appearEase
        let chromaShift = 0.016 * appearEase
        let aa = max(2.2 / minDim, 0.012)

        return SiriThinkingUniforms(
            resolution: resolution,
            pairBlend: pairBlend,
            ringBlend: ringBlend,
            centers: (c[0], c[1], c[2], c[3], c[4], c[5]),
            radii: (r[0], r[1], r[2], r[3], r[4], r[5]),
            chromaShift: chromaShift,
            aa: aa
        )
    }

    private static func smoothstep(edge0: Float, edge1: Float, x: Float) -> Float {
        let t = max(0, min(1, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }
}
