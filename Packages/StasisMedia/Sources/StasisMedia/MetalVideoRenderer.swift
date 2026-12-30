import CoreVideo
import Foundation
import Metal
import QuartzCore

/// Minimal Metal renderer that draws decoded BGRA pixel buffers aspect-fit
/// into a `CAMetalLayer`.
///
/// Rendering work is serialized on an internal queue; configure the returned
/// layer (`frame`, `drawableSize`, `contentsScale`) from the main thread.
public final class MetalVideoRenderer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.stasis.media.video-renderer", qos: .userInteractive)
    private let stateLock = NSLock()

    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let layer: CAMetalLayer
    private var isInvalidated = false
    private var enqueuedFrames = 0
    private var processedFrames = 0
    private var droppedFrames = 0
    private var pendingRenders = 0
    private let maxPendingRenders = 3

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device else { return nil }
        guard let commandQueue = device.makeCommandQueue() else { return nil }

        var metalLibrary: MTLLibrary?
        do {
            metalLibrary = try device.makeLibrary(source: Self.shaderSource, options: nil)
        } catch {
            return nil
        }
        guard let library = metalLibrary,
              let vertexFunction = library.makeFunction(name: "stasisVideoVertex"),
              let fragmentFunction = library.makeFunction(name: "stasisVideoFragment") else {
            return nil
        }

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunction
        pipelineDescriptor.fragmentFunction = fragmentFunction
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        guard let pipelineState = try? device.makeRenderPipelineState(descriptor: pipelineDescriptor) else {
            return nil
        }

        var textureCache: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(
            kCFAllocatorDefault,
            nil,
            device,
            nil,
            &textureCache
        )
        guard cacheStatus == kCVReturnSuccess, let textureCache else { return nil }

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 2
        layer.presentsWithTransaction = false
        layer.isOpaque = true
        // Never let a stale drawable pool block the render queue (and any
        // later shutdown) indefinitely when the app is backgrounded.
        layer.allowsNextDrawableTimeout = true

        self.commandQueue = commandQueue
        self.pipelineState = pipelineState
        self.textureCache = textureCache
        self.layer = layer
    }

    /// Returns the layer to attach to the view hierarchy.
    public func makeLayer() -> CAMetalLayer {
        layer
    }

    public struct Metrics: Equatable, Sendable {
        public let enqueuedFrames: Int
        public let processedFrames: Int
        public let droppedFrames: Int
        public let pendingRenders: Int
    }

    public var metrics: Metrics {
        stateLock.lock()
        defer { stateLock.unlock() }
        return Metrics(
            enqueuedFrames: enqueuedFrames,
            processedFrames: processedFrames,
            droppedFrames: droppedFrames,
            pendingRenders: pendingRenders
        )
    }

    /// Renders a decoded pixel buffer immediately on the render queue, then
    /// presents and commits asynchronously without waiting for the GPU.
    /// Coalesces load by dropping new frames once the queue already holds
    /// `maxPendingRenders`, bounding display latency instead of growing a
    /// stale video backlog.
    public func enqueue(pixelBuffer: CVPixelBuffer, ptsMicros: Int64) {
        stateLock.lock()
        if isInvalidated {
            stateLock.unlock()
            return
        }
        enqueuedFrames += 1
        if pendingRenders >= maxPendingRenders {
            droppedFrames += 1
            stateLock.unlock()
            return
        }
        pendingRenders += 1
        stateLock.unlock()

        let box = SendablePixelBuffer(pixelBuffer: pixelBuffer)
        queue.async { [weak self] in
            guard let self else { return }
            self.render(pixelBuffer: box.pixelBuffer)
            self.stateLock.lock()
            self.processedFrames += 1
            self.pendingRenders = max(0, self.pendingRenders - 1)
            self.stateLock.unlock()
        }
    }

    /// Flushes cached CoreVideo/Metal textures once pending renders finish.
    /// Non-blocking: callers on the main actor must never wait on the render
    /// queue, which can be stalled by an unavailable drawable.
    public func flush() {
        queue.async { [weak self] in
            guard let self else { return }
            CVMetalTextureCacheFlush(self.textureCache, 0)
        }
    }

    /// Stops accepting new frames and schedules cache cleanup without waiting
    /// on the render queue.
    public func invalidate() {
        stateLock.lock()
        isInvalidated = true
        stateLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            CVMetalTextureCacheFlush(self.textureCache, 0)
        }
    }

    // MARK: - Rendering

    private var invalidated: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isInvalidated
    }

    private func render(pixelBuffer: CVPixelBuffer) {
        guard !invalidated else { return }

        let videoWidth = CVPixelBufferGetWidth(pixelBuffer)
        let videoHeight = CVPixelBufferGetHeight(pixelBuffer)
        guard videoWidth > 0, videoHeight > 0 else { return }

        var drawableSize = layer.drawableSize
        if drawableSize.width < 1 || drawableSize.height < 1 {
            let scale = layer.contentsScale > 0 ? layer.contentsScale : 1
            drawableSize = CGSize(width: layer.bounds.width * scale, height: layer.bounds.height * scale)
        }
        guard drawableSize.width > 0, drawableSize.height > 0 else { return }

        let contentRect = AspectFit.contentRect(
            videoSize: CGSize(width: videoWidth, height: videoHeight),
            in: CGSize(width: drawableSize.width, height: drawableSize.height)
        )
        guard contentRect.width > 0, contentRect.height > 0 else { return }

        guard let drawable = layer.nextDrawable() else { return }

        var cvTexture: CVMetalTexture?
        let textureStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            videoWidth,
            videoHeight,
            0,
            &cvTexture
        )
        guard textureStatus == kCVReturnSuccess,
              let cvTexture,
              let texture = CVMetalTextureGetTexture(cvTexture) else {
            return
        }

        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        let renderPassDescriptor = MTLRenderPassDescriptor()
        renderPassDescriptor.colorAttachments[0].texture = drawable.texture
        renderPassDescriptor.colorAttachments[0].loadAction = .clear
        renderPassDescriptor.colorAttachments[0].storeAction = .store
        renderPassDescriptor.colorAttachments[0].clearColor = MTLClearColor(
            red: 0,
            green: 0,
            blue: 0,
            alpha: 1
        )

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            return
        }

        encoder.setViewport(MTLViewport(
            originX: Double(contentRect.minX),
            originY: Double(contentRect.minY),
            width: Double(contentRect.width),
            height: Double(contentRect.height),
            znear: 0,
            zfar: 1
        ))
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        let resources = RenderResources(
            pixelBuffer: pixelBuffer,
            cvTexture: cvTexture,
            texture: texture
        )
        commandBuffer.addCompletedHandler { _ in
            withExtendedLifetime(resources) {}
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut stasisVideoVertex(uint vertexID [[vertex_id]]) {
        float2 positions[4] = {
            float2(-1.0,  1.0),
            float2( 1.0,  1.0),
            float2(-1.0, -1.0),
            float2( 1.0, -1.0)
        };
        float2 texCoords[4] = {
            float2(0.0, 0.0),
            float2(1.0, 0.0),
            float2(0.0, 1.0),
            float2(1.0, 1.0)
        };
        VertexOut out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        out.texCoord = texCoords[vertexID];
        return out;
    }

    fragment half4 stasisVideoFragment(VertexOut in [[stage_in]],
                                       texture2d<half> videoTexture [[texture(0)]]) {
        constexpr sampler videoSampler(coord::normalized,
                                       address::clamp_to_edge,
                                       filter::linear);
        return videoTexture.sample(videoSampler, in.texCoord);
    }
    """
}

private struct SendablePixelBuffer: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

/// Keeps the CoreVideo texture wrapper, Metal texture and pixel buffer alive
/// until the GPU finishes the command buffer.
private final class RenderResources: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    let cvTexture: CVMetalTexture
    let texture: MTLTexture

    init(pixelBuffer: CVPixelBuffer, cvTexture: CVMetalTexture, texture: MTLTexture) {
        self.pixelBuffer = pixelBuffer
        self.cvTexture = cvTexture
        self.texture = texture
    }
}
