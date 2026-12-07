import Foundation
import simd

struct RGBA: Codable, Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    var simd: SIMD4<Float> { SIMD4(Float(r), Float(g), Float(b), Float(a)) }

    /// 面ごとに見分けやすい色を順番に返す。
    static func palette(_ i: Int) -> RGBA {
        let colors: [RGBA] = [
            RGBA(r: 0.20, g: 0.75, b: 1.00),
            RGBA(r: 1.00, g: 0.55, b: 0.15),
            RGBA(r: 0.45, g: 0.95, b: 0.35),
            RGBA(r: 0.95, g: 0.30, b: 0.65),
            RGBA(r: 0.95, g: 0.90, b: 0.25),
            RGBA(r: 0.65, g: 0.45, b: 1.00),
        ]
        return colors[((i % colors.count) + colors.count) % colors.count]
    }
}

/// 入力（ソース）から切り出す範囲。0〜1 の正規化座標。
struct CropRect: Codable, Equatable {
    var x = 0.0
    var y = 0.0
    var w = 1.0
    var h = 1.0
}

/// エッジブレンド（面の縁を黒へなだらかに落とす）。幅は面の内側座標 0〜0.5。
struct Feather: Codable, Equatable {
    var left = 0.0
    var right = 0.0
    var top = 0.0
    var bottom = 0.0
    /// プロジェクターのガンマ。重なり部分の明るさを揃えるための補正に使う。
    var gamma = 2.2

    var simd: SIMD4<Float> { SIMD4(Float(left), Float(right), Float(top), Float(bottom)) }
}

enum SourceKind: String, Codable, CaseIterable, Identifiable {
    case testPattern
    case solidColor
    case media
    /// Webカメラ（Clip.liveID はカメラの uniqueID）
    case camera
    /// ほかのアプリから Syphon で受け取る映像（Clip.liveID はアプリ名とサーバー名）
    case syphon

    var id: String { rawValue }

    var label: String {
        switch self {
        case .testPattern: "テストパターン"
        case .solidColor: "単色"
        case .media: "動画・画像"
        case .camera: "Webカメラ"
        case .syphon: "Syphon"
        }
    }

    var shaderValue: Float {
        switch self {
        case .testPattern: 0
        case .solidColor: 1
        case .media, .camera, .syphon: 2
        }
    }

    /// カメラや Syphon のように、ほかから届く映像か
    var isLive: Bool { self == .camera || self == .syphon }

    /// テクスチャを貼る種類か（収め方・切り抜きが効く）
    var usesTexture: Bool {
        switch self {
        case .media, .camera, .syphon: true
        case .testPattern, .solidColor: false
        }
    }
}

/// 素材を面に収める方法。
enum FitMode: String, Codable, CaseIterable, Identifiable {
    /// 比率を保って全体を収める（余白は透明）
    case contain
    /// 比率を保って面を埋める（はみ出しは切る）
    case cover
    /// 面いっぱいに引き伸ばす
    case stretch

    var id: String { rawValue }

    var label: String {
        switch self {
        case .contain: "比率を保って収める"
        case .cover: "比率を保って埋める"
        case .stretch: "引き伸ばす"
        }
    }

    /// 面の内側座標を素材の座標へ写すときの、中心からの拡大率。
    /// - Parameters:
    ///   - ma: 素材（切り抜き後）の幅 / 高さ
    ///   - sa: 面の幅 / 高さ
    func scale(mediaAspect ma: Double, surfaceAspect sa: Double) -> SIMD2<Double> {
        guard ma > 0, sa > 0 else { return SIMD2(1, 1) }
        switch self {
        case .stretch: return SIMD2(1, 1)
        case .contain: return ma > sa ? SIMD2(1, ma / sa) : SIMD2(sa / ma, 1)
        case .cover: return ma > sa ? SIMD2(sa / ma, 1) : SIMD2(1, ma / sa)
        }
    }
}

extension KeyedDecodingContainer {
    /// キーが無ければ既定値を使う（古い保存ファイルを読むため）。
    func value<T: Decodable>(_ key: Key, default fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }
}

/// 面の変形用メッシュ。制御点は四隅補正をかける前の単位正方形の中の座標で持つ。
/// 2×2 のときは変形なし（四隅補正だけ）になる。
struct MeshGrid: Codable, Equatable {
    var cols: Int
    var rows: Int
    var points: [P2]

