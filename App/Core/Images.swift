import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Covers, kept in memory and in the system's URL cache.
final class Images {
    static let shared = Images()
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 200 << 20)
        c.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: c)
    }()

    init() { memory.totalCostLimit = 80 << 20 }

    /// Google's image host cuts to any size: ask for the one that's drawn.
    static func sized(_ url: String, _ px: Int) -> String {
        url.replacing(#/=w\d+-h\d+/#, with: "=w\(px)-h\(px)")
    }

    func cached(_ url: String, px: Int) -> UIImage? { memory.object(forKey: Self.sized(url, px) as NSString) }

    func load(_ url: String, px: Int) async -> UIImage? {
        let address = Self.sized(url, px)
        if let hit = memory.object(forKey: address as NSString) { return hit }
        guard let u = URL(string: address), let (data, r) = try? await session.data(from: u),
              (r as? HTTPURLResponse)?.statusCode ?? 200 == 200,
              let image = await UIImage(data: data)?.byPreparingForDisplay() else { return nil }
        keep(image, address)
        return image
    }

    func load(file: URL, px: Int) async -> UIImage? {
        let key = file.lastPathComponent + "#\(px)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        guard let image = UIImage(contentsOfFile: file.path(percentEncoded: false)),
              let small = await image.byPreparingThumbnail(ofSize: fit(image.size, px)) else { return nil }
        keep(small, key)
        return small
    }

    private func fit(_ s: CGSize, _ px: Int) -> CGSize {
        let k = min(1, CGFloat(px) / max(1, min(s.width, s.height)))
        return CGSize(width: s.width * k, height: s.height * k)
    }

    private func keep(_ image: UIImage, _ key: String) {
        memory.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
    }
}

extension UIImage {
    private static let painter = CIContext()

    /// Blurred for good, small: moving or stretching it then costs next to nothing.
    func blurred(_ radius: Double, side: CGFloat = 160) async -> UIImage? {
        guard let small = await byPreparingThumbnail(ofSize: CGSize(width: side, height: side)), let cg = small.cgImage else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let input = CIImage(cgImage: cg)
            let f = CIFilter.gaussianBlur()
            f.inputImage = input.clampedToExtent()
            f.radius = Float(radius)
            guard let out = f.outputImage, let done = Self.painter.createCGImage(out, from: input.extent) else { return nil }
            return UIImage(cgImage: done)
        }.value
    }

    /// The liveliest color in it, bright enough to stand out on the dark.
    var vivid: Color? {
        let n = 24
        guard let cg = cgImage else { return nil }
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        // Hues weighed by how colorful their pixels are.
        var hues = [(weight: CGFloat, h: CGFloat, s: CGFloat)](repeating: (0, 0, 0), count: 12)
        for i in stride(from: 0, to: px.count, by: 4) {
            var (h, s, b): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
            UIColor(red: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: nil)
            let w = s * b
            let k = min(11, Int(h * 12))
            hues[k] = (hues[k].weight + w, hues[k].h + h * w, hues[k].s + s * w)
        }
        guard let best = hues.max(by: { $0.weight < $1.weight }), best.weight > 0.12 * CGFloat(n * n) * 0.25 else { return nil }
        return Color(hue: best.h / best.weight, saturation: min(0.72, max(0.4, best.s / best.weight)), brightness: 0.96)
    }

    /// Its average color, brought to a brightness that white text reads on.
    var tint: Color? {
        guard let cg = cgImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        var (h, s, b): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        UIColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        return Color(hue: h, saturation: min(s * 1.25, 0.75), brightness: min(max(b, 0.28), 0.46))
    }
}
