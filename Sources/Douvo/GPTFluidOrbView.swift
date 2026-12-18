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
        context.coordinator.update(activity: activity, bands: bands, isActive: isActive, isThinking: isThinking)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.update(activity: activity, bands: bands, isActive: isActive, isThinking: isThinking)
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

struct GPTFluidOrbUniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var phase: Float
    var activity: Float
    var lowBand: Float
    var midBand: Float
    var highBand: Float
    var isActive: Float
    var isThinking: Float
    var padding: SIMD2<Float> = .zero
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

    private var smoothedActivity: Float = 0
    private var smoothedLow: Float = 0
    private var smoothedMid: Float = 0
    private var smoothedHigh: Float = 0
    private var smoothedThinking: Float = 0

    override init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        self.commandQueue = device?.makeCommandQueue()
        self.pipeline = Self.makePipeline(device: device)
        super.init()
    }

    func update(activity: CGFloat, bands: AudioBandLevels, isActive: Bool, isThinking: Bool) {
        targetActivity = Float(max(0, min(1, activity)))
        targetBands = bands
        targetIsActive = isActive ? 1 : 0
        targetIsThinking = isThinking ? 1 : 0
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

        let effectiveActivity = smoothedActivity * (1 - smoothedThinking * 0.7)
        phase += dt * (0.95 + effectiveActivity * 2.2 + smoothedThinking * 0.45)
        if phase > 10_000 {
            phase.formTruncatingRemainder(dividingBy: Float.pi * 2)
        }

        var uniforms = GPTFluidOrbUniforms(
            resolution: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            time: Float(now - startTime),
            phase: phase,
            activity: effectiveActivity,
            lowBand: smoothedLow * (1 - smoothedThinking),
            midBand: smoothedMid * (1 - smoothedThinking),
            highBand: smoothedHigh * (1 - smoothedThinking),
            isActive: targetIsActive,
            isThinking: smoothedThinking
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
    }

    static func makePipeline(device: MTLDevice?) -> MTLRenderPipelineState? {
        guard
            let device,
            let sourceURL = DouvoResourceLocator.url(forResource: "GPTFluidOrbShaders", withExtension: "metal"),
            let source = try? String(contentsOf: sourceURL, encoding: .utf8),
            let library = try? device.makeLibrary(source: source, options: nil),
            let vertexFunction = library.makeFunction(name: "douvoGPTFullscreenVertex"),
            let fragmentFunction = library.makeFunction(name: "douvoGPTOrbFragment")
        else {
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.rasterSampleCount = 4
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }
}
