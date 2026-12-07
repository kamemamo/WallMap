import QuartzCore
import SwiftUI

/// クリップグリッド（投影レイヤーごとの素材の行）の操作。
extension AppModel {
    // MARK: - 参照

    func surface(_ id: UUID) -> Surface? { surfaceIndex(id).map { project.surfaces[$0] } }

    func clipBinding(_ surfaceID: UUID, _ column: Int) -> Binding<Clip> {
        Binding(
            get: { [weak self] in
                self?.surface(surfaceID)?.clip(at: column) ?? .placeholder
            },
            set: { [weak self] value in
                guard let self, let i = self.surfaceIndex(surfaceID) else { return }
                self.project.surfaces[i].setClip(value, at: column)
            }
        )
    }

    /// マスに表示する名前。
    func title(of clip: Clip) -> String {
        switch clip.source {
        case .media:
            guard let item = project.mediaItem(clip.mediaID) else { return "（素材なし）" }
            return (item.name as NSString).deletingPathExtension
        case .testPattern: return "テストパターン"
        case .solidColor: return "単色"
        case .camera, .syphon:
            guard let id = clip.liveID else { return "（\(clip.source.label)：未選択）" }
            let now = liveSources(clip.source).first { $0.id == id }?.name
            return now ?? "\(clip.liveName ?? clip.source.label)（未接続）"
        }
    }

    func isActive(_ surfaceID: UUID, _ column: Int) -> Bool {
        playback[surfaceID]?.column == column
    }

    // MARK: - 本番の操作

    /// 投影レイヤーの素材を column の列に切り替える。nil や空のマスなら消す（フェードアウト）。
    func trigger(_ surfaceID: UUID, column: Int?) {
        guard let surface = surface(surfaceID) else { return }
        let clip = column.flatMap { surface.clip(at: $0) }
        let target = clip == nil ? nil : column
        let current = playback[surfaceID]?.column
        let now = CACurrentMediaTime()

        if let target, target == current {
            // 同じマスをもう一度押したら頭から出し直す
            restartVideo(clip)
            return
        }
        if target == nil && current == nil { return }
        playback[surfaceID] = LayerPlayback(column: target, previous: current, start: now)
        restartVideo(clip)
    }

    /// 列の頭のボタン。全投影レイヤーを一斉にその列へ切り替える（空のマスの行は消える）。
    func triggerColumn(_ column: Int) {
        for s in project.surfaces { trigger(s.id, column: column) }
    }

    func stopAll() {
        for s in project.surfaces { trigger(s.id, column: nil) }
    }

    private func restartVideo(_ clip: Clip?) {
        guard let clip, clip.source == .media, let id = clip.mediaID,
              project.mediaItem(id)?.kind == .video else { return }
        renderer.media.restart(id)
    }

    // MARK: - 編集

    func ensureColumns(_ count: Int) {
        if project.columnCount < count { project.columnCount = count }
    }

    func addColumn() {
        pushUndo()
        project.columnCount += 1
    }

    /// 右端の列を消す（中身があれば消える）。
    func removeLastColumn() {
        guard project.columnCount > 1 else { return }
        pushUndo()
        let last = project.columnCount - 1
        for i in project.surfaces.indices where project.surfaces[i].clips.count > last {
            project.surfaces[i].clips.removeSubrange(last...)
        }
        for (id, pb) in playback where pb.column == last { playback[id] = nil }
        project.columnCount = last
    }

    func setClip(_ clip: Clip?, surfaceID: UUID, column: Int) {
        guard let i = surfaceIndex(surfaceID) else { return }
        pushUndo()
        project.surfaces[i].setClip(clip, at: column)
        ensureColumns(column + 1)
        if clip == nil, playback[surfaceID]?.column == column { trigger(surfaceID, column: nil) }
    }

    /// 選んでいるマスを空にする（映っていればフェードアウト）。空にしたら true。
    @discardableResult
    func clearSelectedClip() -> Bool {
        guard case .clip(let id, let column) = selection, surface(id)?.clip(at: column) != nil else { return false }
        setClip(nil, surfaceID: id, column: column)
        return true
    }

