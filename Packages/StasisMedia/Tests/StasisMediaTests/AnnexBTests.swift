import Foundation
import Testing
@testable import StasisMedia

@Suite("AnnexB")
struct AnnexBTests {
    @Test func parseSingleNALWithFourByteStartCode() throws {
        let data = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0xAA, 0xBB])
        let nals = try AnnexB.parse(data)
        #expect(nals == [Data([0x65, 0xAA, 0xBB])])
    }

    @Test func parseSingleNALWithThreeByteStartCode() throws {
        let data = Data([0x00, 0x00, 0x01, 0x67, 0x42, 0xC0])
        let nals = try AnnexB.parse(data)
        #expect(nals == [Data([0x67, 0x42, 0xC0])])
    }

    @Test func parseMultipleNALsWithMixedStartCodes() throws {
        let first = Data([0x67, 0x42, 0xC0, 0x1E])
        let second = Data([0x68, 0xCE, 0x3C, 0x80])
        let third = Data([0x65, 0x88, 0x84, 0x21])
        var stream = Data([0x00, 0x00, 0x00, 0x01])
        stream.append(first)
        stream.append(contentsOf: [0x00, 0x00, 0x01])
        stream.append(second)
        stream.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        stream.append(third)

        let nals = try AnnexB.parse(stream)
        #expect(nals == [first, second, third])
    }

    @Test func parseLeadingZerosBeforeFirstStartCode() throws {
        let data = Data([0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x65, 0x01, 0x02])
        let nals = try AnnexB.parse(data)
        #expect(nals == [Data([0x65, 0x01, 0x02])])
    }

    @Test func parseTrailingZeroBytes() throws {
        let data = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0xAA, 0xBB, 0x00, 0x00, 0x00])
        let nals = try AnnexB.parse(data)
        #expect(nals == [Data([0x65, 0xAA, 0xBB])])
    }

    @Test func parseZerosBeforeNextStartCodeAreNotPartOfPreviousNAL() throws {
        let data = Data([
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x00, 0x00, 0x01, 0x68, 0xCE,
        ])
        let nals = try AnnexB.parse(data)
        #expect(nals == [Data([0x67, 0x42]), Data([0x68, 0xCE])])
    }

    @Test func parseDropsEmptyUnitsBetweenStartCodes() throws {
        let data = Data([0x00, 0x00, 0x01, 0x00, 0x00, 0x01, 0x65, 0x01])
        let nals = try AnnexB.parse(data)
        #expect(nals == [Data([0x65, 0x01])])
    }

    @Test func parseEmptyInputReturnsNoNALs() throws {
        let nals = try AnnexB.parse(Data())
        #expect(nals.isEmpty)
    }

    @Test func parseTruncatedStartCodeThrowsInvalidNAL() {
        let truncated = Data([0x00, 0x00, 0x01])
        #expect(throws: MediaError.invalidNAL) {
            try AnnexB.parse(truncated)
        }
    }

    @Test func parseOnlyStartCodeWithNoPayloadThrowsInvalidNAL() {
        let truncated = Data([0x00, 0x00, 0x00, 0x01])
        #expect(throws: MediaError.invalidNAL) {
            try AnnexB.parse(truncated)
        }
    }

    @Test func parsePartialStartCodeThrowsInvalidNAL() {
        #expect(throws: MediaError.invalidNAL) {
            try AnnexB.parse(Data([0x00, 0x00]))
        }
    }

    @Test func parseGarbageWithoutStartCodeThrowsInvalidNAL() {
        #expect(throws: MediaError.invalidNAL) {
            try AnnexB.parse(Data([0x65, 0xAA, 0xBB]))
        }
    }

    @Test func avccSerializesNALsWithFourByteBigEndianLengths() {
        let nals = [Data([0x65, 0x01]), Data([0x68, 0x02, 0x03])]
        let avcc = AnnexB.avcc(from: nals)
        let expected = Data([
            0x00, 0x00, 0x00, 0x02, 0x65, 0x01,
            0x00, 0x00, 0x00, 0x03, 0x68, 0x02, 0x03,
        ])
        #expect(avcc == expected)
    }

    @Test func avccEmptyListProducesEmptyData() {
        #expect(AnnexB.avcc(from: []).isEmpty)
    }
}
