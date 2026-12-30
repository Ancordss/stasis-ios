import Foundation
import StasisProtocol

/// Computes the `STATS` feedback snapshot (v1 §4.7/§6.3) from sliding windows
/// of samples. All timestamps are injected; the collector performs no I/O or
/// timer work.
///
/// Windows cover `[now - window, now]`: a sample exactly `window` seconds old
/// is still included; anything older is pruned.
public final class StatsCollector {
    public let window: TimeInterval

    private struct LossSample {
        var timestamp: TimeInterval
        var expected: UInt64
        var received: UInt64
    }

    private struct DecodeSample {
        var timestamp: TimeInterval
        var micros: UInt64
    }

    private var lossSamples: [LossSample] = []
    private var decodeSamples: [DecodeSample] = []
    private var presentedTimestamps: [TimeInterval] = []
    private var lastRTT: (micros: UInt32, timestamp: TimeInterval)?

    public init(window: TimeInterval = 1.0) {
        self.window = window
    }

    /// Records video shard counts observed in the transport for the current
    /// window. `lossPermille` is derived from the window totals:
    /// `(expected - received) / expected * 1000`, clamped to `0...65535`.
    public func recordShardLoss(expected: UInt64, received: UInt64, now: TimeInterval) {
        prune(now: now)
        lossSamples.append(LossSample(timestamp: now, expected: expected, received: received))
    }

    /// Records one decode callback duration in microseconds for the average
    /// `decode_us` window.
    public func recordDecode(micros: UInt64, now: TimeInterval) {
        prune(now: now)
        decodeSamples.append(DecodeSample(timestamp: now, micros: micros))
    }

    /// Records one presented video frame for the `fps_x100` window.
    public func recordPresentedFrame(now: TimeInterval) {
        prune(now: now)
        presentedTimestamps.append(now)
    }

    /// Records an input RTT sample (microseconds). Only the latest sample is
    /// kept and it is reported while still inside the window, otherwise 0.
    public func recordInputRTT(micros: UInt32, now: TimeInterval) {
        prune(now: now)
        lastRTT = (micros: micros, timestamp: now)
    }

    /// Returns the current stats snapshot computed at `now`.
    public func snapshot(now: TimeInterval) -> StatsSnapshot {
        prune(now: now)

        let lossPermille = self.lossPermille()
        let decodeUS = averageDecodeMicros()
        let fpsX100 = currentFPSX100()
        let rttUS = currentRTT()

        return StatsSnapshot(
            rttUS: rttUS,
            decodeUS: decodeUS,
            lossPermille: lossPermille,
            fpsX100: fpsX100
        )
    }

    /// Clears all windows, samples and the last RTT. Keeps the configured
    /// window duration.
    public func reset() {
        lossSamples.removeAll()
        decodeSamples.removeAll()
        presentedTimestamps.removeAll()
        lastRTT = nil
    }

    // MARK: - Internals

    private func prune(now: TimeInterval) {
        let cutoff = now - window
        if !lossSamples.isEmpty {
            lossSamples.removeAll { $0.timestamp < cutoff }
        }
        if !decodeSamples.isEmpty {
            decodeSamples.removeAll { $0.timestamp < cutoff }
        }
        if !presentedTimestamps.isEmpty {
            presentedTimestamps.removeAll { $0 < cutoff }
        }
        if let rtt = lastRTT, rtt.timestamp < cutoff {
            lastRTT = nil
        }
    }

    private func lossPermille() -> UInt16 {
        var expected: UInt64 = 0
        var received: UInt64 = 0
        for sample in lossSamples {
            expected = expected.addingReportingOverflow(sample.expected).overflow
                ? UInt64.max : expected + sample.expected
            received = received.addingReportingOverflow(sample.received).overflow
                ? UInt64.max : received + sample.received
        }
        guard expected > 0 else { return 0 }
        let clampedReceived = min(received, expected)
        let missing = expected - clampedReceived
        guard missing <= UInt64.max / 1000 else { return UInt16.max }
        let permille = (missing * 1000) / expected
        return UInt16(clamping: permille)
    }

    private func averageDecodeMicros() -> UInt32 {
        guard !decodeSamples.isEmpty else { return 0 }
        var total: UInt64 = 0
        for sample in decodeSamples {
            let (sum, overflow) = total.addingReportingOverflow(sample.micros)
            total = overflow ? UInt64.max : sum
        }
        return UInt32(clamping: total / UInt64(decodeSamples.count))
    }

    private func currentFPSX100() -> UInt16 {
        guard !presentedTimestamps.isEmpty, window > 0 else { return 0 }
        let raw = Double(presentedTimestamps.count) * 100.0 / window
        guard raw.isFinite, raw > 0 else { return 0 }
        let clamped = min(raw, Double(UInt16.max))
        return UInt16(clamped)
    }

    private func currentRTT() -> UInt32 {
        lastRTT?.micros ?? 0
    }
}
