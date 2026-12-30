import Foundation
import StasisProtocol

/// Pure, deterministic state machine that turns local input into `InputEvent`s
/// and tracks retransmission/ACK state for the UDP input channel (v1, §4.6).
///
/// It performs no I/O and takes an explicit `now` on every timed operation.
/// `inputID` is global and monotonic for the whole session (starts at 1) and is
/// never reset, including across `handleNewPeer` re-handshakes.
public final class InputDelivery {
    public let retryInterval: TimeInterval
    public let maxRetryDuration: TimeInterval
    public let moveInterval: TimeInterval
    public let scrollInterval: TimeInterval

    /// `inputID`s of discrete events that exhausted `maxRetryDuration` without
    /// an `INPUT_ACK`. Diagnostics for tests/UI; never cleared automatically.
    public private(set) var timedOutInputIDs: [UInt32] = []
    /// The timed-out discrete events themselves (last payload sent).
    public private(set) var timedOutEvents: [InputEvent] = []

    public var pendingEventCount: Int { pending.count }
    public var timedOutEventCount: Int { timedOutInputIDs.count }

    private struct PendingDiscrete {
        var event: InputEvent
        /// When the event was first emitted. `nil` while the emission instant
        /// is unknown (a `handleNewPeer` cancel before any timed call).
        var firstSentAt: TimeInterval?
        var nextRetryAt: TimeInterval?
    }

    private struct TouchState {
        var x: UInt16
        var y: UInt16
        var pressure: UInt16
    }

    private struct ScrollState {
        var x: UInt16
        var y: UInt16
        var dx: Int16
        var dy: Int16
    }

    private static let maxTouchPointerID: UInt8 = 9
    private static let nonTouchPointerID: UInt8 = 0xFF
    private static let maxTextChunkBytes = 256
    private static let timeEpsilon: TimeInterval = 1e-9

    private var nextInputID: UInt32 = 1
    private var pending: [PendingDiscrete] = []
    private var activePointers: Set<UInt8> = []
    private var lastTouch: [UInt8: TouchState] = [:]
    private var coalescedMoves: [UInt8: TouchState] = [:]
    private var pendingScroll: ScrollState?
    private var nextMoveEmitAt: TimeInterval = -Double.infinity
    private var nextScrollEmitAt: TimeInterval = -Double.infinity
    private var lastTimestamp: TimeInterval = 0
    private var hasTimestamp = false

    public init(
        retryInterval: TimeInterval = 0.03,
        maxRetryDuration: TimeInterval = 1.0,
        moveInterval: TimeInterval = 1.0 / 120.0,
        scrollInterval: TimeInterval = 1.0 / 60.0
    ) {
        self.retryInterval = retryInterval
        self.maxRetryDuration = maxRetryDuration
        self.moveInterval = moveInterval
        self.scrollInterval = scrollInterval
    }

    // MARK: - Touch

    /// Enqueues a touch event. `TOUCH_DOWN`, `TOUCH_UP` and `TOUCH_CANCEL` are
    /// discrete (retried until ACK); `TOUCH_MOVE` is coalesced per pointer and
    /// emitted at most once per `moveInterval`. Non-touch kinds are ignored
    /// here (use `key`, `text`, or `scroll`).
    public func touch(
        kind: InputKind,
        pointerID: UInt8,
        x: UInt16,
        y: UInt16,
        pressure: UInt16,
        now: TimeInterval
    ) -> [InputEvent] {
        observe(now)
        guard pointerID <= Self.maxTouchPointerID else { return [] }
        let state = TouchState(x: x, y: y, pressure: pressure)

        switch kind {
        case .touchDown:
            activePointers.insert(pointerID)
            lastTouch[pointerID] = state
            coalescedMoves.removeValue(forKey: pointerID)
            return enqueueDiscrete(
                InputEvent(
                    inputID: allocateInputID(),
                    kind: .touchDown,
                    pointerID: pointerID,
                    xNorm: x,
                    yNorm: y,
                    pressure: pressure
                ),
                firstSentAt: now
            )
        case .touchUp:
            activePointers.remove(pointerID)
            lastTouch[pointerID] = state
            coalescedMoves.removeValue(forKey: pointerID)
            return enqueueDiscrete(
                InputEvent(
                    inputID: allocateInputID(),
                    kind: .touchUp,
                    pointerID: pointerID,
                    xNorm: x,
                    yNorm: y,
                    pressure: pressure
                ),
                firstSentAt: now
            )
        case .touchCancel:
            activePointers.remove(pointerID)
            lastTouch[pointerID] = state
            coalescedMoves.removeValue(forKey: pointerID)
            return enqueueDiscrete(
                InputEvent(
                    inputID: allocateInputID(),
                    kind: .touchCancel,
                    pointerID: pointerID,
                    xNorm: x,
                    yNorm: y,
                    pressure: pressure
                ),
                firstSentAt: now
            )
        case .touchMove:
            lastTouch[pointerID] = state
            coalescedMoves[pointerID] = state
            return flushMovesIfDue(now: now)
        case .key, .text, .scroll, .clipboard:
            return []
        }
    }

