import Foundation
import Testing
import StasisProtocol
@testable import StasisTransport

@Suite("InputDelivery")
struct InputDeliveryTests {
    private func assertEncodable(_ events: [InputEvent]) throws {
        for event in events {
            let payload = try event.encoded()
            let decoded = try InputEvent(decoding: payload)
            #expect(decoded == event)
        }
    }

    @Test func inputIDStartsAtOneAndIsGlobalMonotonic() throws {
        let delivery = InputDelivery()
        let down = delivery.touch(kind: .touchDown, pointerID: 0, x: 100, y: 200, pressure: 300, now: 0)
        let key = delivery.key(keycode: 4, down: true, repeat: 0, now: 0.001)
        let scroll = delivery.scroll(x: 1, y: 2, dx: 3, dy: 4, now: 0.002)
        let text = delivery.text("hola", now: 0.003)
        let up = delivery.touch(kind: .touchUp, pointerID: 0, x: 100, y: 200, pressure: 300, now: 0.004)

        #expect(down.map(\.inputID) == [1])
        #expect(key.map(\.inputID) == [2])
        #expect(scroll.map(\.inputID) == [3])
        #expect(text.map(\.inputID) == [4])
        #expect(up.map(\.inputID) == [5])
        #expect(down.first?.kind == .touchDown)
        #expect(down.first?.pointerID == 0)
        #expect(down.first?.xNorm == 100)
        #expect(down.first?.yNorm == 200)
        #expect(down.first?.pressure == 300)
        #expect(up.first?.kind == .touchUp)
        try assertEncodable(down + key + scroll + text + up)
    }

    @Test func discreteRetriesSameIDAndPayloadUntilAck() throws {
        let delivery = InputDelivery()
        let first = delivery.touch(kind: .touchDown, pointerID: 2, x: 10, y: 20, pressure: 30, now: 1.0)
        let id = try #require(first.first?.inputID)
        #expect(id == 1)

        #expect(delivery.handleTick(now: 1.029).isEmpty)
        #expect(delivery.handleTick(now: 1.03) == first)
        #expect(delivery.handleTick(now: 1.06) == first)

        let key = delivery.key(keycode: 66, down: true, repeat: 0, now: 1.065)
        #expect(key.first?.inputID == 2)

        delivery.handleAck(inputID: id)
        #expect(delivery.handleTick(now: 1.09).isEmpty)

        // Only the key remains; its first retry is at 1.065 + 0.03.
        #expect(delivery.handleTick(now: 1.095) == key)
    }

    @Test func unknownAndScrollAcksAreIgnored() {
        let delivery = InputDelivery()
        let scroll = delivery.scroll(x: 1, y: 2, dx: 10, dy: 20, now: 0)
        #expect(scroll.count == 1)

        delivery.handleAck(inputID: 999)
        delivery.handleAck(inputID: scroll[0].inputID)

        let down = delivery.touch(kind: .touchDown, pointerID: 1, x: 1, y: 2, pressure: 3, now: 0.01)
        delivery.handleAck(inputID: 998)
        #expect(delivery.handleTick(now: 0.04) == down)
    }

    @Test func discreteTimeoutAfterMaxRetryDuration() {
        let delivery = InputDelivery()
        let key = delivery.key(keycode: 4, down: true, repeat: 0, now: 10)

        #expect(delivery.handleTick(now: 10.5) == key)
        #expect(delivery.handleTick(now: 10.999) == key)
        #expect(delivery.handleTick(now: 11.0).isEmpty)

        #expect(delivery.timedOutInputIDs == [1])
        #expect(delivery.timedOutEvents == key)
        #expect(delivery.handleTick(now: 11.03).isEmpty)
    }

