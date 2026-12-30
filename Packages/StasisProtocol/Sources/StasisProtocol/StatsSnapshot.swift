import Foundation

public struct StatsSnapshot: Equatable, Sendable {
    public var rttUS: UInt32
    public var decodeUS: UInt32
    public var lossPermille: UInt16
    public var fpsX100: UInt16

    public init(rttUS: UInt32, decodeUS: UInt32, lossPermille: UInt16, fpsX100: UInt16) {
        self.rttUS = rttUS
        self.decodeUS = decodeUS
        self.lossPermille = lossPermille
        self.fpsX100 = fpsX100
    }
}