    static func identity(cols: Int, rows: Int) -> MeshGrid {
        var pts: [P2] = []
        pts.reserveCapacity(cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                pts.append(P2(Double(c) / Double(cols - 1), Double(r) / Double(rows - 1)))
            }
        }
        return MeshGrid(cols: cols, rows: rows, points: pts)
    }

    subscript(c: Int, r: Int) -> P2 {
        get { points[r * cols + c] }
        set { points[r * cols + c] = newValue }
    }

    /// 範囲外の制御点は端の2点から直線で外挿する（端でも滑らかにするため）。
    private func control(_ c: Int, _ r: Int) -> P2 {
        if c < 0 { return 2 * control(0, r) - control(1, r) }
        if c >= cols { return 2 * control(cols - 1, r) - control(cols - 2, r) }
        if r < 0 { return 2 * control(c, 0) - control(c, 1) }
        if r >= rows { return 2 * control(c, rows - 1) - control(c, rows - 2) }
        return self[c, r]
    }

    /// (u, v) ∈ [0,1]² を Catmull-Rom 曲面で写す。制御点を必ず通る。
    func evaluate(_ u: Double, _ v: Double) -> P2 {
        let fu = min(max(u, 0), 1) * Double(cols - 1)
        let fv = min(max(v, 0), 1) * Double(rows - 1)
        let i = min(Int(fu), cols - 2)
        let j = min(Int(fv), rows - 2)
        let tu = fu - Double(i)
        let tv = fv - Double(j)
        var column: [P2] = []
        column.reserveCapacity(4)
        for k in -1...2 {
            column.append(catmullRom(
                control(i - 1, j + k), control(i, j + k), control(i + 1, j + k), control(i + 2, j + k), tu
            ))
        }
        return catmullRom(column[0], column[1], column[2], column[3], tv)
    }

    /// 今の変形を保ったまま、制御点の数を変える。
    func resampled(cols newCols: Int, rows newRows: Int) -> MeshGrid {
        var g = MeshGrid.identity(cols: newCols, rows: newRows)
        for r in 0..<newRows {
            for c in 0..<newCols {
                let u = Double(c) / Double(newCols - 1)
                let v = Double(r) / Double(newRows - 1)
                g[c, r] = evaluate(u, v)
            }
        }
        return g
    }
}