    // MARK: - Key / Text / Scroll

    /// Enqueues a discrete `KEY` event (non-touch pointer `0xFF`).
    public func key(keycode: UInt32, down: Bool, repeat repeatCount: UInt16, now: TimeInterval) -> [InputEvent] {
        observe(now)
        let event = InputEvent(
            inputID: allocateInputID(),
            kind: .key,
            pointerID: Self.nonTouchPointerID,
            keycode: keycode,
            keyDown: down,
            keyRepeat: repeatCount
        )
        return enqueueDiscrete(event, firstSentAt: now)
    }

    /// Enqueues discrete `TEXT` events, splitting `text` into chunks of at most
    /// 256 UTF-8 bytes on Character/code-point boundaries. Empty text emits
    /// nothing.
    public func text(_ text: String, now: TimeInterval) -> [InputEvent] {
        observe(now)
        guard !text.isEmpty else { return [] }
        var events: [InputEvent] = []
        for chunk in Self.chunkText(text) {
            let event = InputEvent(
                inputID: allocateInputID(),
                kind: .text,
                pointerID: Self.nonTouchPointerID,
                text: chunk
            )
            pending.append(
                PendingDiscrete(
                    event: event,
                    firstSentAt: now,
                    nextRetryAt: now + retryInterval
                )
            )
            events.append(event)
        }
        return events
    }

    /// Enqueues a fire-and-forget `SCROLL` event. The latest scroll is
    /// coalesced and emitted at most once per `scrollInterval`; it is never
    /// retried and its ACK is ignored.
    public func scroll(x: UInt16, y: UInt16, dx: Int16, dy: Int16, now: TimeInterval) -> [InputEvent] {
        observe(now)
        let clampedDX = Int16(min(32_767, max(-32_767, Int(dx))))
        let clampedDY = Int16(min(32_767, max(-32_767, Int(dy))))
        pendingScroll = ScrollState(x: x, y: y, dx: clampedDX, dy: clampedDY)
        return flushScrollIfDue(now: now)
    }

    // MARK: - Timer / ACK

    /// Drives all time-based work: retries pending discrete events, expires
    /// them after `maxRetryDuration` (turning a timed-out `TOUCH_UP` into a
    /// fresh discrete `TOUCH_CANCEL`), and flushes coalesced moves/scroll when
    /// their rate limit is due.
    public func handleTick(now: TimeInterval) -> [InputEvent] {
        observe(now)
        var emitted: [InputEvent] = []
        var remaining: [PendingDiscrete] = []
        remaining.reserveCapacity(pending.count)

        for var item in pending {
            if item.firstSentAt == nil {
                item.firstSentAt = now
                item.nextRetryAt = now + retryInterval
                remaining.append(item)
                continue
            }
            let elapsed = now - (item.firstSentAt ?? now)
            if elapsed + Self.timeEpsilon >= maxRetryDuration {
                timedOutInputIDs.append(item.event.inputID)
                timedOutEvents.append(item.event)
                if item.event.kind == .touchUp {
                    let cancel = InputEvent(
                        inputID: allocateInputID(),
                        kind: .touchCancel,
                        pointerID: item.event.pointerID,
                        xNorm: item.event.xNorm,
                        yNorm: item.event.yNorm,
                        pressure: item.event.pressure
                    )
                    emitted.append(cancel)
                    remaining.append(
                        PendingDiscrete(
                            event: cancel,
                            firstSentAt: now,
                            nextRetryAt: now + retryInterval
                        )
                    )
                }
                continue
            }
            if now + Self.timeEpsilon >= (item.nextRetryAt ?? .infinity) {
                emitted.append(item.event)
                item.nextRetryAt = now + retryInterval
            }
            remaining.append(item)
        }
        pending = remaining

        emitted.append(contentsOf: flushMovesIfDue(now: now))
        emitted.append(contentsOf: flushScrollIfDue(now: now))
        return emitted
    }

    /// Acknowledges a pending discrete event. Unknown IDs and scroll IDs are
    /// ignored.
    public func handleAck(inputID: UInt32) {
        guard let index = pending.firstIndex(where: { $0.event.inputID == inputID }) else { return }
        pending.remove(at: index)
    }

    // MARK: - Peer / Session lifecycle

