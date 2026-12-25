import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ImageUtil {
    static func pixelSize(_ data: Data) -> CGSize? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }

    /// Квадратна JPEG-обкладинка, не більша за maxSide. iPod Classic краще працює з помірними обкладинками.
    static func normalizedCover(_ data: Data, maxSide: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 600; return c }()

    /// Картинка з диска з кешем у пам'яті (сітка альбомів і таблиці з тисячами рядків).
    static func image(fromFile path: String?) -> NSImage? {
        guard let path else { return nil }
        if let img = cache.object(forKey: path as NSString) { return img }
        guard let img = NSImage(contentsOfFile: path) else { return nil }
        cache.setObject(img, forKey: path as NSString)
        return img
    }

    static func saveCover(_ data: Data, name: String) -> String? {
        let url = Paths.covers.appendingPathComponent(name).appendingPathExtension("jpg")
        do { try data.write(to: url, options: .atomic); return url.path } catch { return nil }
    }
}