    @Test func touchUpTimeoutGeneratesFreshTouchCancel() throws {
        let delivery = InputDelivery()
        let down = delivery.touch(kind: .touchDown, pointerID: 3, x: 1000, y: 2000, pressure: 4000, now: 0)
        delivery.handleAck(inputID: try #require(down.first?.inputID))

        let up = delivery.touch(kind: .touchUp, pointerID: 3, x: 1500, y: 2500, pressure: 500, now: 0.1)
        #expect(up.map(\.inputID) == [2])

        let cancelEvents = delivery.handleTick(now: 1.1)
        #expect(cancelEvents.count == 1)
        let cancel = try #require(cancelEvents.first)
        #expect(cancel.kind == .touchCancel)
        #expect(cancel.inputID == 3)
        #expect(cancel.pointerID == 3)
        #expect(cancel.xNorm == 1500)
        #expect(cancel.yNorm == 2500)
        #expect(cancel.pressure == 500)
        #expect(delivery.timedOutInputIDs == [2])
        #expect(delivery.timedOutEvents == up)

        // The fresh cancel is itself discrete and retried.
        #expect(delivery.handleTick(now: 1.13) == [cancel])
        delivery.handleAck(inputID: cancel.inputID)
        #expect(delivery.handleTick(now: 1.16).isEmpty)
    }

    @Test func textSplitsOnUTF8Boundaries() throws {
        let delivery = InputDelivery()
        let input = String(repeating: "a", count: 255) + "é" + "✓" + String(repeating: "b", count: 300)
        let events = delivery.text(input, now: 0)

        #expect(events.count == 3)
        #expect(events.allSatisfy { $0.kind == .text && $0.pointerID == 0xFF })
        #expect(events.allSatisfy { !$0.text.isEmpty && $0.text.utf8.count <= 256 })
        #expect(events.map(\.text).joined() == input)
        #expect(events.map(\.inputID) == [1, 2, 3])
        #expect(events[0].text == String(repeating: "a", count: 255))
        #expect(events[1].text.hasPrefix("é✓"))
        try assertEncodable(events)
    }

    @Test func textKeepsGraphemeClustersWholeAndIgnoresEmpty() throws {
        let delivery = InputDelivery()
        #expect(delivery.text("", now: 0).isEmpty)

        let emojiText = String(repeating: "😀", count: 65)
        let events = delivery.text(emojiText, now: 0.1)
        #expect(events.map(\.text) == [String(repeating: "😀", count: 64), "😀"])
        #expect(events.allSatisfy { $0.text.utf8.count <= 256 })
        try assertEncodable(events)

        // Every emitted chunk is a pending discrete event with the same ID on retry.
        #expect(delivery.handleTick(now: 0.13) == events)
    }

    @Test func nonTouchEventsUseBroadcastPointerAndEncode() throws {
        let delivery = InputDelivery()
        let events =
            delivery.key(keycode: 3, down: true, repeat: 1, now: 0)
            + delivery.text("hola ✓", now: 0.001)
            + delivery.scroll(x: 1000, y: 2000, dx: -100, dy: 200, now: 0.002)
        #expect(events.count == 3)
        #expect(events.allSatisfy { $0.pointerID == 0xFF })
        #expect(events[0].keycode == 3 && events[0].keyDown && events[0].keyRepeat == 1)
        #expect(events[1].text == "hola ✓")
        try assertEncodable(events)
    }

    @Test func touchMoveCoalescesAtMoveRateAndUsesFreshIDs() throws {
        let delivery = InputDelivery()
        let down = delivery.touch(kind: .touchDown, pointerID: 1, x: 10, y: 20, pressure: 30, now: 0)
        delivery.handleAck(inputID: try #require(down.first?.inputID))

        let move0 = delivery.touch(kind: .touchMove, pointerID: 1, x: 11, y: 21, pressure: 31, now: 0.1)
        #expect(move0.map(\.kind) == [.touchMove])
        #expect(move0.map(\.inputID) == [2])

        // Within 1/120s: coalesced, not emitted.
        #expect(delivery.touch(kind: .touchMove, pointerID: 1, x: 12, y: 22, pressure: 32, now: 0.102).isEmpty)
        #expect(delivery.touch(kind: .touchMove, pointerID: 1, x: 13, y: 23, pressure: 33, now: 0.105).isEmpty)

        let flushed = delivery.handleTick(now: 0.1 + 1.0 / 120.0)
        #expect(flushed.count == 1)
        #expect(flushed[0].kind == .touchMove)
        #expect(flushed[0].pointerID == 1)
        #expect(flushed[0].xNorm == 13 && flushed[0].yNorm == 23 && flushed[0].pressure == 33)
        #expect(flushed[0].inputID == 3)

        // Moves are never ACKed/retried and ACKs for them are ignored.
        delivery.handleAck(inputID: flushed[0].inputID)
        #expect(delivery.handleTick(now: 0.12).isEmpty)
    }

    @Test func multipleCoalescedMovesFlushTogetherInPointerOrder() throws {
        let delivery = InputDelivery()
        _ = delivery.touch(kind: .touchDown, pointerID: 3, x: 0, y: 0, pressure: 0, now: 0)
        _ = delivery.touch(kind: .touchDown, pointerID: 1, x: 0, y: 0, pressure: 0, now: 0)
        delivery.handleAck(inputID: 1)
        delivery.handleAck(inputID: 2)

        let first = delivery.touch(kind: .touchMove, pointerID: 3, x: 1, y: 2, pressure: 3, now: 0.1)
        #expect(first.map(\.inputID) == [3])
        #expect(delivery.handleTick(now: 0.101).isEmpty)
        #expect(delivery.touch(kind: .touchMove, pointerID: 1, x: 4, y: 5, pressure: 6, now: 0.101).isEmpty)
        #expect(delivery.touch(kind: .touchMove, pointerID: 3, x: 7, y: 8, pressure: 9, now: 0.102).isEmpty)

        let flushed = delivery.handleTick(now: 0.1 + 1.0 / 120.0)
        #expect(flushed.map(\.pointerID) == [1, 3])
        #expect(flushed[0].xNorm == 4 && flushed[0].yNorm == 5 && flushed[0].pressure == 6)
        #expect(flushed[1].xNorm == 7 && flushed[1].yNorm == 8 && flushed[1].pressure == 9)
        #expect(flushed.map(\.inputID) == [4, 5])
    }

    @Test func scrollCoalescesAtScrollRateAndClampsDelta() throws {
        let delivery = InputDelivery()
        let first = delivery.scroll(x: 100, y: 200, dx: Int16.min, dy: Int16.max, now: 0)
        #expect(first.count == 1)
        #expect(first[0].kind == .scroll)
        #expect(first[0].pointerID == 0xFF)
        #expect(first[0].xNorm == 100 && first[0].yNorm == 200)
        #expect(first[0].scrollDX == -32_767 && first[0].scrollDY == 32_767)
        #expect(first[0].inputID == 1)

        // Coalesced within 1/60s; the latest scroll wins.
        #expect(delivery.scroll(x: 1, y: 2, dx: 10, dy: 20, now: 0.005).isEmpty)
        #expect(delivery.scroll(x: 3, y: 4, dx: 30, dy: 40, now: 0.01).isEmpty)

        let emitted = delivery.handleTick(now: 1.0 / 60.0)
        #expect(emitted.count == 1)
        #expect(emitted[0].xNorm == 3 && emitted[0].yNorm == 4)
        #expect(emitted[0].scrollDX == 30 && emitted[0].scrollDY == 40)
        #expect(emitted[0].inputID == 2)

        // Fire-and-forget: ACKs are ignored and nothing is retried.
        delivery.handleAck(inputID: 2)
        #expect(delivery.handleTick(now: 1.0 / 60.0 + 1.0 / 60.0).isEmpty)
        try assertEncodable(first + emitted)
    }

    @Test func handleNewPeerCancelsRetriesDiscardsCoalescedAndEmitsCancels() throws {
        let delivery = InputDelivery()
        let down0 = delivery.touch(kind: .touchDown, pointerID: 0, x: 100, y: 200, pressure: 300, now: 0)
        let down1 = delivery.touch(kind: .touchDown, pointerID: 1, x: 400, y: 500, pressure: 600, now: 0.001)
        let key = delivery.key(keycode: 4, down: true, repeat: 0, now: 0.002)
        let text = delivery.text("hola", now: 0.003)
        let scroll1 = delivery.scroll(x: 5, y: 6, dx: 7, dy: 8, now: 0.004)
        #expect(scroll1.count == 1)
        #expect(delivery.scroll(x: 9, y: 9, dx: 9, dy: 9, now: 0.005).isEmpty)
        let move0 = delivery.touch(kind: .touchMove, pointerID: 0, x: 111, y: 222, pressure: 333, now: 0.004)
        #expect(move0.count == 1)
        #expect(delivery.touch(kind: .touchMove, pointerID: 0, x: 112, y: 223, pressure: 334, now: 0.005).isEmpty)
        #expect(delivery.touch(kind: .touchMove, pointerID: 1, x: 444, y: 555, pressure: 666, now: 0.005).isEmpty)

        let pendingIDsBefore = [down0, down1, key, text, scroll1, move0]
            .flatMap { $0.map(\.inputID) }
        #expect(pendingIDsBefore == [1, 2, 3, 4, 5, 6])

        let cancels = delivery.handleNewPeer(activePointers: [0, 5])
        #expect(cancels.map(\.kind) == [.touchCancel, .touchCancel, .touchCancel])
        #expect(cancels.map(\.pointerID) == [0, 5, 1])
        #expect(cancels.map(\.inputID) == [7, 8, 9])
        #expect(cancels[0].xNorm == 112 && cancels[0].yNorm == 223 && cancels[0].pressure == 334)
        #expect(cancels[1].xNorm == 0 && cancels[1].yNorm == 0 && cancels[1].pressure == 0)
        #expect(cancels[2].xNorm == 444 && cancels[2].yNorm == 555 && cancels[2].pressure == 666)
        try assertEncodable(cancels)

        // Old pending discrete events are not retried; only fresh cancels are.
        #expect(delivery.handleTick(now: 0.035) == cancels)
        for cancel in cancels {
            delivery.handleAck(inputID: cancel.inputID)
        }
        #expect(delivery.handleTick(now: 0.04).isEmpty)

        // Local active pointers and last touch state were cleared.
        #expect(delivery.cancelAll(now: 0.05).isEmpty)
        let second = delivery.handleNewPeer(activePointers: [0])
        #expect(second.count == 1)
        #expect(second[0].kind == .touchCancel)
        #expect(second[0].pointerID == 0)
        #expect(second[0].xNorm == 0 && second[0].yNorm == 0 && second[0].pressure == 0)
        #expect(second[0].inputID == 10)
    }

    @Test func cancelAllCancelsActivePointersWithLastCoordinates() throws {
        let delivery = InputDelivery()
        _ = delivery.touch(kind: .touchDown, pointerID: 2, x: 10, y: 20, pressure: 30, now: 0)
        _ = delivery.touch(kind: .touchDown, pointerID: 0, x: 40, y: 50, pressure: 60, now: 0.001)
        _ = delivery.touch(kind: .touchMove, pointerID: 2, x: 11, y: 21, pressure: 31, now: 0.002)
        let up = delivery.touch(kind: .touchUp, pointerID: 0, x: 41, y: 51, pressure: 61, now: 0.003)
        #expect(up.map(\.inputID) == [4])

        let cancels = delivery.cancelAll(now: 0.1)
        #expect(cancels.count == 1)
        let cancel = try #require(cancels.first)
        #expect(cancel.kind == .touchCancel)
        #expect(cancel.pointerID == 2)
        #expect(cancel.xNorm == 11 && cancel.yNorm == 21 && cancel.pressure == 31)
        #expect(cancel.inputID == 5)

        #expect(delivery.cancelAll(now: 0.2).isEmpty)

        // Fresh cancel is discrete/pending; clear earlier pending events first.
        delivery.handleAck(inputID: 1)
        delivery.handleAck(inputID: 2)
        delivery.handleAck(inputID: 4)
        #expect(delivery.handleTick(now: 0.13) == [cancel])
        try assertEncodable(cancels)
    }

    @Test func invalidPointerIDsAreIgnored() throws {
        let delivery = InputDelivery()
        #expect(delivery.touch(kind: .touchDown, pointerID: 10, x: 1, y: 2, pressure: 3, now: 0).isEmpty)
        #expect(delivery.touch(kind: .touchMove, pointerID: 0xFF, x: 1, y: 2, pressure: 3, now: 0).isEmpty)
        #expect(delivery.touch(kind: .touchUp, pointerID: 200, x: 1, y: 2, pressure: 3, now: 0).isEmpty)
        #expect(delivery.cancelAll(now: 1).isEmpty)
        #expect(delivery.handleNewPeer(activePointers: [10, 0xFF]).isEmpty)

        // Nothing consumed the monotonic ID.
        let down = delivery.touch(kind: .touchDown, pointerID: 0, x: 1, y: 2, pressure: 3, now: 1)
        #expect(down.first?.inputID == 1)
        try assertEncodable(down)
    }
}