/// 投影レイヤー。壁や箱の一面など現実の場所に合わせた形と、グリッドの1行分の素材を持つ。
struct Surface: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var visible = true
    /// 左上・右上・右下・左下の順。キャンバス座標。
    var corners: [P2]
    var mesh = MeshGrid.identity(cols: 2, rows: 2)
    /// ガイドとテストパターンの色
    var color = RGBA.palette(0)
    var feather = Feather()
    /// 最初に素材が入ったとき、その素材の縦横比に合わせる。
    /// 四隅やメッシュを動かしたら（位置合わせを始めたら）オフになる。
    var fitToFirstMaterial = true
    /// 映す中身の縦横比（ピクセルの幅 / 高さ）。素材はこの比率の長方形として収めてから四隅へ変形する。
    /// 四隅を動かしても変わらないので、台形補正で素材の見え方（黒みの量）が変わらない。
    /// nil のときは今の四隅の形から測る（作った直後だけ。AppModel が早めに決める）。
    var contentAspect: Double?
    var opacity = 1.0
    /// 素材を切り替えるときのフェード時間（秒）
    var fade = 0.5
    /// グリッドの列ごとの素材。空のマスは nil。
    var clips: [Clip?] = []

    enum CodingKeys: String, CodingKey {
        case id, name, visible, corners, mesh, color, feather, fitToFirstMaterial, contentAspect
        case opacity, fade, clips
    }

    func clip(at column: Int) -> Clip? {
        column >= 0 && column < clips.count ? clips[column] : nil
    }

    mutating func setClip(_ clip: Clip?, at column: Int) {
        guard column >= 0 else { return }
        while clips.count <= column { clips.append(nil) }
        clips[column] = clip
    }

    /// 素材を収めるときの縦横比。
    func contentAspect(canvasWidth: Int, canvasHeight: Int) -> Double {
        contentAspect ?? pixelAspect(canvasWidth: canvasWidth, canvasHeight: canvasHeight)
    }

    /// 比率がまだ決まっていなければ、今の形の比率で決める。
    mutating func lockContentAspect(canvasWidth: Int, canvasHeight: Int) {
        if contentAspect == nil {
            contentAspect = pixelAspect(canvasWidth: canvasWidth, canvasHeight: canvasHeight)
        }
    }

    var homography: Homography { Homography(unitSquareTo: corners) }

    /// 面の内側座標 (u, v) をキャンバス座標へ。
    func map(_ u: Double, _ v: Double) -> P2 {
        homography.apply(mesh.evaluate(u, v))
    }

    /// キャンバスのピクセルで測った、面のおおよその幅 / 高さ（向かい合う辺の長さの平均）。
    func pixelAspect(canvasWidth: Int, canvasHeight: Int) -> Double {
        let s = P2(Double(canvasWidth), Double(canvasHeight))
        let c = corners.map { $0 * s }
        let w = (simd_distance(c[0], c[1]) + simd_distance(c[3], c[2])) / 2
        let h = (simd_distance(c[0], c[3]) + simd_distance(c[1], c[2])) / 2
        return h > 1e-9 ? w / h : 1
    }

    /// 素材の縦横比（ピクセルの幅 / 高さ）に合わせた長方形にする。
    /// 中心と横幅（上下の辺の長さの平均）を保ち、高さを変える。キャンバスより高くなるときは全体を縮める。
    mutating func fitAspect(_ aspect: Double, canvasWidth: Int, canvasHeight: Int) {
        guard aspect > 0, corners.count == 4 else { return }
        let size = P2(Double(canvasWidth), Double(canvasHeight))
        let px = corners.map { $0 * size }
        let center = (px[0] + px[1] + px[2] + px[3]) / 4
        var w = (simd_distance(px[0], px[1]) + simd_distance(px[3], px[2])) / 2
        if w < 1 { w = size.x * 0.4 }
        var h = w / aspect
        if h > size.y {
            h = size.y
            w = h * aspect
        }
        let half = P2(w / 2, h / 2)
        let rect = [
            center - half, P2(center.x + half.x, center.y - half.y),
            center + half, P2(center.x - half.x, center.y + half.y),
        ]
        corners = rect.map { $0 / size }
        contentAspect = aspect
    }

    /// メッシュの四隅の制御点の番号（左上・右上・右下・左下）。
    var meshCornerIndices: [Int] {
        [0, mesh.cols - 1, mesh.cols * mesh.rows - 1, (mesh.rows - 1) * mesh.cols]
    }

    /// メッシュの四隅を単位正方形の角に固定し、角の位置は四隅補正（corners）側で持つ。
    /// 見た目は変えない。moving を渡すと、その角だけ target（キャンバス座標）へ動かし、
    /// ほかのメッシュの点はキャンバス上の位置を保つ。
    mutating func normalizeMeshCorners(moving k: Int? = nil, to target: P2 = .zero) {
        let h = homography
        let canvas = mesh.points.map(h.apply)
        let ci = meshCornerIndices
        let unit = [P2(0, 0), P2(1, 0), P2(1, 1), P2(0, 1)]
        for c in 0..<4 {
            corners[c] = c == k ? target : canvas[ci[c]]
            mesh.points[ci[c]] = unit[c]
        }
        let inv = homography.inverse
        for j in mesh.points.indices where !ci.contains(j) {
            mesh.points[j] = inv.apply(canvas[j])
        }
    }

    static func rect(name: String, x: Double, y: Double, w: Double, h: Double, color: RGBA) -> Surface {
        Surface(
            name: name,
            corners: [P2(x, y), P2(x + w, y), P2(x + w, y + h), P2(x, y + h)],
            color: color
        )
    }

    /// メディアと同じ縦横比の長方形の面。キャンバスの maxFraction 以内に収まる大きさで center に置く。
    static func fitted(name: String, aspect: Double, canvasWidth: Int, canvasHeight: Int,
                       center: P2 = P2(0.5, 0.5), maxFraction: Double = 0.6, color: RGBA) -> Surface {
        let cw = Double(canvasWidth), ch = Double(canvasHeight)
        let a = aspect > 0 ? aspect : 16.0 / 9.0
        let hPx = min(maxFraction * ch, maxFraction * cw / a)
        let wPx = hPx * a
        let w = wPx / cw, h = hPx / ch
        var s = Surface.rect(name: name, x: center.x - w / 2, y: center.y - h / 2, w: w, h: h, color: color)
        s.fitToFirstMaterial = false   // すでに素材の比率になっている
        s.contentAspect = a
        return s
    }

    static let placeholder = Surface.rect(name: "", x: 0, y: 0, w: 1, h: 1, color: .palette(0))
}

