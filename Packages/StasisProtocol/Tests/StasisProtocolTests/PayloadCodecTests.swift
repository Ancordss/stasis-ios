import Foundation
import Testing
@testable import StasisProtocol

private func hexData(_ hex: String) -> Data {
    let cleaned = hex.filter { !$0.isWhitespace }
    precondition(cleaned.count.isMultiple(of: 2))
    var data = Data()
    data.reserveCapacity(cleaned.count / 2)
    var index = cleaned.startIndex
    while index < cleaned.endIndex {
        let next = cleaned.index(index, offsetBy: 2)
        guard let byte = UInt8(cleaned[index..<next], radix: 16) else {
            preconditionFailure("invalid hex")
        }
        data.append(byte)
        index = next
    }
    return data
}

private func byteArray(_ data: Data) -> [UInt8] {
    [UInt8](data)
}

@Suite("VideoShard and payload models")
struct VideoShardTests {
    private func goldenShard() -> VideoShard {
        VideoShard(
            frameID: 1,
            ptsMicros: 123456,
            keyframe: true,
            config: true,
            parity: false,
            groupID: 0,
            shardIndex: 2,
            groupDataShards: 4,
            groupParityShards: 1,
            frameSize: 4096,
            data: Data(repeating: 0xa5, count: 1024)
        )
    }

    private let goldenHeaderHex = "00000001000000000001e24003000000000200040001000010000000"

    private func goldenPayload() -> Data {
        hexData(goldenHeaderHex) + Data(repeating: 0xa5, count: 1024)
    }

    @Test func goldenEncodeDecodeAndRoundTrip() throws {
        let shard = goldenShard()
        let encoded = try shard.encoded()
        #expect(encoded == goldenPayload())
        #expect(encoded.count == 1052)

        let decoded = try VideoShard(decoding: encoded)
        #expect(decoded == shard)
        #expect(decoded.frameID == 1)
        #expect(decoded.ptsMicros == 123456)
        #expect(decoded.keyframe)
        #expect(decoded.config)
        #expect(!decoded.parity)
        #expect(decoded.groupID == 0)
        #expect(decoded.shardIndex == 2)
        #expect(decoded.groupDataShards == 4)
        #expect(decoded.groupParityShards == 1)
        #expect(decoded.frameSize == 4096)
        #expect(decoded.data == Data(repeating: 0xa5, count: 1024))
    }

    @Test func parityShardUsesBit2() throws {
        var shard = goldenShard()
        shard.parity = true
        shard.shardIndex = 4
        let encoded = try shard.encoded()
        var expectedHeader = byteArray(hexData(goldenHeaderHex))
        expectedHeader[12] |= 0x04
        expectedHeader[16] = 0
        expectedHeader[17] = 4
        #expect(encoded.prefix(28) == Data(expectedHeader))
        #expect(try VideoShard(decoding: encoded) == shard)
    }

    @Test func negativePtsRoundTrips() throws {
        var shard = goldenShard()
        shard.ptsMicros = -1
        let decoded = try VideoShard(decoding: try shard.encoded())
        #expect(decoded.ptsMicros == -1)
        #expect(decoded == shard)
    }

    @Test func rejectsBadLength() {
        let payload = goldenPayload()
        #expect(throws: ProtocolError.invalidShard) { _ = try VideoShard(decoding: payload.dropLast()) }
        #expect(throws: ProtocolError.invalidShard) { _ = try VideoShard(decoding: payload + Data([0])) }
        #expect(throws: ProtocolError.invalidShard) { _ = try VideoShard(decoding: Data()) }
    }

