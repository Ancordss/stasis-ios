import CoreVideo
import Foundation
import Metal
import QuartzCore
import Testing
@testable import StasisMedia

@Suite("MetalVideoRenderer")
struct MetalVideoRendererTests {
    private static func makePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        )
        return status == kCVReturnSuccess ? pixelBuffer : nil
    }

    @Test func initWithNilDeviceReturnsNil() {
        #expect(MetalVideoRenderer(device: nil) == nil)
    }

    @Test func createsConfiguredMetalLayerAndHandlesRenderingWithoutDrawable() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            // No Metal device in this environment: init with an explicit nil
            // device must fail gracefully (covered above).
            #expect(MetalVideoRenderer(device: nil) == nil)
            return
        }

        let renderer = MetalVideoRenderer(device: device)
        #expect(renderer != nil)
        guard let renderer else { return }

        let layer = renderer.makeLayer()
        #expect(layer.pixelFormat == .bgra8Unorm)
        #expect(layer.framebufferOnly == true)
        #expect(layer.maximumDrawableCount == 2)
        #expect(layer.presentsWithTransaction == false)
        #expect(layer.isOpaque == true)

        let pixelBuffer = try #require(Self.makePixelBuffer(width: 16, height: 16))
        // No drawable is available (the layer is not attached to a view), so
        // the renderer must return gracefully instead of crashing.
        renderer.enqueue(pixelBuffer: pixelBuffer, ptsMicros: 1_000)
        renderer.enqueue(pixelBuffer: pixelBuffer, ptsMicros: 2_000)
        renderer.flush()

        renderer.invalidate()
        renderer.enqueue(pixelBuffer: pixelBuffer, ptsMicros: 3_000)
        renderer.flush()
    }
}
