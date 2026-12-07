import AVFoundation
import CoreVideo
import Metal
import Syphon

/// 選べるライブ入力（Webカメラか Syphon のサーバー）。
struct LiveSource: Identifiable, Hashable {
    let kind: SourceKind
    /// 保存しておく識別子（カメラは uniqueID、Syphon は「アプリ名 + サーバー名」）
    let id: String
    let name: String
}

/// Webカメラと Syphon から映像を受け取り、描画用の Metal テクスチャにする。
/// プロジェクトのどこかのマスで使われている入力だけを動かす（切り替えたときにすぐ映るように、映っていなくても止めない）。
@MainActor
final class LiveInputs {
    private struct Key: Hashable {
        let kind: SourceKind
        let id: String
    }

    private let device: MTLDevice
    private var cameraFeeds: [String: CameraFeed] = [:]
    private var syphonFeeds: [String: SyphonFeed] = [:]
    private var lastWanted: Set<Key> = []
    private var observers: [NSObjectProtocol] = []
    private var cameraDenied = false

    /// いま選べる入力。一覧が変わったら onSourcesChanged が呼ばれる。
    private(set) var cameras: [LiveSource] = []
    private(set) var syphonServers: [LiveSource] = []
    var onSourcesChanged: (() -> Void)?
    /// カメラが使えないときなどに、利用者へ伝える文
    var onProblem: ((String) -> Void)?

    init(device: MTLDevice) {
        self.device = device
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshCameras() }
            })
        }
        let names = [NSNotification.Name.SyphonServerAnnounce, .SyphonServerUpdate, .SyphonServerRetire]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSyphon() }
            })
        }
        refreshCameras()
        refreshSyphon()
    }

    // MARK: - 一覧

    func refreshCameras() {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external]
        types.append(.continuityCamera)
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
        let list = devices.map { LiveSource(kind: .camera, id: $0.uniqueID, name: $0.localizedName) }
        if list != cameras {
            cameras = list
            onSourcesChanged?()
        }
    }

    func refreshSyphon() {
        let list = SyphonServerDirectory.shared().servers.compactMap { Self.syphonSource($0) }
        if list != syphonServers {
            syphonServers = list
            onSourcesChanged?()
            // 入り直したサーバーにつなぎ直す
            for (id, feed) in syphonFeeds where !feed.isValid {
                feed.stop()
                syphonFeeds[id] = nil
            }
            lastWanted = []
        }
    }

    private static func syphonSource(_ desc: [String: Any]) -> LiveSource? {
        let app = desc[SyphonServerDescriptionAppNameKey] as? String ?? ""
        let name = desc[SyphonServerDescriptionNameKey] as? String ?? ""
        guard !(app.isEmpty && name.isEmpty) else { return nil }
        let label = name.isEmpty ? app : (app.isEmpty ? name : "\(app) – \(name)")
        return LiveSource(kind: .syphon, id: "\(app)\u{1F}\(name)", name: label)
    }

    func sources(of kind: SourceKind) -> [LiveSource] {
        kind == .camera ? cameras : syphonServers
    }

    // MARK: - 動かす・止める

    /// 使っている入力だけを動かす。毎フレーム呼んでよい。
    func sync(clips: [Clip]) {
        var wanted = Set<Key>()
        for clip in clips where clip.source.isLive {
            if let id = clip.liveID { wanted.insert(Key(kind: clip.source, id: id)) }
        }
        guard wanted != lastWanted else { return }
        lastWanted = wanted

        let cameraIDs = Set(wanted.filter { $0.kind == .camera }.map(\.id))
        for (id, feed) in cameraFeeds where !cameraIDs.contains(id) {
            feed.stop()
            cameraFeeds[id] = nil
        }
        for id in cameraIDs where cameraFeeds[id] == nil {
            startCamera(id)
        }

        let syphonIDs = Set(wanted.filter { $0.kind == .syphon }.map(\.id))
        for (id, feed) in syphonFeeds where !syphonIDs.contains(id) {
            feed.stop()
            syphonFeeds[id] = nil
        }
        for id in syphonIDs where syphonFeeds[id] == nil {
            startSyphon(id)
        }
    }

    private func startCamera(_ id: String) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { _ in
                Task { @MainActor [weak self] in self?.lastWanted = [] }   // 次のフレームでやり直す
            }
            return
        default:
            if !cameraDenied {
                cameraDenied = true
                onProblem?("カメラの使用が許可されていません。「システム設定 → プライバシーとセキュリティ → カメラ」で WallMap をオンにしてください。")
            }
            return
        }
        guard let camera = AVCaptureDevice(uniqueID: id) else { return }
        cameraFeeds[id] = CameraFeed(camera: camera, device: device)
    }

    private func startSyphon(_ id: String) {
        let directory = SyphonServerDirectory.shared()
        guard let desc = directory.servers.first(where: { Self.syphonSource($0)?.id == id }) else { return }
        syphonFeeds[id] = SyphonFeed(description: desc, device: device)
    }

    // MARK: - 映像

    func texture(kind: SourceKind, id: String?) -> MTLTexture? {
        guard let id else { return nil }
        switch kind {
        case .camera: return cameraFeeds[id]?.texture
        case .syphon: return syphonFeeds[id]?.texture()
        default: return nil
        }
    }
}

/// 1台のカメラの映像を受け取り続ける。映像は撮影用のスレッドで届く。
private final class CameraFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "WallMap.camera")
    private let lock = NSLock()
    private var cache: CVMetalTextureCache?
    private var latest: CVMetalTexture?

    init(camera: AVCaptureDevice, device: MTLDevice) {
        super.init()
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        session.beginConfiguration()
        if let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) {
            session.addInput(input)
        }
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        let session = session
        queue.async { session.startRunning() }
    }

    var texture: MTLTexture? {
        lock.lock(); defer { lock.unlock() }
        return latest.flatMap(CVMetalTextureGetTexture)
    }

    func stop() {
        let session = session
        queue.async { session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let cache, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var cv: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pb, nil, .bgra8Unorm,
            CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), 0, &cv
        )
        guard status == kCVReturnSuccess, let cv else { return }
        lock.lock()
        latest = cv
        lock.unlock()
    }
}

/// 1つの Syphon サーバーから映像を受け取る。
@MainActor
private final class SyphonFeed {
    private let client: SyphonMetalClient
    private var latest: MTLTexture?

    init(description: [String: Any], device: MTLDevice) {
        client = SyphonMetalClient(serverDescription: description, device: device, options: nil, newFrameHandler: nil)
    }

    var isValid: Bool { client.isValid }

    func texture() -> MTLTexture? {
        if latest == nil || client.hasNewFrame, let t = client.newFrameImage() {
            latest = t
        }
        return latest
    }

    func stop() {
        client.stop()
    }
}