    @Test func rejectsUnknownFlagsAndReservedBytes() {
        let original = byteArray(goldenPayload())

        var unknownFlags = original
        unknownFlags[12] |= 0x08
        #expect(throws: ProtocolError.invalidShard) { _ = try VideoShard(decoding: Data(unknownFlags)) }

        for reservedOffset in [13, 26, 27] {
            var reserved = original
            reserved[reservedOffset] = 1
            #expect(throws: ProtocolError.invalidShard) {
                _ = try VideoShard(decoding: Data(reserved))
            }
        }
    }

    @Test func rejectsInvalidGroupCountsAndIndex() {
        let original = byteArray(goldenPayload())

        var kZero = original
        kZero[18] = 0
        kZero[19] = 0
        #expect(throws: ProtocolError.invalidShard) { _ = try VideoShard(decoding: Data(kZero)) }

        var kTooLarge = original
        kTooLarge[18] = 0
        kTooLarge[19] = 65
        #expect(throws: ProtocolError.invalidShard) { _ = try VideoShard(decoding: Data(kTooLarge)) }

        var rTooLarge = original
        rTooLarge[20] = 0
        rTooLarge[21] = 17
        #expect(throws: ProtocolError.invalidShard) { _ = try VideoShard(decoding: Data(rTooLarge)) }

        var indexOutOfRange = original
        indexOutOfRange[16] = 0
        indexOutOfRange[17] = 5
        #expect(throws: ProtocolError.invalidShard) {
            _ = try VideoShard(decoding: Data(indexOutOfRange))
        }
    }

    @Test func rejectsParityIndexMismatch() {
        let original = byteArray(goldenPayload())

        var parityOnDataIndex = original
        parityOnDataIndex[12] |= 0x04 // parity=true with shard index 2 (< k=4)
        #expect(throws: ProtocolError.invalidShard) {
            _ = try VideoShard(decoding: Data(parityOnDataIndex))
        }

        var noParityOnParityIndex = original
        noParityOnParityIndex[16] = 0
        noParityOnParityIndex[17] = 4 // shard index >= k, parity=false
        #expect(throws: ProtocolError.invalidShard) {
            _ = try VideoShard(decoding: Data(noParityOnParityIndex))
        }
    }

    @Test func rejectsZeroFrameSizeAndEncodeValidation() {
        var zeroFrameSize = byteArray(goldenPayload())
        zeroFrameSize[22] = 0
        zeroFrameSize[23] = 0
        zeroFrameSize[24] = 0
        zeroFrameSize[25] = 0
        #expect(throws: ProtocolError.invalidShard) {
            _ = try VideoShard(decoding: Data(zeroFrameSize))
        }

        var badData = goldenShard()
        badData.data = Data(repeating: 0, count: 1023)
        #expect(throws: ProtocolError.invalidShard) { _ = try badData.encoded() }

        var zeroSize = goldenShard()
        zeroSize.frameSize = 0
        #expect(throws: ProtocolError.invalidShard) { _ = try zeroSize.encoded() }

        var badK = goldenShard()
        badK.groupDataShards = 0
        #expect(throws: ProtocolError.invalidShard) { _ = try badK.encoded() }

        var badR = goldenShard()
        badR.groupParityShards = 17
        #expect(throws: ProtocolError.invalidShard) { _ = try badR.encoded() }

        var badParity = goldenShard()
        badParity.parity = true
        #expect(throws: ProtocolError.invalidShard) { _ = try badParity.encoded() }
    }
}

@Suite("AudioPacket")
struct AudioPacketTests {
    @Test func goldenEncodeAndDecode() throws {
        let packet = AudioPacket(ptsMicros: 9001, config: true, payload: Data([0x01, 0x02, 0x03]))
        let golden = hexData("000000000000232901000000010203")
        #expect(try packet.encoded() == golden)
        let decoded = try AudioPacket(decoding: golden)
        #expect(decoded == packet)
        #expect(decoded.ptsMicros == 9001)
        #expect(decoded.config)
        #expect(decoded.payload == Data([0x01, 0x02, 0x03]))
    }

    @Test func configFalseUsesZeroFlags() throws {
        let packet = AudioPacket(ptsMicros: 9001, config: false, payload: Data([0x01, 0x02, 0x03]))
        let golden = hexData("000000000000232900000000010203")
        #expect(try packet.encoded() == golden)
        let decoded = try AudioPacket(decoding: golden)
        #expect(decoded == packet)
        #expect(!decoded.config)
    }

