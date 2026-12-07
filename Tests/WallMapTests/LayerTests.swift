import Foundation
import simd
import Testing
@testable import WallMap

@Test func legacyV1ProjectPutsContentInFirstColumn() throws {
    let mediaID = UUID()
    let surfaceID = UUID()
    let patternSurfaceID = UUID()
    // 版 1 の保存ファイル（面が素材を持っていた）
    let json = """
    {
      "version": 1, "canvasWidth": 1920, "canvasHeight": 1080,
      "masks": [],
      "media": [{"id": "\(mediaID)", "name": "a.mp4", "path": "/tmp/a.mp4", "kind": "video", "muted": true}],
      "surfaces": [
        {"id": "\(surfaceID)", "name": "壁", "visible": true,
         "corners": [[0,0],[1,0],[1,1],[0,1]],
         "mesh": {"cols": 2, "rows": 2, "points": [[0,0],[1,0],[0,1],[1,1]]},
         "source": "media", "mediaID": "\(mediaID)",
         "color": {"r": 1, "g": 0, "b": 0, "a": 1},
         "crop": {"x": 0.5, "y": 0, "w": 0.5, "h": 1},
         "opacity": 0.7,
         "feather": {"left": 0, "right": 0, "top": 0, "bottom": 0, "gamma": 2.2}},
        {"id": "\(patternSurfaceID)", "name": "箱", "visible": true,
         "corners": [[0,0],[1,0],[1,1],[0,1]],
         "source": "testPattern"}
      ]
    }
    """
    let p = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    #expect(p.version == Project.currentVersion)
    #expect(p.surfaces.count == 2)
    let wall = try #require(p.surface(surfaceID))
    #expect(wall.name == "壁")
    #expect(abs(wall.opacity - 0.7) < 1e-9)
    #expect(p.surface(patternSurfaceID)?.clips.compactMap { $0 }.isEmpty == true)   // テストパターンは入れない
    let clip = try #require(wall.clip(at: 0))
    #expect(clip.source == .media)
    #expect(clip.mediaID == mediaID)
    #expect(clip.crop == CropRect(x: 0.5, y: 0, w: 0.5, h: 1))
    #expect(clip.fit == .stretch)   // 以前は面いっぱいに引き伸ばしていた
    #expect(p.columnCount >= 1)
}

@Test func newProjectRoundTripsClips() throws {
    var p = Project.sample
    p.surfaces[0].setClip(Clip(source: .solidColor), at: 2)
    p.surfaces[0].opacity = 0.4
    p.columnCount = 5
    let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    #expect(back == p)
    #expect(back.surfaces[0].clip(at: 1) == nil)
    #expect(back.surfaces[0].clip(at: 2)?.source == .solidColor)
}

@Test func legacyV2LayersMergeIntoSurfaces() throws {
    let wall = UUID(), box = UUID(), unused = UUID(), mediaID = UUID()
    let square = #"[[0.1,0.1],[0.4,0.1],[0.4,0.4],[0.1,0.4]]"#
    // 版 2: 形（surfaces）と素材の行（layers）が別。壁を2つの行が使い、unused はどの行も使わない
    let json = """
    {
      "version": 2, "canvasWidth": 1920, "canvasHeight": 1080, "columnCount": 3,
      "masks": [], "media": [{"id": "\(mediaID)", "name": "a.png", "path": "/tmp/a.png", "kind": "image", "muted": true}],
      "surfaces": [
        {"id": "\(wall)", "name": "壁", "corners": \(square)},
        {"id": "\(box)", "name": "箱", "corners": \(square)},
        {"id": "\(unused)", "name": "未使用", "corners": \(square)}
      ],
      "layers": [
        {"name": "背景", "surfaceID": "\(wall)", "opacity": 0.5, "fade": 1.5,
         "clips": [{"source": "media", "mediaID": "\(mediaID)"}]},
        {"name": "箱の映像", "surfaceID": "\(box)", "visible": false, "clips": [null, {"source": "solidColor"}]},
        {"name": "文字", "surfaceID": "\(wall)", "clips": [{"source": "testPattern"}]},
        {"name": "行き先なし", "clips": []}
      ]
    }
    """
    let p = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    #expect(p.version == Project.currentVersion)
    // 奥から: 未使用 → 背景（壁）→ 箱 → 文字（壁のコピー）→ 行き先なし
    #expect(p.surfaces.map(\.name) == ["未使用", "壁", "箱", "壁（文字）", "行き先なし"])
    #expect(p.surfaces[0].id == unused && p.surfaces[0].clips.isEmpty)
    #expect(p.surfaces[1].id == wall)
    #expect(abs(p.surfaces[1].opacity - 0.5) < 1e-9 && abs(p.surfaces[1].fade - 1.5) < 1e-9)
    #expect(p.surfaces[1].clip(at: 0)?.mediaID == mediaID)
    #expect(p.surfaces[2].visible == false)
    #expect(p.surfaces[2].clip(at: 1)?.source == .solidColor)
    #expect(p.surfaces[3].id != wall)
    #expect(p.surfaces[3].corners == p.surfaces[1].corners)   // 形をコピーする
    #expect(p.surfaces.allSatisfy { $0.contentAspect != nil })
    #expect(Set(p.surfaces.map(\.id)).count == 5)
}

