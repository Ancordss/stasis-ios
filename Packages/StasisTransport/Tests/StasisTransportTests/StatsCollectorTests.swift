import Foundation
import Testing
import StasisProtocol
@testable import StasisTransport

@Suite("StatsCollector")
struct StatsCollectorTests {
    private let zero = StatsSnapshot(rttUS: 0, decodeUS: 0, lossPermille: 0, fpsX100: 0)

    @Test func emptySnapshotIsZero() {
        let collector = StatsCollector()
        #expect(collector.snapshot(now: 0) == zero)
        #expect(collector.snapshot(now: 100) == zero)
    }

    @Test func lossPermilleAggregatesSlidingWindow() {
        let collector = StatsCollector(window: 1.0)
        collector.recordShardLoss(expected: 1000, received: 900, now: 0)
        #expect(collector.snapshot(now: 0).lossPermille == 100)

        collector.recordShardLoss(expected: 1000, received: 1000, now: 0.5)
        // Totals: 2000 expected, 1900 received -> 100 * 1000 / 2000 = 50.
        #expect(collector.snapshot(now: 0.5).lossPermille == 50)
        // Sample at 0 is exactly one window old at now == 1.0 and is kept.
        #expect(collector.snapshot(now: 1.0).lossPermille == 50)
        // Just past the window, the lossy sample at 0 is pruned.
        #expect(collector.snapshot(now: 1.0001).lossPermille == 0)
    }

    @Test func lossPermilleClampsAndHandlesZeroExpected() {
        let collector = StatsCollector()

        collector.recordShardLoss(expected: 0, received: 0, now: 0)
        #expect(collector.snapshot(now: 0).lossPermille == 0)

        collector.reset()
        collector.recordShardLoss(expected: 0, received: 10, now: 0)
        #expect(collector.snapshot(now: 0).lossPermille == 0)

        collector.reset()
        collector.recordShardLoss(expected: 100, received: 150, now: 0)
        #expect(collector.snapshot(now: 0).lossPermille == 0)

        collector.reset()
        collector.recordShardLoss(expected: 200, received: 0, now: 0)
        #expect(collector.snapshot(now: 0).lossPermille == 1000)

        collector.reset()
        collector.recordShardLoss(expected: 3, received: 2, now: 0)
        #expect(collector.snapshot(now: 0).lossPermille == 333)
    }

    @Test func decodeAverageUsesWindow() {
        let collector = StatsCollector(window: 1.0)
        #expect(collector.snapshot(now: 0).decodeUS == 0)

        collector.recordDecode(micros: 1000, now: 0)
        collector.recordDecode(micros: 3000, now: 0.5)
        #expect(collector.snapshot(now: 0.5).decodeUS == 2000)

        collector.recordDecode(micros: 5000, now: 1.0)
        // At now == 1.0 the sample at 0 is exactly a window old and is kept.
        #expect(collector.snapshot(now: 1.0).decodeUS == 3000)
        // At now == 1.1 the sample at 0 is pruned: (3000 + 5000) / 2.
        #expect(collector.snapshot(now: 1.1).decodeUS == 4000)
        #expect(collector.snapshot(now: 2.1).decodeUS == 0)
    }

    @Test func presentedFramesProduceFPSX100() {
        let collector = StatsCollector(window: 1.0)
        for _ in 0..<10 {
            collector.recordPresentedFrame(now: 0)
        }
        for _ in 0..<20 {
            collector.recordPresentedFrame(now: 0.5)
        }
        #expect(collector.snapshot(now: 0.6).fpsX100 == 3000)
        // At now == 1.0 both groups are still inside the window.
        #expect(collector.snapshot(now: 1.0).fpsX100 == 3000)
        // At now == 1.1 only the frames at 0.5 remain: 20 frames/s.
        #expect(collector.snapshot(now: 1.1).fpsX100 == 2000)
        #expect(collector.snapshot(now: 2.1).fpsX100 == 0)
    }

    @Test func presentedFramesScaleWithConfiguredWindow() {
        let collector = StatsCollector(window: 0.5)
        for _ in 0..<15 {
            collector.recordPresentedFrame(now: 0)
        }
        #expect(collector.snapshot(now: 0.25).fpsX100 == 3000)
        #expect(collector.snapshot(now: 0.5).fpsX100 == 3000)
        #expect(collector.snapshot(now: 0.5001).fpsX100 == 0)
    }

    @Test func inputRTTLastSampleExpiresOutsideWindow() {
        let collector = StatsCollector(window: 1.0)
        #expect(collector.snapshot(now: 0).rttUS == 0)

        collector.recordInputRTT(micros: 12_345, now: 0)
        #expect(collector.snapshot(now: 0.5).rttUS == 12_345)
        #expect(collector.snapshot(now: 1.0).rttUS == 12_345)
        #expect(collector.snapshot(now: 1.000001).rttUS == 0)

        collector.recordInputRTT(micros: 4_321, now: 2.0)
        #expect(collector.snapshot(now: 2.1).rttUS == 4_321)
        collector.recordInputRTT(micros: 7_777, now: 2.2)
        #expect(collector.snapshot(now: 2.3).rttUS == 7_777)
        #expect(collector.snapshot(now: 3.2).rttUS == 7_777)
        #expect(collector.snapshot(now: 3.200001).rttUS == 0)
        #expect(collector.snapshot(now: 3.3).rttUS == 0)
    }

    @Test func snapshotCombinesAllWindows() {
        let collector = StatsCollector(window: 1.0)
        collector.recordShardLoss(expected: 1000, received: 980, now: 0)
        collector.recordDecode(micros: 4000, now: 0.2)
        collector.recordDecode(micros: 6000, now: 0.3)
        for _ in 0..<30 {
            collector.recordPresentedFrame(now: 0.4)
        }
        collector.recordInputRTT(micros: 2500, now: 0.5)

        #expect(
            collector.snapshot(now: 0.6)
                == StatsSnapshot(rttUS: 2500, decodeUS: 5000, lossPermille: 20, fpsX100: 3000)
        )
    }

    @Test func resetClearsAllWindowsButKeepsWindowDuration() {
        let collector = StatsCollector(window: 1.0)
        collector.recordShardLoss(expected: 100, received: 50, now: 0)
        collector.recordDecode(micros: 5000, now: 0)
        collector.recordPresentedFrame(now: 0)
        collector.recordPresentedFrame(now: 0.1)
        collector.recordInputRTT(micros: 1000, now: 0)

        #expect(collector.snapshot(now: 0.1) != zero)

        collector.reset()
        #expect(collector.snapshot(now: 0.1) == zero)

        collector.recordPresentedFrame(now: 1.0)
        #expect(collector.snapshot(now: 1.9).fpsX100 == 100)
        #expect(collector.snapshot(now: 2.0).fpsX100 == 100)
        #expect(collector.snapshot(now: 2.1).fpsX100 == 0)
    }
}