    @Test func rejectsEmptyAndTruncatedPayload() {
        let empty = AudioPacket(ptsMicros: 1, config: false, payload: Data())
        #expect(throws: ProtocolError.truncatedDatagram) { _ = try empty.encoded() }
        #expect(throws: ProtocolError.truncatedDatagram) { _ = try AudioPacket(decoding: Data()) }
        #expect(throws: ProtocolError.truncatedDatagram) {
            _ = try AudioPacket(decoding: hexData("000000000000232901000000"))
        }
        #expect(throws: ProtocolError.truncatedDatagram) {
            _ = try AudioPacket(decoding: hexData("0000000000002329010000"))
        }
    }

    @Test func rejectsTooLargePayload() throws {
        let tooLarge = Data(repeating: 0, count: UDPConstants.audioMaxDataSize + 1)
        let packet = AudioPacket(ptsMicros: 1, config: false, payload: tooLarge)
        #expect(throws: ProtocolError.datagramTooLarge) { _ = try packet.encoded() }
        let framed = hexData("000000000000000100000000") + tooLarge
        #expect(throws: ProtocolError.datagramTooLarge) { _ = try AudioPacket(decoding: framed) }

        let maxPacket = AudioPacket(ptsMicros: 1, config: false, payload: Data(repeating: 0, count: UDPConstants.audioMaxDataSize))
        #expect(try maxPacket.encoded().count == UDPConstants.audioMaxDataSize + UDPConstants.audioHeaderSize)
    }

    @Test func rejectsUnknownFlagsAndReservedBytes() {
        let original = byteArray(hexData("000000000000232901000000010203"))

        for flagByte in [UInt8(0x02), 0x03, 0x80] {
            var flags = original
            flags[8] = flagByte
            #expect(throws: ProtocolError.invalidInput) {
                _ = try AudioPacket(decoding: Data(flags))
            }
        }
        for reservedOffset in [9, 10, 11] {
            var reserved = original
            reserved[reservedOffset] = 1
            #expect(throws: ProtocolError.invalidInput) {
                _ = try AudioPacket(decoding: Data(reserved))
            }
        }
    }
}

@Suite("InputEvent")
struct InputEventTests {
    private func assertGolden(_ event: InputEvent, _ hex: String) throws {
        let golden = hexData(hex)
        #expect(try event.encoded() == golden)
        let decoded = try InputEvent(decoding: golden)
        #expect(decoded == event)
    }

    @Test func goldenTouchDown() throws {
        try assertGolden(
            InputEvent(
                inputID: 1,
                kind: .touchDown,
                pointerID: 0,
                xNorm: 32768,
                yNorm: 16384,
                pressure: 65535
            ),
            "000000010100000080004000ffff"
        )
    }

    @Test func goldenKeyDown() throws {
        try assertGolden(
            InputEvent(inputID: 5, kind: .key, keycode: 4, keyDown: true, keyRepeat: 0),
            "0000000505ff000000000004000000"
        )
        let decoded = try InputEvent(decoding: hexData("0000000505ff000000000004010000"))
        #expect(decoded.kind == .key)
        #expect(decoded.keycode == 4)
        #expect(!decoded.keyDown)
    }

    @Test func goldenText() throws {
        try assertGolden(
            InputEvent(inputID: 7, kind: .text, text: "hola ✓"),
            "0000000706ff0000686f6c6120e29c93"
        )
    }

    @Test func goldenScroll() throws {
        try assertGolden(
            InputEvent(
                inputID: 9,
                kind: .scroll,
                xNorm: 1000,
                yNorm: 2000,
                scrollDX: -100,
                scrollDY: 200
            ),
            "0000000907ff000003e807d0ff9c00c8"
        )
    }

    @Test func goldenClipboard() throws {
        try assertGolden(
            InputEvent(inputID: 8, kind: .clipboard, text: "clip"),
            "0000000808ff0000636c6970"
        )
    }

    @Test func touchMoveUpCancelRoundTrip() throws {
        for kind in [InputKind.touchMove, .touchUp, .touchCancel] {
            let event = InputEvent(
                inputID: 2,
                kind: kind,
                pointerID: 9,
                xNorm: 1,
                yNorm: 2,
                pressure: 3
            )
            #expect(try InputEvent(decoding: try event.encoded()) == event)
        }
    }