    /// Handles a new UDP peer (valid ACCEPT): cancels pending discrete retries
    /// without resending old-era events, discards coalesced moves/scroll, and
    /// emits a fresh discrete `TOUCH_CANCEL` (new `inputID`) for every active
    /// pointer using its last known coordinates/pressure (zeros if unknown).
    public func handleNewPeer(activePointers peerPointers: [UInt8]) -> [InputEvent] {
        pending.removeAll()
        coalescedMoves.removeAll()
        pendingScroll = nil
        nextMoveEmitAt = -Double.infinity
        nextScrollEmitAt = -Double.infinity

        var pointers: [UInt8] = []
        var seen: Set<UInt8> = []
        for pointer in peerPointers
        where pointer <= Self.maxTouchPointerID && seen.insert(pointer).inserted {
            pointers.append(pointer)
        }
        for pointer in activePointers.sorted()
        where seen.insert(pointer).inserted {
            pointers.append(pointer)
        }

        let firstSentAt: TimeInterval? = hasTimestamp ? lastTimestamp : nil
        var events: [InputEvent] = []
        for pointer in pointers {
            let state = lastTouch[pointer] ?? TouchState(x: 0, y: 0, pressure: 0)
            let event = InputEvent(
                inputID: allocateInputID(),
                kind: .touchCancel,
                pointerID: pointer,
                xNorm: state.x,
                yNorm: state.y,
                pressure: state.pressure
            )
            pending.append(
                PendingDiscrete(
                    event: event,
                    firstSentAt: firstSentAt,
                    nextRetryAt: firstSentAt.map { $0 + retryInterval }
                )
            )
            events.append(event)
        }

        activePointers.removeAll()
        lastTouch.removeAll()
        return events
    }

    /// Emits a discrete `TOUCH_CANCEL` (new `inputID`, pending retries) for
    /// every currently active pointer and clears local touch state.
    public func cancelAll(now: TimeInterval) -> [InputEvent] {
        observe(now)
        let pointers = activePointers.sorted()
        var events: [InputEvent] = []
        for pointer in pointers {
            let state = lastTouch[pointer] ?? TouchState(x: 0, y: 0, pressure: 0)
            let event = InputEvent(
                inputID: allocateInputID(),
                kind: .touchCancel,
                pointerID: pointer,
                xNorm: state.x,
                yNorm: state.y,
                pressure: state.pressure
            )
            pending.append(
                PendingDiscrete(
                    event: event,
                    firstSentAt: now,
                    nextRetryAt: now + retryInterval
                )
            )
            events.append(event)
        }
        activePointers.removeAll()
        lastTouch.removeAll()
        coalescedMoves.removeAll()
        return events
    }

    // MARK: - Internals

    private func observe(_ now: TimeInterval) {
        lastTimestamp = hasTimestamp ? max(lastTimestamp, now) : now
        hasTimestamp = true
    }

    private func allocateInputID() -> UInt32 {
        let id = nextInputID
        if nextInputID == UInt32.max {
            nextInputID = 1
        } else {
            nextInputID += 1
        }
        return id
    }

    @discardableResult
    private func enqueueDiscrete(_ event: InputEvent, firstSentAt: TimeInterval?) -> [InputEvent] {
        pending.append(
            PendingDiscrete(
                event: event,
                firstSentAt: firstSentAt,
                nextRetryAt: firstSentAt.map { $0 + retryInterval }
            )
        )
        return [event]
    }

    private func flushMovesIfDue(now: TimeInterval) -> [InputEvent] {
        guard !coalescedMoves.isEmpty, now + Self.timeEpsilon >= nextMoveEmitAt else { return [] }
        var events: [InputEvent] = []
        for pointer in coalescedMoves.keys.sorted() {
            guard let state = coalescedMoves[pointer] else { continue }
            events.append(
                InputEvent(
                    inputID: allocateInputID(),
                    kind: .touchMove,
                    pointerID: pointer,
                    xNorm: state.x,
                    yNorm: state.y,
                    pressure: state.pressure
                )
            )
        }
        coalescedMoves.removeAll()
        nextMoveEmitAt = now + moveInterval
        return events
    }

    private func flushScrollIfDue(now: TimeInterval) -> [InputEvent] {
        guard let scroll = pendingScroll, now + Self.timeEpsilon >= nextScrollEmitAt else { return [] }
        let event = InputEvent(
            inputID: allocateInputID(),
            kind: .scroll,
            pointerID: Self.nonTouchPointerID,
            xNorm: scroll.x,
            yNorm: scroll.y,
            scrollDX: scroll.dx,
            scrollDY: scroll.dy
        )
        pendingScroll = nil
        nextScrollEmitAt = now + scrollInterval
        return [event]
    }

    private static func chunkText(_ text: String) -> [String] {
        var chunks: [String] = []
        var current = ""
        var currentBytes = 0

        func flushCurrent() {
            guard !current.isEmpty else { return }
            chunks.append(current)
            current = ""
            currentBytes = 0
        }

        for character in text {
            let piece = String(character)
            let pieceBytes = piece.utf8.count
            if pieceBytes <= maxTextChunkBytes {
                if currentBytes + pieceBytes > maxTextChunkBytes {
                    flushCurrent()
                }
                current += piece
                currentBytes += pieceBytes
            } else {
                // A single grapheme cluster larger than the limit: split on
                // Unicode scalar boundaries (each scalar is at most 4 bytes).
                flushCurrent()
                for scalar in character.unicodeScalars {
                    let scalarString = String(scalar)
                    let scalarBytes = scalarString.utf8.count
                    if currentBytes + scalarBytes > maxTextChunkBytes {
                        flushCurrent()
                    }
                    current += scalarString
                    currentBytes += scalarBytes
                }
            }
        }
        flushCurrent()
        return chunks
    }
}
