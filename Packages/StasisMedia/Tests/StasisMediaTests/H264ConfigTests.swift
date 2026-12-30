import CoreMedia
import Foundation
import StasisProtocol
import Testing
@testable import StasisMedia

@Suite("H264Config")
struct H264ConfigTests {
    // Valid H.264 Baseline SPS/PPS (1280x720), without start codes.
    private static let sps = Data([
        0x67, 0x42, 0xC0, 0x1E, 0xDA, 0x01, 0x40, 0x16, 0xEC, 0x04, 0x00, 0x00,
        0x03, 0x00, 0x04, 0x00, 0x00, 0x03, 0x00, 0xF0, 0x3C, 0x60, 0xC6, 0x58,
    ])
    private static let pps = Data([0x68, 0xCE, 0x3C, 0x80])
    private static let aud = Data([0x09, 0xF0])
    private static let sei = Data([0x06, 0x05, 0x01, 0x02, 0x03])

    private static func annexB(_ nal: Data, startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]) -> Data {
        var data = Data(startCode)
        data.append(nal)
        return data
    }

    @Test func extractsSPSAndPPS() throws {
        var config = Self.annexB(Self.sps)
        config.append(Self.annexB(Self.pps, startCode: [0x00, 0x00, 0x01]))
        config.append(contentsOf: [0x00, 0x00])

        let sets = try H264Config.extract(fromAnnexB: config)
        #expect(sets == H264ParameterSets(sps: Self.sps, pps: Self.pps))
    }

    @Test func extractsParameterSetsRegardlessOfOrder() throws {
        var config = Self.annexB(Self.pps)
        config.append(Self.annexB(Self.sps))
        let sets = try H264Config.extract(fromAnnexB: config)
        #expect(sets == H264ParameterSets(sps: Self.sps, pps: Self.pps))
    }

    @Test func ignoresSEIAndAUDNALs() throws {
        var config = Self.annexB(Self.aud)
        config.append(Self.annexB(Self.sei))
        config.append(Self.annexB(Self.sps))
        config.append(Self.annexB(Self.pps))

        let sets = try H264Config.extract(fromAnnexB: config)
        #expect(sets == H264ParameterSets(sps: Self.sps, pps: Self.pps))
    }

    @Test func missingSPSThrowsConfigMissing() {
        let config = Self.annexB(Self.pps)
        #expect(throws: MediaError.configMissing) {
            try H264Config.extract(fromAnnexB: config)
        }
    }

    @Test func missingPPSThrowsConfigMissing() {
        let config = Self.annexB(Self.sps)
        #expect(throws: MediaError.configMissing) {
            try H264Config.extract(fromAnnexB: config)
        }
    }

    @Test func emptyPayloadThrowsConfigMissing() {
        #expect(throws: MediaError.configMissing) {
            try H264Config.extract(fromAnnexB: Data())
        }
    }

    @Test func combinesParameterSetsAcrossConfigPayloads() throws {
        let spsOnly = Self.annexB(Self.sps)
        let ppsOnly = Self.annexB(Self.pps)
        let sets = try H264Config.extract(fromAnnexB: [spsOnly, ppsOnly])
        #expect(sets == H264ParameterSets(sps: Self.sps, pps: Self.pps))
    }

    @Test func combinesParameterSetsAcrossConfigFrames() throws {
        let spsFrame = EncodedFrame(
            frameID: 0,
            ptsMicros: 0,
            keyframe: false,
            config: true,
            data: Self.annexB(Self.sps)
        )
        let ppsFrame = EncodedFrame(
            frameID: 1,
            ptsMicros: 0,
            keyframe: false,
            config: true,
            data: Self.annexB(Self.pps)
        )
        let sets = try H264Config.extract(fromFrames: [spsFrame, ppsFrame])
        #expect(sets == H264ParameterSets(sps: Self.sps, pps: Self.pps))
    }

    @Test func configFramesMissingEitherSetThrowsConfigMissing() {
        let spsFrame = EncodedFrame(
            frameID: 0,
            ptsMicros: 0,
            keyframe: false,
            config: true,
            data: Self.annexB(Self.sps)
        )
        #expect(throws: MediaError.configMissing) {
            try H264Config.extract(fromFrames: [spsFrame])
        }
        #expect(throws: MediaError.configMissing) {
            try H264Config.extract(fromFrames: [])
        }
    }

    @Test func makeFormatDescriptionFromValidParameterSets() throws {
        let sets = H264ParameterSets(sps: Self.sps, pps: Self.pps)
        let formatDescription = try sets.makeFormatDescription()
        let dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription)
        #expect(dimensions.width == 1280)
        #expect(dimensions.height == 720)
    }

    @Test func makeFormatDescriptionWithEmptyParameterSetsThrowsConfigMissing() {
        #expect(throws: MediaError.configMissing) {
            try H264ParameterSets(sps: Data(), pps: Self.pps).makeFormatDescription()
        }
        #expect(throws: MediaError.configMissing) {
            try H264ParameterSets(sps: Self.sps, pps: Data()).makeFormatDescription()
        }
    }
}
