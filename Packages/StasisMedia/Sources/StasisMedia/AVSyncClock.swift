import Foundation

/// Pure timeline mapping between video presentation timestamps and host time.
///
/// The clock is anchored on the first decoded video frame of a session. Once
/// anchored, any presentation timestamp can be converted to the host time at
/// which it should be presented.
public struct AVSyncClock: Sendable {
    private var anchorPtsMicros: Int64?
    private var anchorHostTime: TimeInterval = 0

    public init() {}

    /// Whether a video anchor has been established.
    public var isAnchored: Bool {
        anchorPtsMicros != nil
    }

    /// Offset (`hostTime - ptsSeconds`) implied by the current anchor, or `0`
    /// when the clock is not anchored.
    public var offset: TimeInterval {
        guard let anchorPts = anchorPtsMicros else { return 0 }
        return anchorHostTime - Double(anchorPts) / 1_000_000
    }

    /// Anchors the clock at a decoded video frame.
    public mutating func anchor(videoPtsMicros: Int64, hostTime: TimeInterval) {
        anchorPtsMicros = videoPtsMicros
        anchorHostTime = hostTime
    }

    /// Host time at which the given presentation timestamp should be
    /// presented, or `nil` when the clock is not anchored.
    public func hostTime(forPtsMicros ptsMicros: Int64) -> TimeInterval? {
        guard let anchorPts = anchorPtsMicros else { return nil }
        return anchorHostTime + Double(ptsMicros - anchorPts) / 1_000_000
    }

    /// Re-anchors only when the observed host time for `videoPtsMicros`
    /// differs from the expected host time by at least `driftThreshold`
    /// seconds. When unanchored this establishes the first anchor.
    public mutating func reanchorIfNeeded(
        videoPtsMicros: Int64,
        hostTime: TimeInterval,
        driftThreshold: TimeInterval
    ) {
        guard let anchorPts = anchorPtsMicros else {
            anchor(videoPtsMicros: videoPtsMicros, hostTime: hostTime)
            return
        }
        let expected = anchorHostTime + Double(videoPtsMicros - anchorPts) / 1_000_000
        if abs(expected - hostTime) >= driftThreshold {
            anchor(videoPtsMicros: videoPtsMicros, hostTime: hostTime)
        }
    }

    /// Clears the anchor so the clock is ready for a new stream.
    public mutating func reset() {
        anchorPtsMicros = nil
        anchorHostTime = 0
    }
}
