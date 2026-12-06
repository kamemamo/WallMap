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

    var id: String { rawValue }

    var label: String {
        switch self {
        case .testPattern: "テストパターン"
        case .solidColor: "単色"
        case .media: "動画・画像"
        }
    }

    var shaderValue: Float {
        switch self {
        case .testPattern: 0
        case .solidColor: 1
        case .media: 2
        }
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

struct Surface: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var visible = true
    /// 左上・右上・右下・左下の順。キャンバス座標。
    var corners: [P2]
    var mesh = MeshGrid.identity(cols: 2, rows: 2)
    var source: SourceKind = .testPattern
    var mediaID: UUID?
    var color = RGBA.palette(0)
    var crop = CropRect()
    var opacity = 1.0
    var feather = Feather()

    var homography: Homography { Homography(unitSquareTo: corners) }

    /// 面の内側座標 (u, v) をキャンバス座標へ。
    func map(_ u: Double, _ v: Double) -> P2 {
        homography.apply(mesh.evaluate(u, v))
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
        return .rect(name: name, x: center.x - w / 2, y: center.y - h / 2, w: w, h: h, color: color)
    }

    static let placeholder = Surface.rect(name: "", x: 0, y: 0, w: 1, h: 1, color: .palette(0))
}

/// 黒で塗りつぶすマスク。反転すると外側を塗る。
struct MaskShape: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var visible = true
    var inverted = false
    var points: [P2]

    static let placeholder = MaskShape(name: "", points: [])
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
    var version = 1
    var canvasWidth = 1920
    var canvasHeight = 1080
    var surfaces: [Surface] = []
    var masks: [MaskShape] = []
    var media: [MediaItem] = []

    var aspect: Double { Double(canvasWidth) / Double(max(canvasHeight, 1)) }

    static var sample: Project {
        var p = Project()
        p.surfaces = [Surface.rect(name: "面 1", x: 0.25, y: 0.2, w: 0.5, h: 0.6, color: .palette(0))]
        return p
    }
}