extension Surface {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, default: UUID())
        name = try c.value(.name, default: "投影レイヤー")
        visible = try c.value(.visible, default: true)
        corners = try c.decode([P2].self, forKey: .corners)
        mesh = try c.value(.mesh, default: .identity(cols: 2, rows: 2))
        color = try c.value(.color, default: .palette(0))
        feather = try c.value(.feather, default: Feather())
        // 古いファイルの投影レイヤーは位置合わせ済みかもしれないので、勝手に変えない
        fitToFirstMaterial = try c.value(.fitToFirstMaterial, default: false)
        contentAspect = try c.decodeIfPresent(Double.self, forKey: .contentAspect)
        opacity = try c.value(.opacity, default: 1.0)
        fade = try c.value(.fade, default: 0.5)
        clips = try c.value(.clips, default: [])
    }
}

/// グリッドの1マスに入る素材。
struct Clip: Identifiable, Codable, Equatable {
    var id = UUID()
    var source: SourceKind = .media
    var mediaID: UUID?
    var color = RGBA.palette(0)
    var fit: FitMode = .contain
    /// 素材から切り出す範囲
    var crop = CropRect()
    /// Webカメラ・Syphon のときの入力元（LiveSource.id）
    var liveID: String?
    /// 入力元の表示名（つながっていないときにも名前を出すため）
    var liveName: String?

    enum CodingKeys: String, CodingKey {
        case id, source, mediaID, color, fit, crop, liveID, liveName
    }

    static let placeholder = Clip()

    static func media(_ id: UUID) -> Clip { Clip(source: .media, mediaID: id) }
}

extension Clip {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, default: UUID())
        source = try c.value(.source, default: .media)
        mediaID = try c.decodeIfPresent(UUID.self, forKey: .mediaID)
        liveID = try c.decodeIfPresent(String.self, forKey: .liveID)
        liveName = try c.decodeIfPresent(String.self, forKey: .liveName)
        color = try c.value(.color, default: .palette(0))
        fit = try c.value(.fit, default: .contain)
        crop = try c.value(.crop, default: CropRect())
    }
}

/// 黒で塗りつぶすマスク。反転すると外側を塗る。
struct MaskShape: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var visible = true
    var inverted = false
    var points: [P2]
    /// true: すべての投影レイヤーの上に黒で重ねる。false: surfaceIDs の投影レイヤーだけを切り抜く
    var allSurfaces = true
    /// allSurfaces が false のときに切り抜く投影レイヤー
    var surfaceIDs: [UUID] = []

    static let placeholder = MaskShape(name: "", points: [])

    /// この投影レイヤーだけを切り抜くマスクか
    func cuts(_ surfaceID: UUID) -> Bool {
        !allSurfaces && surfaceIDs.contains(surfaceID)
    }
}

extension MaskShape {
    enum CodingKeys: String, CodingKey {
        case id, name, visible, inverted, points, allSurfaces, surfaceIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, default: UUID())
        name = try c.value(.name, default: "マスク")
        visible = try c.value(.visible, default: true)
        inverted = try c.value(.inverted, default: false)
        points = try c.value(.points, default: [])
        // 前の版のマスクは、すべての投影レイヤーに効く
        allSurfaces = try c.value(.allSurfaces, default: true)
        surfaceIDs = try c.value(.surfaceIDs, default: [])
    }
}

struct MediaItem: Identifiable, Codable, Equatable {
    enum Kind: String, Codable {
        case image
        case video
    }

    var id = UUID()
    var name: String
    var path: String
    var kind: Kind
    var muted = true
    /// 縦横のピクセル数（調べられなかったときは nil）
    var width: Double?
    var height: Double?

    var url: URL { URL(fileURLWithPath: path) }

    /// 幅 / 高さ
    var aspect: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return width / height
    }
}

struct Project: Codable, Equatable {
    /// 3: 投影レイヤーが素材の行も持つ（レイヤーと統合）
    /// 2: 投影レイヤー（形）とレイヤー（素材の行）が別
    /// 1: 面が素材を1つだけ持つ
    static let currentVersion = 3

    var version = Project.currentVersion
    var canvasWidth = 1920
    var canvasHeight = 1080
    /// 投影レイヤー。配列の前ほど下（奥）に重なる
    var surfaces: [Surface] = []
    var masks: [MaskShape] = []
    var media: [MediaItem] = []
    /// グリッドの列の数
    var columnCount = 4
    /// プロジェクターの並べ方（2台以上でキャンバスを分けて映す）
    var projectors = ProjectorLayout()

    enum CodingKeys: String, CodingKey {
        case version, canvasWidth, canvasHeight, surfaces, masks, media, columnCount, projectors
    }

    private enum LegacyKeys: String, CodingKey {
        case layers
    }

    var aspect: Double { Double(canvasWidth) / Double(max(canvasHeight, 1)) }

    func surface(_ id: UUID?) -> Surface? {
        guard let id else { return nil }
        return surfaces.first { $0.id == id }
    }

