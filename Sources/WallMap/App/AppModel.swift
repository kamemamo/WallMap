import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum Selection: Hashable {
    case surface(UUID)
    case mask(UUID)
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
    static let wallMapProject = UTType(filenameExtension: "wallmap", conformingTo: .json) ?? .json
}

@Observable
@MainActor
final class AppModel {
    var project = Project.sample
    var selectedPoint: Int?
    var showGuidesOnOutput = true
    var showInspector = true
    var isPlaying = true
    var projectURL: URL?
    var screens: [ScreenInfo] = []
    /// 出力中の出力先の名前。閉じていれば nil。
    var outputStatus: String?
    var alertMessage: String?

    private var currentSelection: Selection?
    private var currentMode: EditMode = .corners

    var selection: Selection? {
        get { currentSelection }
        set {
            if newValue != currentSelection { selectedPoint = nil }
            currentSelection = newValue
        }
    }

    var editMode: EditMode {
        get { currentMode }
        set {
            if newValue != currentMode { selectedPoint = nil }
            currentMode = newValue
        }
    }

    @ObservationIgnored let renderer: Renderer
    @ObservationIgnored private(set) var output: OutputController!
    @ObservationIgnored private var undoStack: [Project] = []
    @ObservationIgnored private var redoStack: [Project] = []
    @ObservationIgnored private var lastUndoKey: String?
    @ObservationIgnored private var lastUndoTime: TimeInterval = 0
    @ObservationIgnored private var screenObserver: NSObjectProtocol?