    @Test func rejectsInvalidIDsAndTypes() {
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(inputID: 0, kind: .touchDown, pointerID: 0).encoded()
        }
        let touch = byteArray(hexData("000000010100000080004000ffff"))
        for typeByte in [UInt8(0), 9, 0xff] {
            var bytes = touch
            bytes[4] = typeByte
            #expect(throws: ProtocolError.invalidInput) {
                _ = try InputEvent(decoding: Data(bytes))
            }
        }
        var zeroID = touch
        zeroID[0] = 0
        zeroID[1] = 0
        zeroID[2] = 0
        zeroID[3] = 0
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: Data(zeroID))
        }
    }

    @Test func rejectsInvalidPointerIDs() {
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(inputID: 1, kind: .touchDown, pointerID: 10).encoded()
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(inputID: 1, kind: .touchDown, pointerID: 0xFF).encoded()
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(inputID: 1, kind: .key, pointerID: 0).encoded()
        }
        let touch = byteArray(hexData("000000010100000080004000ffff"))
        for pointer in [UInt8(10), 0xFF] {
            var bytes = touch
            bytes[5] = pointer
            #expect(throws: ProtocolError.invalidInput) {
                _ = try InputEvent(decoding: Data(bytes))
            }
        }
        var nonTouchPointer = byteArray(hexData("0000000505ff000000000004000000"))
        nonTouchPointer[5] = 0
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: Data(nonTouchPointer))
        }
    }

    @Test func rejectsInvalidText() {
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(inputID: 7, kind: .text, text: "").encoded()
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(inputID: 7, kind: .text, text: String(repeating: "a", count: 257)).encoded()
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(inputID: 8, kind: .clipboard, text: "").encoded()
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(inputID: 8, kind: .clipboard, text: String(repeating: "a", count: 257)).encoded()
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: hexData("0000000706ff0000"))
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: hexData("0000000808ff0000"))
        }
        let tooLongBody = hexData("0000000706ff0000") + Data(repeating: 0x61, count: 257)
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: tooLongBody)
        }
        let invalidUTF8 = hexData("0000000706ff0000") + Data([0xff, 0xfe])
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: invalidUTF8)
        }
    }

    @Test func rejectsReservedNonZeroTrailingAndBadBodyLengths() {
        let touch = byteArray(hexData("000000010100000080004000ffff"))
        var reserved = touch
        reserved[7] = 1
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: Data(reserved))
        }

        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: Data(touch + [0]))
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: hexData("0000000505ff000000000004000000") + Data([0]))
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: hexData("0000000907ff000003e807d0ff9c00c8") + Data([0]))
        }

        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: Data(touch.dropLast()))
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: hexData("0000000505ff000000000004000000").dropLast())
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: hexData("0000000907ff000003e807d0ff9c00c8").dropLast())
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: hexData("00000001"))
        }
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: hexData("000000010100000080004000ffff0000"))
        }
    }

    @Test func rejectsInvalidKeyAction() {
        var key = byteArray(hexData("0000000505ff000000000004000000"))
        key[12] = 2
        #expect(throws: ProtocolError.invalidInput) {
            _ = try InputEvent(decoding: Data(key))
        }
    }
}

@Suite("FeedbackMessage")
struct FeedbackMessageTests {
    private func assertGolden(_ message: FeedbackMessage, _ hex: String) throws {
        let golden = hexData(hex)
        #expect(try message.encoded() == golden)
        let decoded = try FeedbackMessage(decoding: golden)
        #expect(decoded == message)
    }

    @Test func goldenNack() throws {
        try assertGolden(
            FeedbackMessage(
                kind: .nack,
                frameID: 42,
                nacks: [NackEntry(groupID: 0, shardIndex: 1), NackEntry(groupID: 1, shardIndex: 3)]
            ),
            "010000002a00020000000100010003"
        )
    }

    @Test func goldenPli() throws {
        try assertGolden(
            FeedbackMessage(kind: .pli, frameID: 77),
            "020000004d"
        )
    }

    @Test func goldenStats() throws {
        try assertGolden(
            FeedbackMessage(
                kind: .stats,
                rttUS: 1000,
                decodeUS: 4000,
                lossPermille: 25,
                fpsX100: 3000
            ),
            "03000003e800000fa000190bb8"
        )
    }

    @Test func goldenBitrateRequest() throws {
        try assertGolden(
            FeedbackMessage(kind: .bitrateRequest, bitrateKbps: 15000),
            "0400003a98"
        )
    }

    @Test func goldenInputAck() throws {
        try assertGolden(
            FeedbackMessage(kind: .inputAck, inputID: 123),
            "050000007b"
        )
    }

    @Test func goldenKeepalive() throws {
        try assertGolden(
            FeedbackMessage(kind: .keepalive),
            "06"
        )
    }