    func mediaItem(_ id: UUID?) -> MediaItem? {
        guard let id else { return nil }
        return media.first { $0.id == id }
    }

    mutating func lockSurfaceAspects() {
        for i in surfaces.indices {
            surfaces[i].lockContentAspect(canvasWidth: canvasWidth, canvasHeight: canvasHeight)
        }
    }

    static var sample: Project {
        var p = Project()
        p.surfaces = [Surface.rect(name: "投影レイヤー 1", x: 0.25, y: 0.2, w: 0.5, h: 0.6, color: .palette(0))]
        p.lockSurfaceAspects()
        return p
    }
}

extension Project {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.value(.version, default: 1)
        canvasWidth = try c.value(.canvasWidth, default: 1920)
        canvasHeight = try c.value(.canvasHeight, default: 1080)
        surfaces = try c.value(.surfaces, default: [])
        masks = try c.value(.masks, default: [])
        media = try c.value(.media, default: [])
        columnCount = max(1, try c.value(.columnCount, default: 4))
        projectors = try c.value(.projectors, default: ProjectorLayout())

        if version < 2 {
            // 版 1 は面が素材を1つ持っていたので、その面の1列目に入れる
            let legacy = try c.value(.surfaces, default: [LegacySurfaceContent]())
            for item in legacy {
                guard let source = item.source, source != .testPattern,
                      let i = surfaces.firstIndex(where: { $0.id == item.id }) else { continue }
                var clip = Clip(source: source, mediaID: item.mediaID)
                clip.color = item.color ?? .palette(0)
                clip.crop = item.crop ?? CropRect()
                clip.fit = .stretch   // 以前は面いっぱいに引き伸ばしていた
                surfaces[i].setClip(clip, at: 0)
            }
        } else if version < 3 {
            let lc = try decoder.container(keyedBy: LegacyKeys.self)
            let layers = try lc.value(.layers, default: [LegacyLayer]())
            surfaces = Self.merge(surfaces: surfaces, layers: layers)
        }
        version = Project.currentVersion
        // 比率を持たない古い投影レイヤーは、保存されていた四隅の形の比率にする
        lockSurfaceAspects()
        columnCount = max(columnCount, surfaces.map(\.clips.count).max() ?? 0)
    }

    /// 版 2 の「形」と「素材の行」を、行ごとの投影レイヤーにまとめる。
    /// 同じ形を2つ以上の行が使っていたら形をコピーする。どの行も使っていない形は素材なしで奥に残す。
    private static func merge(surfaces: [Surface], layers: [LegacyLayer]) -> [Surface] {
        var claimed = Set<UUID>()
        var rows: [Surface] = []
        for (n, layer) in layers.enumerated() {
            var s: Surface
            if let sid = layer.surfaceID, let base = surfaces.first(where: { $0.id == sid }) {
                s = base
                if claimed.contains(sid) {
                    s.id = UUID()
                    s.name = "\(base.name)（\(layer.name)）"
                }
                claimed.insert(sid)
            } else {
                // 投影先のなかった行は、真ん中に新しい形を作る
                s = Surface.rect(name: layer.name, x: 0.3, y: 0.3, w: 0.4, h: 0.4, color: .palette(surfaces.count + n))
                s.fitToFirstMaterial = false
            }
            s.visible = s.visible && layer.visible
            s.opacity = layer.opacity
            s.fade = layer.fade
            s.clips = layer.clips
            rows.append(s)
        }
        return surfaces.filter { !claimed.contains($0.id) } + rows
    }
}

/// 版 2 のレイヤー（グリッドの1行）。
private struct LegacyLayer: Decodable {
    var name = "レイヤー"
    var visible = true
    var surfaceID: UUID?
    var opacity = 1.0
    var fade = 0.5
    var clips: [Clip?] = []

    enum CodingKeys: String, CodingKey {
        case name, visible, surfaceID, opacity, fade, clips
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.value(.name, default: "レイヤー")
        visible = try c.value(.visible, default: true)
        surfaceID = try c.decodeIfPresent(UUID.self, forKey: .surfaceID)
        opacity = try c.value(.opacity, default: 1.0)
        fade = try c.value(.fade, default: 0.5)
        clips = try c.value(.clips, default: [])
    }
}

/// 版 1 の面に入っていた素材の情報。
private struct LegacySurfaceContent: Decodable {
    var id: UUID
    var source: SourceKind?
    var mediaID: UUID?
    var color: RGBA?
    var crop: CropRect?
    var opacity: Double?
}