@Test func fitModeScales() {
    // 横長の素材 (2:1) を正方形の面へ
    #expect(FitMode.contain.scale(mediaAspect: 2, surfaceAspect: 1) == SIMD2(1, 2))     // 上下に余白
    #expect(FitMode.cover.scale(mediaAspect: 2, surfaceAspect: 1) == SIMD2(0.5, 1))     // 左右を切る
    #expect(FitMode.stretch.scale(mediaAspect: 2, surfaceAspect: 1) == SIMD2(1, 1))
    // 縦長の素材 (1:2) を正方形の面へ
    #expect(FitMode.contain.scale(mediaAspect: 0.5, surfaceAspect: 1) == SIMD2(2, 1))
    #expect(FitMode.cover.scale(mediaAspect: 0.5, surfaceAspect: 1) == SIMD2(1, 0.5))
    // 同じ比率なら等倍
    #expect(FitMode.contain.scale(mediaAspect: 16.0 / 9, surfaceAspect: 16.0 / 9) == SIMD2(1, 1))
}

@Test func crossfadeBetweenClips() {
    var layer = Surface.rect(name: "L", x: 0, y: 0, w: 1, h: 1, color: .palette(0))
    layer.fade = 1.0
    layer.setClip(Clip(source: .solidColor), at: 0)
    layer.setClip(Clip(source: .testPattern), at: 1)
    let pb = LayerPlayback(column: 1, previous: 0, start: 10)

    let start = Renderer.passes(for: layer, playback: pb, now: 10)
    #expect(start.map(\.clip.source) == [.solidColor, .testPattern])
    #expect(abs(start[0].alpha - 1) < 1e-9 && abs(start[1].alpha) < 1e-9)

    let mid = Renderer.passes(for: layer, playback: pb, now: 10.5)
    #expect(abs(mid[1].alpha - 0.5) < 1e-9)

    let done = Renderer.passes(for: layer, playback: pb, now: 11.2)
    #expect(done.map(\.clip.source) == [.testPattern])   // 終われば前の素材は描かない
    #expect(abs(done[0].alpha - 1) < 1e-9)
}

@Test func fadeOutWhenLayerIsCleared() {
    var layer = Surface.rect(name: "L", x: 0, y: 0, w: 1, h: 1, color: .palette(0))
    layer.opacity = 0.5
    layer.fade = 2.0
    layer.setClip(Clip(source: .solidColor), at: 0)
    let pb = LayerPlayback(column: nil, previous: 0, start: 0)
    let mid = Renderer.passes(for: layer, playback: pb, now: 1)
    #expect(mid.count == 1)
    #expect(abs(mid[0].alpha - 0.25) < 1e-9)   // (1 - 0.5) × 不透明度 0.5
    #expect(Renderer.passes(for: layer, playback: pb, now: 2.5).isEmpty)
}

