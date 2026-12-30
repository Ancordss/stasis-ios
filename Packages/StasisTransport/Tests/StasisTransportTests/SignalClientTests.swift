import Foundation
import Testing
@testable import StasisTransport

@Suite("SignalMessageCodec")
struct SignalMessageCodecTests {
    @Test func decodesStateWithOptionalParams() throws {
        let json = #"{"type":"state","state":"active","params":{"width":720,"height":1600,"dpi":320,"fps":30,"video_codec":"h264","video_bitrate_kbps":3000,"audio_codec":"aac"}}"#
        let event = try #require(SignalMessageCodec.decode(json))
        guard case .state(let state, let params, let reason) = event else {
            Issue.record("expected state event")
            return
        }
        #expect(state == .active)
        #expect(params?.width == 720)
        #expect(params?.video_codec == "h264")
        #expect(reason == nil)
    }

    @Test func decodesStateWithoutParamsAndReasons() throws {
        #expect(SignalMessageCodec.decode(#"{"type":"state","state":"preparing"}"#) == .state(.preparing, nil, reason: nil))
        #expect(SignalMessageCodec.decode(#"{"type":"state","state":"suspended","reason":"udp_inactivity"}"#) == .state(.suspended, nil, reason: "udp_inactivity"))
        #expect(SignalMessageCodec.decode(#"{"type":"state","state":"closed","reason":"grace_expired"}"#) == .state(.closed, nil, reason: "grace_expired"))
    }

    @Test func decodesErrorAndPong() throws {
        #expect(SignalMessageCodec.decode(#"{"type":"error","code":"bitrate_not_supported","message":"no"}"#) == .error(code: "bitrate_not_supported", message: "no"))
        #expect(SignalMessageCodec.decode(#"{"type":"pong","id":7}"#) == .pong(id: 7))
    }

    @Test func ignoresUnknownOrInvalid() {
        #expect(SignalMessageCodec.decode(#"{"type":"something"}"#) == nil)
        #expect(SignalMessageCodec.decode("not json") == nil)
    }

    @Test func encodesOutbound() throws {
        #expect(try SignalMessageCodec.encode(.suspend) == #"{"type":"suspend"}"#)
        #expect(try SignalMessageCodec.encode(.close) == #"{"type":"close"}"#)
        #expect(try SignalMessageCodec.encode(.ping(id: 3)) == #"{"type":"ping","id":3}"#)
    }
}
