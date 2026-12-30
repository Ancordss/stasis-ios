import Foundation

/// Mapping of client keys to the input protocol (KEY / TEXT).
enum KeyboardMapping {
    // Android keycodes used by the controls and the hardware keyboard.
    static let keycodeHome: UInt32 = 3
    static let keycodeBack: UInt32 = 4
    static let keycodeDPadUp: UInt32 = 19
    static let keycodeDPadDown: UInt32 = 20
    static let keycodeDPadLeft: UInt32 = 21
    static let keycodeDPadRight: UInt32 = 22
    static let keycodeTab: UInt32 = 61
    static let keycodeEnter: UInt32 = 66
    static let keycodeDelete: UInt32 = 67
    static let keycodeAppSwitch: UInt32 = 187

    static let maxTextChunkBytes = 256

    /// Splits text into UTF-8 chunks of up to 256 bytes without splitting code points.
    static func chunkText(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var chunks: [String] = []
        var current = ""
        var currentBytes = 0

        for scalar in text.unicodeScalars {
            let scalarString = String(scalar)
            let byteCount = scalarString.utf8.count
            if currentBytes + byteCount > maxTextChunkBytes {
                if !current.isEmpty {
                    chunks.append(current)
                }
                current = ""
                currentBytes = 0
            }
            current.unicodeScalars.append(scalar)
            currentBytes += byteCount
        }

        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }
}