    /// マスの中身を別のマスへ移す（copy なら複製）。移す先に中身があれば入れ替える。
    func moveClip(from src: (surfaceID: UUID, column: Int), to dst: (surfaceID: UUID, column: Int), copy: Bool) {
        guard src.surfaceID != dst.surfaceID || src.column != dst.column,
              let si = surfaceIndex(src.surfaceID), let di = surfaceIndex(dst.surfaceID),
              var moving = project.surfaces[si].clip(at: src.column) else { return }
        pushUndo()
        let existing = project.surfaces[di].clip(at: dst.column)
        if copy { moving.id = UUID() }
        project.surfaces[di].setClip(moving, at: dst.column)
        if !copy { project.surfaces[si].setClip(existing, at: src.column) }
        ensureColumns(dst.column + 1)

        // 映っているマスを動かしたら、映っているものが変わらないように追いかける
        if !copy {
            let srcActive = playback[src.surfaceID]?.column == src.column
            let dstActive = playback[dst.surfaceID]?.column == dst.column
            if src.surfaceID == dst.surfaceID {
                if srcActive { playback[src.surfaceID]?.column = dst.column }
                else if dstActive { playback[src.surfaceID]?.column = src.column }
            } else if srcActive {
                // 別の投影レイヤーへ移したら、元の投影レイヤーは消す
                trigger(src.surfaceID, column: nil)
            }
        }
        selection = .clip(dst.surfaceID, dst.column)
    }

    /// 登録済みの素材をマスに入れて出す。
    func liveSources(_ kind: SourceKind) -> [LiveSource] {
        kind == .camera ? cameras : syphonServers
    }

    /// Webカメラや Syphon の入力をマスに入れて、そのマスに切り替える。
    func putLive(_ source: LiveSource, surfaceID: UUID, column: Int) {
        var clip = surface(surfaceID)?.clip(at: column) ?? Clip()
        clip.source = source.kind
        clip.liveID = source.id
        clip.liveName = source.name
        setClip(clip, surfaceID: surfaceID, column: column)
        selection = .clip(surfaceID, column)
        trigger(surfaceID, column: column)
    }

    func putMedia(_ mediaID: UUID, surfaceID: UUID, column: Int) {
        guard project.mediaItem(mediaID) != nil else { return }
        var clip = surface(surfaceID)?.clip(at: column) ?? Clip()
        clip.source = .media
        clip.mediaID = mediaID
        setClip(clip, surfaceID: surfaceID, column: column)
        autoFit(surfaceID, to: mediaID)
        selection = .clip(surfaceID, column)
        trigger(surfaceID, column: column)
    }

    // MARK: - 投影レイヤーの大きさ

    /// 「最初の素材の比率に合わせる」のままなら、その素材の比率にする（1回だけ）。
    func autoFit(_ surfaceID: UUID, to mediaID: UUID) {
        guard let si = surfaceIndex(surfaceID), project.surfaces[si].fitToFirstMaterial,
              let aspect = project.mediaItem(mediaID)?.aspect else { return }
        project.surfaces[si].fitAspect(aspect, canvasWidth: project.canvasWidth, canvasHeight: project.canvasHeight)
        project.surfaces[si].fitToFirstMaterial = false
    }

    /// 投影レイヤーを素材の比率の長方形にする（四隅の位置合わせはやり直しになる）。
    func fitSurface(_ surfaceID: UUID, to mediaID: UUID) {
        guard let si = surfaceIndex(surfaceID), let aspect = project.mediaItem(mediaID)?.aspect else { return }
        pushUndo()
        project.surfaces[si].fitAspect(aspect, canvasWidth: project.canvasWidth, canvasHeight: project.canvasHeight)
        project.surfaces[si].fitToFirstMaterial = false
    }

    /// この投影レイヤーの行に入っている素材（重複なし、左から順）。
    func materials(on surfaceID: UUID) -> [MediaItem] {
        var seen = Set<UUID>()
        var out: [MediaItem] = []
        for clip in surface(surfaceID)?.clips.compactMap({ $0 }) ?? [] where clip.source == .media {
            guard let item = project.mediaItem(clip.mediaID), !seen.contains(item.id) else { continue }
            seen.insert(item.id)
            out.append(item)
        }
        return out
    }
}
