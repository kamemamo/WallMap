import AVFoundation
import CoreGraphics
import ImageIO
import Metal

/// メディアファイルの縦横の大きさなどを調べる。
enum MediaInfo {
    /// 画像を、写真の向き（EXIF の回転）を反映して読み込む。大きすぎる画像は maxPixel に縮める。
    static func orientedImage(at url: URL, maxPixel: Int = 8192) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    /// CGImage を sRGB・RGBA 8bit（アルファ乗算済み）に描き直してテクスチャにする。
    /// 元画像のピクセルの並び（BGRA など）や色空間（Display P3 など）に関係なく同じ色になる。
    static func makeTexture(from image: CGImage, device: MTLDevice, queue: MTLCommandQueue?) -> MTLTexture? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bytesPerRow = w * 4
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }

        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        td.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: td) else { return nil }
        // ビットマップのメモリは上の行から並んでいるので、そのままテクスチャの上端になる
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: bytesPerRow)

        // 縮小表示のときのチラつき・モアレを抑えるためミップマップを作る
        if let cb = queue?.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
        }
        return tex
    }

    /// 画面に映ったときの縦横のピクセル数。写真の向きを反映する。
    static func imageSize(at url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        // 5〜8 は 90 度回転している
        return (5...8).contains(orientation) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// 動画の縦横のピクセル数（描画に使うフレームと同じ向き）。
    static func videoSize(at url: URL) async -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              size.width > 0, size.height > 0 else { return nil }
        return size
    }

    static func pixelSize(of item: MediaItem) async -> CGSize? {
        switch item.kind {
        case .image: imageSize(at: item.url)
        case .video: await videoSize(at: item.url)
        }
    }
}
