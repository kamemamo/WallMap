import AppKit
import Observation
import simd
import SwiftUI
import UniformTypeIdentifiers

enum Selection: Hashable {
    case surface(UUID)
    case mask(UUID)
    /// グリッドのマス（投影レイヤー, 列）
    case clip(UUID, Int)
}

/// 投影レイヤーでいま出している列と、切り替え前の列（フェード用）。保存はしない。
struct LayerPlayback: Equatable {
    var column: Int?
    var previous: Int?
    var start: Double
}

enum EditMode: String, CaseIterable, Identifiable {
    case corners
    case mesh

    var id: Self { self }
    var label: String { self == .corners ? "四隅" : "メッシュ" }
}

/// ドラッグやキー操作で動かす対象。
enum DragTarget: Equatable {
    case surfaceCorner(UUID, Int)
    case meshPoint(UUID, Int)
    case maskPoint(UUID, Int)
    case moveSurface(UUID)
    case moveMask(UUID)
}

struct ScreenInfo: Identifiable, Hashable {
    let id: CGDirectDisplayID
    let name: String
    /// ピクセル数
    let size: CGSize
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

extension UTType {
    /// プロジェクトファイル（.wallmap）。アプリの Info.plist で書き出している種類
    static let wallMapProject = UTType(exportedAs: "local.wallmap.project", conformingTo: .json)
    /// Info.plist の無い起動（swift run）や、古い版の登録が残っているときに拡張子だけで見分ける種類
    static let wallMapByExtension = UTType(filenameExtension: "wallmap")
}

enum InspectorPage: Hashable {
    /// 選んでいる投影レイヤー・マスク・マスの設定
    case selection
    /// キャンバスとプロジェクターの設定
    case project
}

@Observable
@MainActor
final class AppModel {
    var project = Project.sample
    var selectedPoint: Int?
    var showGuidesOnOutput = true
    var showInspector = true
    /// インスペクタに出すページ（選んでいるものの設定か、プロジェクト全体の設定か）
    var inspectorPage: InspectorPage = .selection
    var isPlaying = true
    var projectURL: URL?
    var screens: [ScreenInfo] = []
    /// 出力中の出力先の名前。閉じていれば nil。
    var outputStatus: String?
    var alertMessage: String?
    /// すべての面にテストパターンを出す（位置合わせ用）
    var showTestPattern = false
    /// 投影レイヤーごとの再生状態（本番中の操作なので取り消しの対象にしない）
    var playback: [UUID: LayerPlayback] = [:]
    /// ドラッグ中に、ほかの投影レイヤー・マスク・キャンバスの角や辺へ吸い付かせる
    var snapEnabled = UserDefaults.standard.object(forKey: "snapEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(snapEnabled, forKey: "snapEnabled") }
    }
    /// いま吸い付いている場所（ドラッグ中だけ。ガイドに印を出す）
    var snapMarker: P2?
    /// つながっている Webカメラと、いま出ている Syphon のサーバー
    var cameras: [LiveSource] = []
    var syphonServers: [LiveSource] = []

    private var currentSelection: Selection?
    private var currentMode: EditMode = .corners

    var selection: Selection? {
        get { currentSelection }
        set {
            if newValue != currentSelection {
                selectedPoint = nil
                // 何かを選んだら、その設定を見せる
                if newValue != nil { inspectorPage = .selection }
            }
            currentSelection = newValue
        }
    }

    /// インスペクタでキャンバスとプロジェクターの設定を開く。
    func showProjectSettings() {
        showInspector = true
        inspectorPage = .project
    }

    var editMode: EditMode {
        get { currentMode }
        set {
            if newValue != currentMode { selectedPoint = nil }
            currentMode = newValue
        }
    }

    @ObservationIgnored let renderer: Renderer
    @ObservationIgnored let thumbnails = ThumbnailStore()
    @ObservationIgnored private(set) var output: OutputController!
    @ObservationIgnored private var undoStack: [Project] = []
    @ObservationIgnored private var redoStack: [Project] = []
    @ObservationIgnored private var lastUndoKey: String?
    @ObservationIgnored private var lastUndoTime: TimeInterval = 0
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var cachedMediaPanel: NSOpenPanel?

