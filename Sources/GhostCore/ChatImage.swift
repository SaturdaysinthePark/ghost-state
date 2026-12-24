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
        guard let flat = upright(data, longestSide: longestSide) else { return nil }
        return encoded(flat, .jpeg, [kCGImageDestinationLossyCompressionQuality: 0.85])
    }

    /// The picture upright, no larger than `longestSide`, on white where it was see-through.
    static func upright(_ data: Data, longestSide: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: longestSide] as CFDictionary),
              // Onto white: a JPEG has no transparency, and a see-through background would turn black.
              let canvas = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        canvas.setFillColor(CGColor(gray: 1, alpha: 1)); canvas.fill(area); canvas.draw(image, in: area)
        return canvas.makeImage()
    }

    static func encoded(_ image: CGImage, _ type: UTType, _ options: [CFString: Any] = [:]) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// A mask for changing part of a picture, at the picture's size: white where it may change. OpenAI's
    /// masks are see-through there instead; one with no see-through part is taken as drawn.
    static func mask(_ data: Data, width: Int, height: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        var gray = [UInt8](repeating: 0, count: width * height)
        func draw(_ info: CGImageAlphaInfo) -> Bool {
            gray.withUnsafeMutableBytes { p in
                guard let c = CGContext(data: p.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: info.rawValue) else { return false }
                c.draw(image, in: area); return true
            }
        }
        if ![.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo), draw(.alphaOnly), gray.contains(where: { $0 < 128 }) {
            for i in gray.indices { gray[i] = 255 - gray[i] }
        } else {
            for i in gray.indices { gray[i] = 0 }
            guard draw(.none) else { return nil }
        }
        guard let provider = CGDataProvider(data: Data(gray) as CFData),
              let out = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return encoded(out, .png)
    }

    static func part(_ jpeg: Data) -> JSONValue {
        ["type": "image_url", "image_url": ["url": .string("data:image/jpeg;base64," + jpeg.base64EncodedString())]]
    }

    /// The installed engines that can show this model a picture; none when it reads text only.
    public static func engines(for m: ModelRecord) -> [String] {
        let able: Set<String>
        if m.format == .gguf { able = m.companions.visionProjector == nil ? [] : ["llamacpp", "splash", "lmstudio"] }
        else if m.format == .safetensors { able = !MLXVLMAdapter.takesMedia(m.path) ? [] : Set(["mlx-vlm", "omlx"] + (SplashAdapter.hasPictureSettings(m.path) ? ["splash"] : [])) }
        else { able = [] }
        return m.engines.filter(able.contains)
    }
}