    init() {
        do {
            renderer = try Renderer()
        } catch {
            fatalError(error.localizedDescription)
        }
        output = OutputController(model: self)
        refreshScreens()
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
        case .surface(let id):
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

    func handleTarget(_ sel: Selection, _ index: Int) -> DragTarget {
        switch sel {
        case .surface(let id): editMode == .corners ? .surfaceCorner(id, index) : .meshPoint(id, index)
        case .mask(let id): .maskPoint(id, index)
        }
    }

    func moveTarget(_ sel: Selection) -> DragTarget {
        switch sel {
        case .surface(let id): .moveSurface(id)
        case .mask(let id): .moveMask(id)
        }
    }

    /// 上に描かれているものから順に当たり判定する。
    func hitTest(_ p: P2) -> Selection? {
        for m in project.masks.reversed() where m.visible && pointInPolygon(p, m.points) {
            return .mask(m.id)
        }
        for s in project.surfaces.reversed() where s.visible {
            if pointInPolygon(p, renderer.cachedMesh(for: s).outline) { return .surface(s.id) }
        }
        return nil
    }

    // MARK: - 変形

    func move(_ target: DragTarget, by d: P2) {
        switch target {
        case .surfaceCorner(let id, let i):
            guard let si = surfaceIndex(id), i < 4 else { return }
            project.surfaces[si].corners[i] += d
        case .meshPoint(let id, let i):
            guard let si = surfaceIndex(id), i < project.surfaces[si].mesh.points.count else { return }
            let s = project.surfaces[si]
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

    /// 選択中の点（なければ項目全体）をキャンバスのピクセル単位で動かす。
    func nudge(dx: Double, dy: Double) {
        guard let sel = selection else { return }
        let d = P2(dx / Double(project.canvasWidth), dy / Double(project.canvasHeight))
        pushUndo(coalescing: "nudge")
        if let i = selectedPoint {
            move(handleTarget(sel, i), by: d)
        } else {
            move(moveTarget(sel), by: d)
        }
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
        let n = project.surfaces.count
        let offset = Double(n % 6) * 0.03
        // 新しい面は常にテストパターン。写真や動画は自分で選んだときだけ映す
        let s = Surface.rect(name: "面 \(n + 1)", x: 0.3 + offset, y: 0.3 + offset, w: 0.4, h: 0.4, color: .palette(n))
        project.surfaces.append(s)
        selection = .surface(s.id)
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
        case nil:
            break
        }
    }

    func deleteSelected() {
        guard let sel = selection else { return }
        delete(sel)
    }

    func delete(_ sel: Selection) {
        pushUndo()
        if selection == sel { selection = nil }
        switch sel {
        case .surface(let id): project.surfaces.removeAll { $0.id == id }
        case .mask(let id): project.masks.removeAll { $0.id == id }
        }
    }

    func toggleVisible(_ sel: Selection) {
        pushUndo()
        switch sel {
        case .surface(let id): if let i = surfaceIndex(id) { project.surfaces[i].visible.toggle() }
        case .mask(let id): if let i = maskIndex(id) { project.masks[i].visible.toggle() }
        }
    }

    func moveSurfaces(from: IndexSet, to: Int) {
        pushUndo()
        project.surfaces.move(fromOffsets: from, toOffset: to)
    }

    func moveMasks(from: IndexSet, to: Int) {
        pushUndo()
        project.masks.move(fromOffsets: from, toOffset: to)
    }

    // MARK: - メディア

    /// - Parameter surfaceID: 指定すると、読み込んだ最初のメディアをその面に映す（インスペクタから読み込んだとき）。
    func importMedia(assignTo surfaceID: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie, .video]
        panel.allowsMultipleSelection = true
        panel.message = "面に映す動画・画像を選んでください"
        guard panel.runModal() == .OK else { return }
        addMedia(urls: panel.urls, assignTo: surfaceID)
    }

    /// メディアを登録する。assignTo を指定しなければ、メディアごとに同じ縦横比の面を作って映す。
    func addMedia(urls: [URL], assignTo surfaceID: UUID? = nil) {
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

            if let surfaceID, let i = surfaceIndex(surfaceID) {
                project.surfaces[i].source = .media
                project.surfaces[i].mediaID = sized[0].id
                return
            }
            var lastID: UUID?
            for (k, item) in sized.enumerated() {
                let n = project.surfaces.count
                let offset = Double(k % 6) * 0.03
                var s = Surface.fitted(
                    name: (item.name as NSString).deletingPathExtension,
                    aspect: item.aspect ?? 16.0 / 9.0,
                    canvasWidth: project.canvasWidth, canvasHeight: project.canvasHeight,
                    center: P2(0.5 + offset, 0.5 + offset), color: .palette(n)
                )
                s.source = .media
                s.mediaID = item.id
                project.surfaces.append(s)
                lastID = s.id
            }
            if let lastID { selection = .surface(lastID) }
        }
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

    /// 選択中の面に、指定したメディアを映す。
    func assignMediaToSelectedSurface(_ mediaID: UUID) {
        guard case .surface(let id) = selection, let i = surfaceIndex(id) else { return }
        pushUndo()
        project.surfaces[i].source = .media
        project.surfaces[i].mediaID = mediaID
    }

    var selectedSurfaceName: String? {
        guard case .surface(let id) = selection, let i = surfaceIndex(id) else { return nil }
        return project.surfaces[i].name
    }

    func removeMedia(_ id: UUID) {
        pushUndo()
        project.media.removeAll { $0.id == id }
        for i in project.surfaces.indices where project.surfaces[i].mediaID == id {
            project.surfaces[i].mediaID = nil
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
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wallMapProject, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            var p = try JSONDecoder().decode(Project.self, from: data)
            for i in p.surfaces.indices { p.surfaces[i].normalizeMeshCorners() }
            pushUndo()
            project = p
            projectURL = url
            selection = nil
            let missing = p.media.filter { !FileManager.default.fileExists(atPath: $0.path) }
            if !missing.isEmpty {
                alertMessage = "見つからないメディアがあります:\n" + missing.map(\.path).joined(separator: "\n")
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

    func showOutput(on screenID: CGDirectDisplayID?) {
        output.show(screenID: screenID)
    }

    func closeOutput() {
        output.close()
    }

    func setCanvasSize(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        pushUndo()
        project.canvasWidth = width
        project.canvasHeight = height
    }
}