    @Test func nackAllowsZeroAnd256Entries() throws {
        let empty = FeedbackMessage(kind: .nack, frameID: 5, nacks: [])
        #expect(try empty.encoded() == hexData("01000000050000"))
        #expect(try FeedbackMessage(decoding: try empty.encoded()) == empty)

        let entries = (0..<256).map { index in
            NackEntry(groupID: UInt16(index / 16), shardIndex: UInt16(index % 16))
        }
        let full = FeedbackMessage(kind: .nack, frameID: 9, nacks: entries)
        let encoded = try full.encoded()
        #expect(encoded.count == 1 + 4 + 2 + 4 * 256)
        #expect(try FeedbackMessage(decoding: encoded) == full)
    }

    @Test func rejectsTooManyNacks() {
        let entries = (0...256).map { NackEntry(groupID: 0, shardIndex: UInt16($0)) }
        #expect(throws: ProtocolError.invalidFeedback) {
            _ = try FeedbackMessage(kind: .nack, nacks: entries).encoded()
        }
        // Header declares 257 entries; count limit is checked before body length.
        #expect(throws: ProtocolError.invalidFeedback) {
            _ = try FeedbackMessage(decoding: hexData("010000002a0101"))
        }
        let huge = hexData("010000002a0101") + Data(repeating: 0, count: 4 * 257)
        #expect(throws: ProtocolError.invalidFeedback) {
            _ = try FeedbackMessage(decoding: huge)
        }
    }

    @Test func rejectsEmptyAndUnknownTypes() {
        #expect(throws: ProtocolError.invalidFeedback) {
            _ = try FeedbackMessage(decoding: Data())
        }
        for typeByte in [UInt8(0), 7, 255] {
            #expect(throws: ProtocolError.invalidFeedback) {
                _ = try FeedbackMessage(decoding: Data([typeByte]))
            }
        }
    }

    @Test func rejectsTrailingAndWrongLengths() {
        let invalidPayloads: [String] = [
            // NACK too short, body length mismatch, and trailing byte.
            "010000002a0002",
            "010000002a000200000001",
            "010000002a0002000000010001000300",
            // PLI short, long/trailing.
            "02000000",
            "020000004d00",
            "020000004d0000",
            // STATS short, trailing.
            "03000003e800000fa000190bb800",
            "03000003e800000fa000190b",
            // BITRATE_REQUEST short, trailing.
            "0400003a",
            "0400003a9800",
            // INPUT_ACK short, trailing.
            "05000000",
            "050000007b00",
            // KEEPALIVE trailing.
            "0600",
        ]
        for hex in invalidPayloads {
            #expect(throws: ProtocolError.invalidFeedback) {
                _ = try FeedbackMessage(decoding: hexData(hex))
            }
        }
        #expect(throws: ProtocolError.invalidFeedback) {
            _ = try FeedbackMessage(decoding: hexData("01000000"))
        }
        #expect(throws: ProtocolError.invalidFeedback) {
            _ = try FeedbackMessage(decoding: hexData("02"))
        }
        #expect(throws: ProtocolError.invalidFeedback) {
            _ = try FeedbackMessage(decoding: hexData("03"))
        }
        #expect(throws: ProtocolError.invalidFeedback) {
            _ = try FeedbackMessage(decoding: hexData("0400"))
        }
        #expect(throws: ProtocolError.invalidFeedback) {
            _ = try FeedbackMessage(decoding: hexData("05"))
        }
    }
}

@Suite("StatsSnapshot")
struct StatsSnapshotTests {
    @Test func initAndEquality() {
        let snapshot = StatsSnapshot(rttUS: 1000, decodeUS: 4000, lossPermille: 25, fpsX100: 3000)
        #expect(snapshot.rttUS == 1000)
        #expect(snapshot.decodeUS == 4000)
        #expect(snapshot.lossPermille == 25)
        #expect(snapshot.fpsX100 == 3000)
        #expect(snapshot == StatsSnapshot(rttUS: 1000, decodeUS: 4000, lossPermille: 25, fpsX100: 3000))
        #expect(snapshot != StatsSnapshot(rttUS: 1000, decodeUS: 4001, lossPermille: 25, fpsX100: 3000))
        #expect(snapshot != StatsSnapshot(rttUS: 0, decodeUS: 4000, lossPermille: 25, fpsX100: 3000))
        #expect(snapshot != StatsSnapshot(rttUS: 1000, decodeUS: 4000, lossPermille: 26, fpsX100: 3000))
        #expect(snapshot != StatsSnapshot(rttUS: 1000, decodeUS: 4000, lossPermille: 25, fpsX100: 3001))
    }
}
