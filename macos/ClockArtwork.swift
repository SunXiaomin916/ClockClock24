import AppKit
import ImageIO

/// Reuse the same decoded images for the preview and all desktop windows.
@MainActor
final class ClockArtwork {
    let catalog: Catalog
    private let cache = NSCache<NSString, CGImage>()

    init(_ catalog: Catalog) {
        self.catalog = catalog
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    func image(_ name: String?) throws -> CGImage {
        guard let name else { throw CocoaError(.fileNoSuchFile) }
        if let image = cache.object(forKey: name as NSString) { return image }
        guard let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Artwork"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw CocoaError(.fileReadCorruptFile) }
        cache.setObject(image, forKey: name as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    struct Strip {
        let image: CGImage
        let shadow: CGImage?
        let tiles: [NSValue]

        func tile(_ slot: Int) -> NSValue { tiles[(slot % tiles.count + tiles.count) % tiles.count] }

        func position(_ angle: Double) -> Double { angle * Double(tiles.count) / 360 }

        // Alternate adjacent atlas entries between two layers. At every integer
        // crossing one layer is fully obscured, so its texture can switch invisibly.
        func pair(_ position: Double) -> (even: Int, odd: Int) {
            let low = Int(floor(position))
            return low.isMultiple(of: 2) ? (low, low + 1) : (low + 1, low)
        }

        func mix(_ position: Double) -> Double { abs(position - (position / 2).rounded() * 2) }
    }

    func strip(_ theme: Catalog.Theme, index: Int) throws -> Strip {
        if let metal = theme.metals?[index], let atlas = catalog.metals[metal] {
            let sheet = try image(atlas.image)
            let columns = atlas.columns, rows = atlas.frames / columns
            // Replicated one-pixel gutters prevent a neighbouring angle bleeding into the hand.
            let dx = 1 / CGFloat(sheet.width), dy = 1 / CGFloat(sheet.height)
            let tiles = (0..<atlas.frames).map { n -> NSValue in
                let rect = CGRect(x: CGFloat(n % columns) / CGFloat(columns), y: CGFloat(n / columns) / CGFloat(rows),
                                  width: 1 / CGFloat(columns), height: 1 / CGFloat(rows))
                return NSValue(rect: rect.insetBy(dx: dx, dy: dy))
            }
            return Strip(image: sheet, shadow: try image(theme.assets["shadow"]), tiles: tiles)
        }
        return Strip(image: try image(theme.assets[String(index)]), shadow: nil, tiles: [])
    }
}

extension CGColor {
    static func clock(_ hex: String) -> CGColor {
        let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
