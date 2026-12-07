import AppKit
import AVFoundation
import Observation

/// グリッドに出す小さなサムネイル。
@Observable
@MainActor
final class ThumbnailStore {
    private(set) var images: [UUID: NSImage] = [:]
    @ObservationIgnored private var loading: Set<UUID> = []

    func load(_ item: MediaItem) async {
        guard images[item.id] == nil, !loading.contains(item.id) else { return }
        loading.insert(item.id)
        defer { loading.remove(item.id) }

        let cg: CGImage?
        switch item.kind {
        case .image:
            cg = MediaInfo.orientedImage(at: item.url, maxPixel: 320)
        case .video:
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: item.url))
            generator.maximumSize = CGSize(width: 320, height: 320)
            generator.requestedTimeToleranceAfter = .positiveInfinity
            cg = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
        }
        if let cg {
            images[item.id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
    }
}
