import AppKit
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

enum PairingQRImageError: Error, LocalizedError {
    case generationFailed

    var errorDescription: String? {
        "Could not generate QR image"
    }
}

@MainActor
enum PairingQRImage {
    static func write(uri: String, to url: URL) throws {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(uri.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else {
            throw PairingQRImageError.generationFailed
        }
        let context = CIContext()
        let extent = output.extent.integral
        guard let native = context.createCGImage(output, from: extent),
              native.width > 0, native.height > 0 else {
            throw PairingQRImageError.generationFailed
        }

        let scale = 12
        let width = native.width * scale
        let height = native.height * scale
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw PairingQRImageError.generationFailed
        }
        bitmap.interpolationQuality = .none
        bitmap.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.draw(native, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let finalImage = bitmap.makeImage() else {
            throw PairingQRImageError.generationFailed
        }
        let representation = NSBitmapImageRep(cgImage: finalImage)
        guard let png = representation.representation(using: .png, properties: [:]) else {
            throw PairingQRImageError.generationFailed
        }
        try png.write(to: url, options: .atomic)
    }

    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
