import Foundation

public enum InputKind: UInt8, CaseIterable, Sendable {
    case touchDown = 1
    case touchMove = 2
    case touchUp = 3
    case touchCancel = 4
    case key = 5
    case text = 6
    case scroll = 7
    case clipboard = 8

    var isTouch: Bool {
        switch self {
        case .touchDown, .touchMove, .touchUp, .touchCancel:
            true
        case .key, .text, .scroll, .clipboard:
            false
        }
    }
}

public struct InputEvent: Equatable, Sendable {
    private static let maxTouchPointerID: UInt8 = 9
    private static let nonTouchPointerID: UInt8 = 0xFF
    private static let maxTextLength = 256
    private static let touchBodySize = 6
    private static let keyBodySize = 7
    private static let scrollBodySize = 8

    public var inputID: UInt32
    public var kind: InputKind
    public var pointerID: UInt8
    public var flags: UInt8
    public var xNorm: UInt16
    public var yNorm: UInt16
    public var pressure: UInt16
    public var keycode: UInt32
    public var keyDown: Bool
    public var keyRepeat: UInt16
    public var text: String
    public var scrollDX: Int16
    public var scrollDY: Int16

    public init(
        inputID: UInt32,
        kind: InputKind,
        pointerID: UInt8 = 0xFF,
        flags: UInt8 = 0,
        xNorm: UInt16 = 0,
        yNorm: UInt16 = 0,
        pressure: UInt16 = 0,
        keycode: UInt32 = 0,
        keyDown: Bool = true,
        keyRepeat: UInt16 = 0,
        text: String = "",
        scrollDX: Int16 = 0,
        scrollDY: Int16 = 0
    ) {
        self.inputID = inputID
        self.kind = kind
        self.pointerID = pointerID
        self.flags = flags
        self.xNorm = xNorm
        self.yNorm = yNorm
        self.pressure = pressure
        self.keycode = keycode
        self.keyDown = keyDown
        self.keyRepeat = keyRepeat
        self.text = text
        self.scrollDX = scrollDX
        self.scrollDY = scrollDY
    }

    public func encoded() throws -> Data {
        guard inputID != 0 else { throw ProtocolError.invalidInput }
        var body: [UInt8]

        if kind.isTouch {
            guard pointerID <= Self.maxTouchPointerID else {
                throw ProtocolError.invalidInput
            }
            body = []
            body.append(contentsOf: be16(xNorm))
            body.append(contentsOf: be16(yNorm))
            body.append(contentsOf: be16(pressure))
        } else {
            guard pointerID == Self.nonTouchPointerID else {
                throw ProtocolError.invalidInput
            }
            switch kind {
            case .touchDown, .touchMove, .touchUp, .touchCancel:
                throw ProtocolError.invalidInput
            case .key:
                body = []
                body.append(contentsOf: be32(keycode))
                body.append(keyDown ? 0 : 1)
                body.append(contentsOf: be16(keyRepeat))
            case .text, .clipboard:
                let utf8 = Array(text.utf8)
                guard !utf8.isEmpty, utf8.count <= Self.maxTextLength else {
                    throw ProtocolError.invalidInput
                }
                body = utf8
            case .scroll:
                body = []
                body.append(contentsOf: be16(xNorm))
                body.append(contentsOf: be16(yNorm))
                body.append(contentsOf: be16(UInt16(bitPattern: scrollDX)))
                body.append(contentsOf: be16(UInt16(bitPattern: scrollDY)))
            }
        }

        var bytes = [UInt8]()
        bytes.reserveCapacity(UDPConstants.inputHeaderSize + body.count)
        bytes.append(contentsOf: be32(inputID))
        bytes.append(kind.rawValue)
        bytes.append(pointerID)
        bytes.append(flags)
        bytes.append(0)
        bytes.append(contentsOf: body)
        return Data(bytes)
    }

    public init(decoding payload: Data) throws {
        guard payload.count >= UDPConstants.inputHeaderSize else {
            throw ProtocolError.invalidInput
        }
        let bytes = [UInt8](payload)
        guard bytes[7] == 0 else { throw ProtocolError.invalidInput }
        let inputID = readUInt32BE(bytes, 0)
        guard inputID != 0 else { throw ProtocolError.invalidInput }
        guard let kind = InputKind(rawValue: bytes[4]) else {
            throw ProtocolError.invalidInput
        }
        let pointerID = bytes[5]
        let flags = bytes[6]
        let body = Array(bytes[UDPConstants.inputHeaderSize...])

        var event = InputEvent(inputID: inputID, kind: kind, pointerID: pointerID, flags: flags)

        if kind.isTouch {
            guard pointerID <= Self.maxTouchPointerID,
                  body.count == Self.touchBodySize else {
                throw ProtocolError.invalidInput
            }
            event.xNorm = readUInt16BE(body, 0)
            event.yNorm = readUInt16BE(body, 2)
            event.pressure = readUInt16BE(body, 4)
        } else {
            guard pointerID == Self.nonTouchPointerID else {
                throw ProtocolError.invalidInput
            }
            switch kind {
            case .touchDown, .touchMove, .touchUp, .touchCancel:
                throw ProtocolError.invalidInput
            case .key:
                guard body.count == Self.keyBodySize else {
                    throw ProtocolError.invalidInput
                }
                event.keycode = readUInt32BE(body, 0)
                switch body[4] {
                case 0: event.keyDown = true
                case 1: event.keyDown = false
                default: throw ProtocolError.invalidInput
                }
                event.keyRepeat = readUInt16BE(body, 5)
            case .text, .clipboard:
                guard !body.isEmpty, body.count <= Self.maxTextLength,
                      let text = String(bytes: body, encoding: .utf8) else {
                    throw ProtocolError.invalidInput
                }
                event.text = text
            case .scroll:
                guard body.count == Self.scrollBodySize else {
                    throw ProtocolError.invalidInput
                }
                event.xNorm = readUInt16BE(body, 0)
                event.yNorm = readUInt16BE(body, 2)
                event.scrollDX = Int16(bitPattern: readUInt16BE(body, 4))
                event.scrollDY = Int16(bitPattern: readUInt16BE(body, 6))
            }
        }
        self = event
    }
}
