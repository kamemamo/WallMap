import AVFoundation
import CoreVideo
import MetalKit

/// 動画・画像を読み込み、描画用の Metal テクスチャを用意する。
@MainActor
final class MediaLibrary {
    private final class Entry {
        let item: MediaItem
        var texture: MTLTexture?
        var player: AVPlayer?
        var output: AVPlayerItemVideoOutput?
        var cvTexture: CVMetalTexture?
        var endObserver: NSObjectProtocol?
        var isPlaying = false

        init(item: MediaItem) {
            self.item = item
        }

        func teardown() {
            player?.pause()
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            player = nil
            output = nil
            cvTexture = nil
            texture = nil
        }
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue?
    private var textureCache: CVMetalTextureCache?
    private var entries: [UUID: Entry] = [:]
    private var lastItems: [MediaItem] = []

    init(device: MTLDevice) {
        self.device = device
        queue = device.makeCommandQueue()
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }

    /// プロジェクトのメディア一覧に合わせて読み込み・破棄・再生状態を揃える。毎フレーム呼んでよい。
    /// - Parameter active: いま映っている（フェード中も含む）メディア。これ以外の動画は止めておく。
    func sync(_ items: [MediaItem], playing: Bool, active: Set<UUID>) {
        if items != lastItems {
            let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            for (id, entry) in entries {
                guard let item = byID[id], item.path == entry.item.path else {
                    entry.teardown()
                    entries[id] = nil
                    continue
                }
            }
            for item in items where entries[item.id] == nil {
                entries[item.id] = load(item)
            }
            for item in items {
                entries[item.id]?.player?.isMuted = item.muted
            }
            lastItems = items
        }
        for (id, entry) in entries {
            guard let player = entry.player else { continue }
            let shouldPlay = playing && active.contains(id)
            if shouldPlay != entry.isPlaying {
                if shouldPlay { player.play() } else { player.pause() }
                entry.isPlaying = shouldPlay
            }
        }
    }

    /// テクスチャの幅 / 高さ（まだ無ければ nil）。
    func textureAspect(for id: UUID?) -> Double? {
        guard let id, let t = entries[id]?.texture, t.height > 0 else { return nil }
        return Double(t.width) / Double(t.height)
    }

    /// 最新フレームのテクスチャ。まだ無ければ nil。
    func texture(for id: UUID?) -> MTLTexture? {
        guard let id, let entry = entries[id] else { return nil }
        if let output = entry.output, let cache = textureCache {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: time),
               let pb = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                var cv: CVMetalTexture?
                let w = CVPixelBufferGetWidth(pb)
                let h = CVPixelBufferGetHeight(pb)
                let status = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault, cache, pb, nil, .bgra8Unorm, w, h, 0, &cv
                )
                if status == kCVReturnSuccess, let cv {
                    entry.cvTexture = cv
                    entry.texture = CVMetalTextureGetTexture(cv)
                }
            }
        }
        return entry.texture
    }

    /// 動画の長さと現在位置（秒）。
    func playback(for id: UUID) -> (position: Double, duration: Double)? {
        guard let player = entries[id]?.player, let item = player.currentItem else { return nil }
        let d = item.duration.seconds
        return (player.currentTime().seconds, d.isFinite ? d : 0)
    }

    func restart(_ id: UUID) {
        entries[id]?.player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func load(_ item: MediaItem) -> Entry {
        let entry = Entry(item: item)
        switch item.kind {
        case .image:
            // 写真の向き（縦撮りなど）を反映し、色の並びを RGBA に揃えてから GPU に載せる
            if let image = MediaInfo.orientedImage(at: item.url) {
                entry.texture = MediaInfo.makeTexture(from: image, device: device, queue: queue)
            }
        case .video:
            let playerItem = AVPlayerItem(url: item.url)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
            playerItem.add(output)
            let player = AVPlayer(playerItem: playerItem)
            player.actionAtItemEnd = .none
            player.isMuted = item.muted
            // 最後まで再生したら頭に戻してループ
            entry.endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main
            ) { [weak player] _ in
                player?.seek(to: .zero)
            }
            entry.player = player
            entry.output = output
        }
        return entry
    }
}
