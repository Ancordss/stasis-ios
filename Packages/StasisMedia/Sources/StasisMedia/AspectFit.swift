import CoreGraphics
import Foundation

/// Aspect-fit geometry helpers shared between the video renderer and the
/// touch overlay.
public enum AspectFit {
    /// Returns the largest centered rect with the video's aspect ratio that fits
    /// inside a container of `container` size (origin at `(0, 0)`).
    public static func contentRect(videoSize: CGSize, in container: CGSize) -> CGRect {
        guard videoSize.width > 0,
              videoSize.height > 0,
              container.width > 0,
              container.height > 0 else {
            return .zero
        }

        let scale = min(container.width / videoSize.width, container.height / videoSize.height)
        let width = videoSize.width * scale
        let height = videoSize.height * scale
        let originX = (container.width - width) / 2
        let originY = (container.height - height) / 2
        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    /// Normalizes `point` (view coordinates) to 0...65535 within `rect`.
    /// Returns `nil` when the point is outside the rect. Edges are inclusive.
    public static func normalize(point: CGPoint, in rect: CGRect) -> (xNorm: UInt16, yNorm: UInt16)? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        guard point.x >= rect.minX, point.x <= rect.maxX,
              point.y >= rect.minY, point.y <= rect.maxY else {
            return nil
        }

        let normalizedX = (point.x - rect.minX) / rect.width
        let normalizedY = (point.y - rect.minY) / rect.height
        let x = clampedUInt16(normalizedX)
        let y = clampedUInt16(normalizedY)
        return (xNorm: x, yNorm: y)
    }

    private static func clampedUInt16(_ value: CGFloat) -> UInt16 {
        let scaled = (Double(value) * 65535.0).rounded()
        let clamped = min(max(scaled, 0), 65535)
        return UInt16(clamped)
    }
}