@Test func fitAspectKeepsCenterAndWidth() {
    var s = Surface.rect(name: "s", x: 0.2, y: 0.3, w: 0.5, h: 0.4, color: .palette(0))
    let before = s.corners.reduce(P2.zero, +) / 4
    s.fitAspect(4.0 / 3.0, canvasWidth: 1920, canvasHeight: 1080)
    #expect(abs(s.pixelAspect(canvasWidth: 1920, canvasHeight: 1080) - 4.0 / 3.0) < 1e-9)
    let after = s.corners.reduce(P2.zero, +) / 4
    #expect(simd_distance(before, after) < 1e-9)
    #expect(abs((s.corners[1].x - s.corners[0].x) - 0.5) < 1e-9)   // 横幅はそのまま
}

@Test func fitAspectShrinksWhenTooTall() {
    var s = Surface.rect(name: "s", x: 0.1, y: 0.4, w: 0.8, h: 0.2, color: .palette(0))
    s.fitAspect(9.0 / 16.0, canvasWidth: 1920, canvasHeight: 1080)   // 縦長の素材
    let hPx = (s.corners[3].y - s.corners[0].y) * 1080
    #expect(hPx <= 1080 + 1e-6)
    #expect(abs(s.pixelAspect(canvasWidth: 1920, canvasHeight: 1080) - 9.0 / 16.0) < 1e-9)
}

@Test func oldSurfacesDoNotAutoFit() throws {
    let json = #"{"name": "壁", "corners": [[0,0],[1,0],[1,1],[0,1]]}"#
    let s = try JSONDecoder().decode(Surface.self, from: Data(json.utf8))
    #expect(s.fitToFirstMaterial == false)
    #expect(Surface.rect(name: "新", x: 0, y: 0, w: 1, h: 1, color: .palette(0)).fitToFirstMaterial)
}

@MainActor @Test func addSurfaceAddsRowAndUndoes() {
    let model = AppModel()
    let surfaces = model.project.surfaces.count
    model.addSurface()
    #expect(model.project.surfaces.count == surfaces + 1)
    let id = model.project.surfaces.last!.id
    model.setClip(Clip(source: .solidColor), surfaceID: id, column: 0)
    model.trigger(id, column: 0)
    #expect(model.isActive(id, 0))
    model.delete(.surface(id))
    #expect(model.playback[id] == nil)
    model.undo()
    model.undo()
    model.undo()
    #expect(model.project.surfaces.count == surfaces)
}

@Test func contentAspectStaysWhenCornersMove() throws {
    var s = Surface.rect(name: "s", x: 0.2, y: 0.2, w: 0.4, h: 0.4, color: .palette(0))
    s.fitAspect(4.0 / 3.0, canvasWidth: 1920, canvasHeight: 1080)
    s.corners[1].x += 0.2   // 右上だけ大きく動かす
    s.corners[3].y += 0.1
    #expect(abs(s.contentAspect(canvasWidth: 1920, canvasHeight: 1080) - 4.0 / 3.0) < 1e-9)
    // 保存して読み直しても同じ
    let back = try JSONDecoder().decode(Surface.self, from: JSONEncoder().encode(s))
    #expect(back.contentAspect == s.contentAspect)
}

@Test func oldProjectsGetAspectFromShape() throws {
    var p = Project.sample
    p.surfaces[0].contentAspect = nil
    let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    let expected = p.surfaces[0].pixelAspect(canvasWidth: p.canvasWidth, canvasHeight: p.canvasHeight)
    #expect(abs((back.surfaces[0].contentAspect ?? 0) - expected) < 1e-9)
}

@MainActor @Test func hiddenSurfaceIsPickableOnlyWhenSelected() {
    let model = AppModel()
    let id = model.project.surfaces[0].id
    let inside = model.project.surfaces[0].corners.reduce(P2.zero, +) / 4
    model.toggleVisible(.surface(id))
    model.selection = nil
    #expect(model.hitTest(inside) == nil)                // 隠したものはクリックで選べない
    model.selection = .clip(id, 0)                       // グリッドのマスで選んでいれば
    #expect(model.hitTest(inside) == .surface(id))       // 隠していても選べる
    #expect(model.handles(for: .clip(id, 0)).count == 4) // マスを選んでいても四隅をつかめる
    #expect(model.handleTarget(.clip(id, 0), 2) == .surfaceCorner(id, 2))
}
