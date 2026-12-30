import CoreGraphics
import Foundation
import Testing
@testable import StasisMedia

@Suite("AspectFit")
struct AspectFitTests {
    private static func close(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool {
        abs(lhs - rhs) < 0.000_001
    }

    @Test func contentRectPillarboxesPortraitVideoInSquareContainer() {
        let rect = AspectFit.contentRect(
            videoSize: CGSize(width: 720, height: 1600),
            in: CGSize(width: 1000, height: 1000)
        )
        #expect(Self.close(rect.minX, 275))
        #expect(Self.close(rect.minY, 0))
        #expect(Self.close(rect.width, 450))
        #expect(Self.close(rect.height, 1000))
    }

    @Test func contentRectLetterboxesLandscapeVideoInSquareContainer() {
        let rect = AspectFit.contentRect(
            videoSize: CGSize(width: 1600, height: 720),
            in: CGSize(width: 1000, height: 1000)
        )
        #expect(Self.close(rect.minX, 0))
        #expect(Self.close(rect.minY, 275))
        #expect(Self.close(rect.width, 1000))
        #expect(Self.close(rect.height, 450))
    }

    @Test func contentRectLetterboxesInTallContainer() {
        let rect = AspectFit.contentRect(
            videoSize: CGSize(width: 1920, height: 1080),
            in: CGSize(width: 390, height: 844)
        )
        let expectedHeight = 390.0 * 1080.0 / 1920.0
        let expectedY = (844.0 - expectedHeight) / 2.0
        #expect(Self.close(rect.minX, 0))
        #expect(Self.close(rect.minY, expectedY))
        #expect(Self.close(rect.width, 390))
        #expect(Self.close(rect.height, expectedHeight))
    }

    @Test func contentRectExactAspectFillsContainer() {
        let rect = AspectFit.contentRect(
            videoSize: CGSize(width: 1920, height: 1080),
            in: CGSize(width: 1920, height: 1080)
        )
        #expect(Self.close(rect.minX, 0))
        #expect(Self.close(rect.minY, 0))
        #expect(Self.close(rect.width, 1920))
        #expect(Self.close(rect.height, 1080))
    }

    @Test func contentRectDegenerateSizesReturnsZero() {
        #expect(AspectFit.contentRect(videoSize: .zero, in: CGSize(width: 100, height: 100)) == .zero)
        #expect(AspectFit.contentRect(videoSize: CGSize(width: 100, height: 100), in: .zero) == .zero)
        #expect(AspectFit.contentRect(videoSize: CGSize(width: -100, height: 100), in: CGSize(width: 100, height: 100)) == .zero)
        #expect(AspectFit.contentRect(videoSize: CGSize(width: 100, height: 100), in: CGSize(width: 100, height: -50)) == .zero)
    }

    @Test func normalizeCenterMapsToMidpoint() {
        let rect = CGRect(x: 275, y: 0, width: 450, height: 1000)
        let normalized = AspectFit.normalize(point: CGPoint(x: 500, y: 500), in: rect)
        #expect(normalized?.xNorm == 32768)
        #expect(normalized?.yNorm == 32768)
    }

    @Test func normalizeCornersMapInclusiveEdges() {
        let rect = CGRect(x: 100, y: 50, width: 200, height: 100)
        let topLeft = AspectFit.normalize(point: CGPoint(x: 100, y: 50), in: rect)
        #expect(topLeft?.xNorm == 0)
        #expect(topLeft?.yNorm == 0)

        let topRight = AspectFit.normalize(point: CGPoint(x: 300, y: 50), in: rect)
        #expect(topRight?.xNorm == 65535)
        #expect(topRight?.yNorm == 0)

        let bottomLeft = AspectFit.normalize(point: CGPoint(x: 100, y: 150), in: rect)
        #expect(bottomLeft?.xNorm == 0)
        #expect(bottomLeft?.yNorm == 65535)

        let bottomRight = AspectFit.normalize(point: CGPoint(x: 300, y: 150), in: rect)
        #expect(bottomRight?.xNorm == 65535)
        #expect(bottomRight?.yNorm == 65535)
    }

    @Test func normalizeOutsideRectReturnsNil() {
        let rect = CGRect(x: 100, y: 50, width: 200, height: 100)
        #expect(AspectFit.normalize(point: CGPoint(x: 99.9, y: 50), in: rect) == nil)
        #expect(AspectFit.normalize(point: CGPoint(x: 300.1, y: 50), in: rect) == nil)
        #expect(AspectFit.normalize(point: CGPoint(x: 100, y: 49.9), in: rect) == nil)
        #expect(AspectFit.normalize(point: CGPoint(x: 100, y: 150.1), in: rect) == nil)
        #expect(AspectFit.normalize(point: CGPoint(x: -10, y: -10), in: rect) == nil)
        #expect(AspectFit.normalize(point: CGPoint(x: 1000, y: 1000), in: rect) == nil)
    }

    @Test func normalizeDegenerateRectReturnsNil() {
        #expect(AspectFit.normalize(point: CGPoint(x: 0, y: 0), in: .zero) == nil)
        #expect(AspectFit.normalize(point: CGPoint(x: 0, y: 0), in: CGRect(x: 0, y: 0, width: 0, height: 10)) == nil)
        #expect(AspectFit.normalize(point: CGPoint(x: 0, y: 0), in: CGRect(x: 0, y: 0, width: 10, height: 0)) == nil)
    }

    @Test func normalizeRoundsToNearestUInt16() {
        let rect = CGRect(x: 0, y: 0, width: 10, height: 3)
        let point = AspectFit.normalize(point: CGPoint(x: 1, y: 2), in: rect)
        #expect(point?.xNorm == 6554)
        #expect(point?.yNorm == 43690)
    }
}