    init() {
        do {
            renderer = try Renderer()
        } catch {
            fatalError(error.localizedDescription)
        }
        output = OutputController(model: self)
        refreshScreens()
        cameras = renderer.live.cameras
        syphonServers = renderer.live.syphonServers
        renderer.live.onSourcesChanged = { [weak self] in
            guard let self else { return }
            cameras = renderer.live.cameras
            syphonServers = renderer.live.syphonServers
        }
        renderer.live.onProblem = { [weak self] in self?.alertMessage = $0 }
        AppDelegate.openHandler = { [weak self] in self?.open($0) }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshScreens() }
        }
    }

    // MARK: - 取り消し

    /// 変更の直前に呼ぶ。同じ key の操作が続く間（1秒以内）は1回分にまとめる。
    func pushUndo(coalescing key: String? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        if let key, key == lastUndoKey, now - lastUndoTime < 1 {
            lastUndoTime = now
            return
        }
        lastUndoKey = key
        lastUndoTime = now
        undoStack.append(project)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let p = undoStack.popLast() else { return }
        redoStack.append(project)
        project = p
        lastUndoKey = nil
        validateSelection()
    }

    func redo() {
        guard let p = redoStack.popLast() else { return }
        undoStack.append(project)
        project = p
        lastUndoKey = nil
        validateSelection()
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    private func validateSelection() {
        switch selection {
        case .surface(let id) where surfaceIndex(id) == nil: selection = nil
        case .mask(let id) where maskIndex(id) == nil: selection = nil
        case .clip(let id, _) where surfaceIndex(id) == nil: selection = nil
        default: break
        }
        if let i = selectedPoint, let sel = selection, i >= handles(for: sel).count { selectedPoint = nil }
    }

    // MARK: - 参照

    func surfaceIndex(_ id: UUID) -> Int? { project.surfaces.firstIndex { $0.id == id } }
    func maskIndex(_ id: UUID) -> Int? { project.masks.firstIndex { $0.id == id } }

    func surfaceBinding(_ id: UUID) -> Binding<Surface> {
        Binding(
            get: { [weak self] in
                guard let self, let i = self.surfaceIndex(id) else { return .placeholder }
                return self.project.surfaces[i]
            },
            set: { [weak self] value in
                guard let self, let i = self.surfaceIndex(id) else { return }
                self.project.surfaces[i] = value
            }
        )
    }

    /// マスクを、すべての投影レイヤーに効かせるか、選んだ投影レイヤーだけを切り抜くかを切り替える。
    func setMaskAppliesToAll(_ id: UUID, _ all: Bool) {
        guard let i = maskIndex(id), project.masks[i].allSurfaces != all else { return }
        pushUndo()
        project.masks[i].allSurfaces = all
        // 個別にしたとき、まだ何も選んでいなければ一番手前の投影レイヤーを入れておく
        if !all && project.masks[i].surfaceIDs.isEmpty, let front = project.surfaces.last?.id {
            project.masks[i].surfaceIDs = [front]
        }
    }

    /// マスクが切り抜く投影レイヤーに入れる・外す。
    func setMask(_ id: UUID, cuts surfaceID: UUID, _ on: Bool) {
        guard let i = maskIndex(id), project.masks[i].surfaceIDs.contains(surfaceID) != on else { return }
        pushUndo()
        if on { project.masks[i].surfaceIDs.append(surfaceID) } else { project.masks[i].surfaceIDs.removeAll { $0 == surfaceID } }
    }

    func maskBinding(_ id: UUID) -> Binding<MaskShape> {
        Binding(
            get: { [weak self] in
                guard let self, let i = self.maskIndex(id) else { return .placeholder }
                return self.project.masks[i]
            },
            set: { [weak self] value in
                guard let self, let i = self.maskIndex(id) else { return }
                self.project.masks[i] = value
            }
        )
    }

    /// 選択中の項目の、ドラッグできる点（キャンバス座標）。
    func handles(for sel: Selection) -> [P2] {
        switch sel {
        // マスを選んでいるときも、その行の投影レイヤーの形を動かせる
        case .surface(let id), .clip(let id, _):
            guard let i = surfaceIndex(id) else { return [] }
            let s = project.surfaces[i]
            switch editMode {
            case .corners: return s.corners
            case .mesh:
                let h = s.homography
                return s.mesh.points.map(h.apply)
            }
        case .mask(let id):
            guard let i = maskIndex(id) else { return [] }
            return project.masks[i].points
        }
    }

    func handleTarget(_ sel: Selection, _ index: Int) -> DragTarget? {
        switch sel {
        case .surface(let id), .clip(let id, _): editMode == .corners ? .surfaceCorner(id, index) : .meshPoint(id, index)
        case .mask(let id): .maskPoint(id, index)
        }
    }

    func moveTarget(_ sel: Selection) -> DragTarget? {
        switch sel {
        case .surface(let id), .clip(let id, _): .moveSurface(id)
        case .mask(let id): .moveMask(id)
        }
    }

    /// ガイドで強調する投影レイヤー（選んだもの、または選んだマスの行）。
    var highlightedSurfaceID: UUID? {
        switch selection {
        case .surface(let id), .clip(let id, _): id
        default: nil
        }
    }

    /// 上に描かれているものから順に当たり判定する。隠しているものは選べないが、
    /// グリッドやサイドバーで選んでいる投影レイヤーだけは隠していても選べる（ガイドが出ているので）。
    func hitTest(_ p: P2) -> Selection? {
        for m in project.masks.reversed() where m.visible && pointInPolygon(p, m.points) {
            return .mask(m.id)
        }
        let current = highlightedSurfaceID
        for s in project.surfaces.reversed() where s.visible || s.id == current {
            if pointInPolygon(p, renderer.cachedMesh(for: s).outline) { return .surface(s.id) }
        }
        return nil
    }

    // MARK: - 変形

    func move(_ target: DragTarget, by d: P2) {
        switch target {
        case .surfaceCorner(let id, let i):
            guard let si = surfaceIndex(id), i < 4 else { return }
            lockAspect(si)
            project.surfaces[si].corners[i] += d
            project.surfaces[si].fitToFirstMaterial = false
        case .meshPoint(let id, let i):
            guard let si = surfaceIndex(id), i < project.surfaces[si].mesh.points.count else { return }
            lockAspect(si)
            let s = project.surfaces[si]
            project.surfaces[si].fitToFirstMaterial = false
            let h = s.homography
            let moved = h.apply(s.mesh.points[i]) + d
            if let k = s.meshCornerIndices.firstIndex(of: i) {
                // 角は四隅補正側を動かす（四隅モードのハンドルと常に一致させるため）
                project.surfaces[si].normalizeMeshCorners(moving: k, to: moved)
            } else {
                project.surfaces[si].mesh.points[i] = h.inverse.apply(moved)
            }
        case .maskPoint(let id, let i):
            guard let mi = maskIndex(id), i < project.masks[mi].points.count else { return }
            project.masks[mi].points[i] += d
        case .moveSurface(let id):
            guard let si = surfaceIndex(id) else { return }
            project.surfaces[si].corners = project.surfaces[si].corners.map { $0 + d }
        case .moveMask(let id):
            guard let mi = maskIndex(id) else { return }
            project.masks[mi].points = project.masks[mi].points.map { $0 + d }
        }
    }

    /// 四隅を動かす前に、映す中身の比率を今の形で決めておく（動かしても中身の比率は変えない）。
    private func lockAspect(_ si: Int) {
        project.surfaces[si].lockContentAspect(canvasWidth: project.canvasWidth, canvasHeight: project.canvasHeight)
    }

    /// キャンバスと、すべての投影レイヤー・マスクの点が入る範囲（キャンバス座標）。
    /// 編集画面はこの範囲が見えるように引いて表示する。遠すぎる点までは追わない。
    func contentBounds() -> CGRect {
        var minP = P2(0, 0), maxP = P2(1, 1)
        func add(_ p: P2) {
            minP = simd_min(minP, p)
            maxP = simd_max(maxP, p)
        }
        for s in project.surfaces {
            s.corners.forEach(add)
            renderer.cachedMesh(for: s).outline.forEach(add)
            let h = s.homography
            s.mesh.points.forEach { add(h.apply($0)) }
        }
        for m in project.masks { m.points.forEach(add) }
        minP = simd_max(minP, P2(-2, -2))
        maxP = simd_min(maxP, P2(3, 3))
        return CGRect(x: minP.x, y: minP.y, width: maxP.x - minP.x, height: maxP.y - minP.y)
    }

    // MARK: - スナップ

    /// ドラッグで動く点のいまの位置（キャンバス座標）。
    func dragPoints(_ target: DragTarget) -> [P2] {
        switch target {
        case .surfaceCorner(let id, let i):
            guard let s = surface(id), i < s.corners.count else { return [] }
            return [s.corners[i]]
        case .meshPoint(let id, let i):
            guard let s = surface(id), i < s.mesh.points.count else { return [] }
            return [s.homography.apply(s.mesh.points[i])]
        case .maskPoint(let id, let i):
            guard let mi = maskIndex(id), i < project.masks[mi].points.count else { return [] }
            return [project.masks[mi].points[i]]
        case .moveSurface(let id):
            return surface(id)?.corners ?? []
        case .moveMask(let id):
            guard let mi = maskIndex(id) else { return [] }
            return project.masks[mi].points
        }
    }

    /// 吸い付き先。動かしているもの自身は除く。
    func snapTargets(excluding target: DragTarget) -> SnapTargets {
        let own: UUID
        switch target {
        case .surfaceCorner(let id, _), .meshPoint(let id, _), .moveSurface(let id),
             .maskPoint(let id, _), .moveMask(let id):
            own = id
        }
        var t = SnapTargets.canvas()
        for s in project.surfaces where s.visible && s.id != own {
            t.addPolygon(renderer.cachedMesh(for: s).outline, corners: s.corners)
        }
        for m in project.masks where m.visible && m.id != own {
            t.addPolygon(m.points, corners: m.points)
        }
        return t
    }

    /// 選択中の点（なければ項目全体）をキャンバスのピクセル単位で動かす。
    func nudge(dx: Double, dy: Double) {
        guard let sel = selection else { return }
        let d = P2(dx / Double(project.canvasWidth), dy / Double(project.canvasHeight))
        guard let target = selectedPoint.flatMap({ handleTarget(sel, $0) }) ?? moveTarget(sel) else { return }
        pushUndo(coalescing: "nudge")
        move(target, by: d)
    }

    func cycleHandle(backward: Bool) {
        guard let sel = selection else { return }
        let n = handles(for: sel).count
        guard n > 0 else { return }
        if let i = selectedPoint {
            selectedPoint = (i + (backward ? n - 1 : 1)) % n
        } else {
            selectedPoint = backward ? n - 1 : 0
        }
    }

    func setMeshSize(_ id: UUID, cols: Int, rows: Int) {
        guard let i = surfaceIndex(id) else { return }
        let c = min(max(cols, 2), 16), r = min(max(rows, 2), 16)
        guard c != project.surfaces[i].mesh.cols || r != project.surfaces[i].mesh.rows else { return }
        pushUndo()
        project.surfaces[i].mesh = project.surfaces[i].mesh.resampled(cols: c, rows: r)
        selectedPoint = nil
    }

    func resetMesh(_ id: UUID) {
        guard let i = surfaceIndex(id) else { return }
        pushUndo()
        let m = project.surfaces[i].mesh
        project.surfaces[i].mesh = .identity(cols: m.cols, rows: m.rows)
    }

    func resetCorners(_ id: UUID) {
        guard let i = surfaceIndex(id) else { return }
        pushUndo()
        let c = project.surfaces[i].corners
        let minX = c.map(\.x).min()!, maxX = c.map(\.x).max()!
        let minY = c.map(\.y).min()!, maxY = c.map(\.y).max()!
        project.surfaces[i].corners = [P2(minX, minY), P2(maxX, minY), P2(maxX, maxY), P2(minX, maxY)]
        // 映す中身の比率の長方形にする（素材がぴったり収まる形）
        if let a = project.surfaces[i].contentAspect {
            project.surfaces[i].fitAspect(a, canvasWidth: project.canvasWidth, canvasHeight: project.canvasHeight)
        }
    }

    /// マスクの辺の近くなら点を追加する。distance はキャンバス座標→画面上の距離の換算。
    func insertMaskPoint(near p: P2, within tolerance: Double, distance: (P2, P2, P2) -> Double) -> Bool {
        guard case .mask(let id) = selection, let mi = maskIndex(id) else { return false }
        let pts = project.masks[mi].points
        guard pts.count >= 2 else { return false }
        var best: (index: Int, d: Double)?
        for i in 0..<pts.count {
            let d = distance(p, pts[i], pts[(i + 1) % pts.count])
            if d < tolerance, d < (best?.d ?? .infinity) { best = (i, d) }
        }
        guard let best else { return false }
        pushUndo()
        project.masks[mi].points.insert(p, at: best.index + 1)
        selectedPoint = best.index + 1
        return true
    }

    func deleteSelectedMaskPoint() {
        guard case .mask(let id) = selection, let mi = maskIndex(id), let i = selectedPoint,
              project.masks[mi].points.count > 3, i < project.masks[mi].points.count else { return }
        pushUndo()
        project.masks[mi].points.remove(at: i)
        selectedPoint = nil
    }

    // MARK: - 項目の追加・削除

    func addSurface() {
        pushUndo()
        let s = appendNewSurface()
        selection = .surface(s.id)
    }

    /// 新しい投影レイヤーを足す（取り消しの記録と選択はしない）。
    @discardableResult
    func appendNewSurface() -> Surface {
        let n = project.surfaces.count
        let offset = Double(n % 6) * 0.03
        var s = Surface.rect(name: "投影レイヤー \(n + 1)", x: 0.3 + offset, y: 0.3 + offset, w: 0.4, h: 0.4, color: .palette(n))
        s.lockContentAspect(canvasWidth: project.canvasWidth, canvasHeight: project.canvasHeight)
        project.surfaces.append(s)
        return s
    }

    func addMask() {
        pushUndo()
        let n = project.masks.count
        let o = Double(n % 6) * 0.03
        let m = MaskShape(name: "マスク \(n + 1)", points: [
            P2(0.4 + o, 0.4 + o), P2(0.6 + o, 0.4 + o), P2(0.6 + o, 0.6 + o), P2(0.4 + o, 0.6 + o),
        ])
        project.masks.append(m)
        selection = .mask(m.id)
    }

    func duplicateSelected() {
        switch selection {
        case .surface(let id):
            guard let i = surfaceIndex(id) else { return }
            pushUndo()
            var s = project.surfaces[i]
            s.id = UUID()
            s.name += " のコピー"
            s.corners = s.corners.map { $0 + P2(0.02, 0.02) }
            s.fitToFirstMaterial = false
            project.surfaces.insert(s, at: i + 1)
            selection = .surface(s.id)
        case .mask(let id):
            guard let i = maskIndex(id) else { return }
            pushUndo()
            var m = project.masks[i]
            m.id = UUID()
            m.name += " のコピー"
            m.points = m.points.map { $0 + P2(0.02, 0.02) }
            project.masks.insert(m, at: i + 1)
            selection = .mask(m.id)
        case .clip, nil:
            break
        }
    }

    func deleteSelected() {
        guard let sel = selection else { return }
        delete(sel)
    }

    /// 左の一覧で選んでいる投影レイヤーかマスクを消す（⌘Z で戻せる）。消したら true。
    @discardableResult
    func deleteSelectedLayer() -> Bool {
        switch selection {
        case .surface(let id) where surfaceIndex(id) != nil: delete(.surface(id))
        case .mask(let id) where maskIndex(id) != nil: delete(.mask(id))
        default: return false
        }
        return true
    }

    func delete(_ sel: Selection) {
        pushUndo()
        if selection == sel { selection = nil }
        switch sel {
        case .surface(let id):
            project.surfaces.removeAll { $0.id == id }
            playback[id] = nil
            for i in project.masks.indices { project.masks[i].surfaceIDs.removeAll { $0 == id } }
        case .mask(let id):
            project.masks.removeAll { $0.id == id }
        case .clip(let id, let column):
            guard let i = surfaceIndex(id) else { return }
            project.surfaces[i].setClip(nil, at: column)
            if playback[id]?.column == column { playback[id] = nil }
        }
    }

    func toggleVisible(_ sel: Selection) {
        pushUndo()
        switch sel {
        case .surface(let id), .clip(let id, _): if let i = surfaceIndex(id) { project.surfaces[i].visible.toggle() }
        case .mask(let id): if let i = maskIndex(id) { project.masks[i].visible.toggle() }
        }
    }

    /// 手前（配列の後ろ）から並べた一覧での並べ替え。サイドバー用。
    func moveSurfacesFrontFirst(from: IndexSet, to: Int) {
        pushUndo()
        var list = Array(project.surfaces.reversed())
        list.move(fromOffsets: from, toOffset: to)
        project.surfaces = list.reversed()
    }

    /// up = true で一つ手前へ。
    func moveSurface(_ id: UUID, up: Bool) {
        guard let i = surfaceIndex(id) else { return }
        let j = up ? i + 1 : i - 1
        guard project.surfaces.indices.contains(j) else { return }
        pushUndo()
        project.surfaces.swapAt(i, j)
    }

    func moveMasks(from: IndexSet, to: Int) {
        pushUndo()
        project.masks.move(fromOffsets: from, toOffset: to)
    }

    // MARK: - メディア

    /// 読み込んだ素材の行き先。
    enum MediaTarget {
        /// 素材の一覧に入れるだけ（グリッドへはドラッグで入れる）
        case library
        /// グリッドのマス（複数なら右の列へ続けて入れる）。マスの「読み込んで入れる」から
        case cell(UUID, Int)
    }

    /// 素材を選ぶウインドウ。中身は macOS の別プロセスが描くので作るたびに時間がかかる。
    /// 1つを使い回し、起動直後に作っておく（prepareMediaPanel）。
    private var mediaPanel: NSOpenPanel {
        if let p = cachedMediaPanel { return p }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image, .movie, .video]
        p.allowsMultipleSelection = true
        p.message = "動画・画像を選んでください"
        cachedMediaPanel = p
        return p
    }

    /// 素材を選ぶウインドウを先に用意しておく（最初に開くときの待ち時間を減らす）。
    func prepareMediaPanel() {
        _ = mediaPanel
    }

    func importMedia(to target: MediaTarget = .library) {
        let panel = mediaPanel
        guard panel.runModal() == .OK else { return }
        addMedia(urls: panel.urls, to: target)
    }

    func addMedia(urls: [URL], to target: MediaTarget = .library) {
        let items = Self.mediaItems(from: urls)
        guard !items.isEmpty else { return }
        Task { @MainActor in
            // 縦横の大きさを調べてから一度に登録する（取り消しも1回で戻る）
            var sized: [MediaItem] = []
            for var item in items {
                if let size = await MediaInfo.pixelSize(of: item) {
                    item.width = size.width
                    item.height = size.height
                }
                sized.append(item)
            }
            pushUndo()
            project.media += sized
            if case .cell(let surfaceID, let column) = target, let si = surfaceIndex(surfaceID) {
                for (k, item) in sized.enumerated() {
                    project.surfaces[si].setClip(.media(item.id), at: column + k)
                }
                ensureColumns(column + sized.count)
                autoFit(surfaceID, to: sized[0].id)
                selection = .clip(surfaceID, column)
                trigger(surfaceID, column: column)
            }
        }
    }

    /// 素材と同じ縦横比の投影レイヤーを作る（素材はまだ入れない。グリッドで入れる）。
    func addSurfaceMatching(_ mediaID: UUID) {
        guard let item = project.mediaItem(mediaID) else { return }
        pushUndo()
        let n = project.surfaces.count
        let offset = Double(n % 6) * 0.03
        let s = Surface.fitted(
            name: "投影レイヤー \(n + 1)", aspect: item.aspect ?? 16.0 / 9.0,
            canvasWidth: project.canvasWidth, canvasHeight: project.canvasHeight,
            center: P2(0.5 + offset, 0.5 + offset), color: .palette(n)
        )
        project.surfaces.append(s)
        selection = .surface(s.id)
    }

    private static func mediaItems(from urls: [URL]) -> [MediaItem] {
        var added: [MediaItem] = []
        for url in urls {
            guard let type = UTType(filenameExtension: url.pathExtension) else { continue }
            let kind: MediaItem.Kind
            if type.conforms(to: .image) {
                kind = .image
            } else if type.conforms(to: .audiovisualContent) {
                kind = .video
            } else {
                continue
            }
            added.append(MediaItem(name: url.lastPathComponent, path: url.path, kind: kind))
        }
        return added
    }

    func removeMedia(_ id: UUID) {
        pushUndo()
        project.media.removeAll { $0.id == id }
        for i in project.surfaces.indices {
            for c in project.surfaces[i].clips.indices where project.surfaces[i].clips[c]?.mediaID == id {
                project.surfaces[i].clips[c]?.mediaID = nil
            }
        }
    }

    func toggleMute(_ id: UUID) {
        guard let i = project.media.firstIndex(where: { $0.id == id }) else { return }
        project.media[i].muted.toggle()
    }

    // MARK: - ファイル

    func newProject() {
        pushUndo()
        project = .sample
        projectURL = nil
        selection = nil
        playback = [:]
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wallMapProject, UTType.wallMapByExtension, .json].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    /// プロジェクトファイルを開く（Finder でダブルクリックしたときもここに来る）。
    func open(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            var p = try JSONDecoder().decode(Project.self, from: data)
            for i in p.surfaces.indices { p.surfaces[i].normalizeMeshCorners() }
            pushUndo()
            project = p
            projectURL = url
            selection = nil
            playback = [:]
            let missing = p.media.filter { !FileManager.default.fileExists(atPath: $0.path) }
            if !missing.isEmpty {
                alertMessage = "見つからない素材があります:\n" + missing.map(\.path).joined(separator: "\n")
            }
        } catch {
            alertMessage = "開けませんでした: \(error.localizedDescription)"
        }
    }

    func save() {
        if let projectURL { write(to: projectURL) } else { saveAs() }
    }

    func saveAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wallMapProject]
        panel.nameFieldStringValue = projectURL?.lastPathComponent ?? "無題.wallmap"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(to: url)
    }

    private func write(to url: URL) {
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(project).write(to: url, options: .atomic)
            projectURL = url
        } catch {
            alertMessage = "保存できませんでした: \(error.localizedDescription)"
        }
    }

    // MARK: - 出力

    func refreshScreens() {
        screens = NSScreen.screens.compactMap { s in
            guard let id = s.displayID else { return nil }
            let px = CGSize(width: s.frame.width * s.backingScaleFactor, height: s.frame.height * s.backingScaleFactor)
            return ScreenInfo(id: id, name: s.localizedName, size: px)
        }
    }

    func showOutput(on screenID: CGDirectDisplayID?, projector: Int = 0) {
        output.show(screenID: screenID, projector: projector)
    }

    /// 外部ディスプレイを左から順にプロジェクター 1, 2, … として全画面出力する。
    func showOutputsOnExternalScreens() {
        output.showOnExternalScreens()
    }

    func closeOutput() {
        output.close()
    }

    func closeOutput(projector: Int) {
        output.close(projector: projector)
    }

    /// プロジェクターの並べ方を決め、キャンバスの大きさをそれに合わせる。
    /// 投影レイヤーとマスクは、キャンバス上のピクセル位置を保つ（横に引き伸ばされないように）。
    func applyProjectors(count: Int, projectorWidth: Int, projectorHeight: Int, overlap: Int) {
        let n = min(max(count, 1), ProjectorLayout.maxCount)
        let ov = n > 1 ? min(max(overlap, 0), projectorWidth / 2) : 0
        let w = ProjectorLayout.canvasWidth(projectorWidth: projectorWidth, count: n, overlap: ov)
        let h = max(projectorHeight, 1)
        guard projectorWidth > 0 else { return }
        pushUndo()
        let sx = Double(project.canvasWidth) / Double(w)
        let sy = Double(project.canvasHeight) / Double(h)
        if sx != 1 || sy != 1 {
            let k = P2(sx, sy)
            for i in project.surfaces.indices {
                project.surfaces[i].corners = project.surfaces[i].corners.map { $0 * k }
            }
            for i in project.masks.indices {
                project.masks[i].points = project.masks[i].points.map { $0 * k }
            }
        }
        project.projectors.count = n
        project.projectors.overlap = ov
        project.canvasWidth = w
        project.canvasHeight = h
        output.closeProjectors(from: n)
    }

    func setCanvasSize(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        pushUndo()
        project.canvasWidth = width
        project.canvasHeight = height
    }
}
