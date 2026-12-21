import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture sent with a chat message.
public enum ChatImage {
    /// Longest side sent. Models scale larger ones down themselves, after spending memory and tokens on them.
    public static let longestSide = 1568

    /// A picture file's data as a JPEG no larger than models use, upright, without its metadata (a
    /// photo's says where it was taken). Nil when it isn't a picture macOS can read.
    public static func prepared(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: longestSide] as CFDictionary),
              // Onto white: a JPEG has no transparency, and a see-through background would turn black.
              let canvas = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        canvas.setFillColor(CGColor(gray: 1, alpha: 1)); canvas.fill(area); canvas.draw(image, in: area)
        let out = NSMutableData()
        guard let flat = canvas.makeImage(), let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, flat, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    static func part(_ jpeg: Data) -> JSONValue {
        ["type": "image_url", "image_url": ["url": .string("data:image/jpeg;base64," + jpeg.base64EncodedString())]]
    }

    /// The installed engines that can show this model a picture; none when it reads text only.
    public static func engines(for m: ModelRecord) -> [String] {
        let able: Set<String>
        if m.format == .gguf { able = m.companions.visionProjector == nil ? [] : ["llamacpp", "splash", "lmstudio"] }
        else if m.format == .safetensors { able = MLXVLMAdapter.takesMedia(m.path) ? ["mlx-vlm", "omlx"] : [] }
        else { able = [] }
        return m.engines.filter(able.contains)
    }
}
