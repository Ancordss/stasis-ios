import Foundation
import Testing
@testable import StasisMedia

@Suite("AVSyncClock")
struct AVSyncClockTests {
    @Test func unanchoredClockReturnsNilAndZeroOffset() {
        let clock = AVSyncClock()
        #expect(!clock.isAnchored)
        #expect(clock.hostTime(forPtsMicros: 0) == nil)
        #expect(clock.hostTime(forPtsMicros: 5_000_000) == nil)
        #expect(clock.offset == 0)
    }

    @Test func anchorMapsPtsForwardAndBackward() {
        var clock = AVSyncClock()
        clock.anchor(videoPtsMicros: 2_000_000, hostTime: 100.0)

        #expect(clock.isAnchored)
        #expect(clock.offset == 98.0)
        #expect(clock.hostTime(forPtsMicros: 2_000_000) == 100.0)
        #expect(clock.hostTime(forPtsMicros: 2_500_000) == 100.5)
        #expect(clock.hostTime(forPtsMicros: 1_500_000) == 99.5)
        #expect(clock.hostTime(forPtsMicros: 1_000_000) == 99.0)
    }

    @Test func fractionalMicrosecondMappingIsAccurate() {
        var clock = AVSyncClock()
        clock.anchor(videoPtsMicros: 1_000_000, hostTime: 42.0)

        let mapped = clock.hostTime(forPtsMicros: 1_234_567)
        #expect(mapped != nil)
        #expect(abs((mapped ?? 0) - 42.234_567) < 1e-9)
    }

    @Test func resetClearsAnchor() {
        var clock = AVSyncClock()
        clock.anchor(videoPtsMicros: 500_000, hostTime: 10.0)
        #expect(clock.isAnchored)

        clock.reset()

        #expect(!clock.isAnchored)
        #expect(clock.offset == 0)
        #expect(clock.hostTime(forPtsMicros: 500_000) == nil)
    }

    @Test func reanchorEstablishesFirstAnchorWhenUnanchored() {
        var clock = AVSyncClock()
        clock.reanchorIfNeeded(
            videoPtsMicros: 3_000_000,
            hostTime: 20.0,
            driftThreshold: 0.1
        )

        #expect(clock.isAnchored)
        #expect(clock.hostTime(forPtsMicros: 3_000_000) == 20.0)
    }

    @Test func reanchorKeepsAnchorWithinThresholdAndUpdatesBeyondIt() {
        var clock = AVSyncClock()
        clock.anchor(videoPtsMicros: 1_000_000, hostTime: 10.0)

        // Expected host time for 2_000_000 is 11.0; 0.05s drift is below 0.1s.
        clock.reanchorIfNeeded(
            videoPtsMicros: 2_000_000,
            hostTime: 11.05,
            driftThreshold: 0.1
        )
        #expect(clock.hostTime(forPtsMicros: 1_000_000) == 10.0)
        #expect(clock.hostTime(forPtsMicros: 2_000_000) == 11.0)

        // 0.2s drift is beyond the threshold, so the clock re-anchors.
        clock.reanchorIfNeeded(
            videoPtsMicros: 2_000_000,
            hostTime: 11.2,
            driftThreshold: 0.1
        )
        #expect(clock.hostTime(forPtsMicros: 2_000_000) == 11.2)
        #expect(clock.hostTime(forPtsMicros: 3_000_000) == 12.2)
    }
}
