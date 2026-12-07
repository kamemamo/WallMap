import CoreGraphics
import Foundation
import simd

/// キャンバス座標（0〜1、左上原点・y は下向き）の点。
typealias P2 = SIMD2<Double>

// MARK: - ホモグラフィ（四隅の台形補正）

/// 単位正方形を任意の四角形へ写す射影変換。
struct Homography {
    var m: simd_double3x3

    static let identity = Homography(m: matrix_identity_double3x3)

    init(m: simd_double3x3) {
        self.m = m
    }

    /// 単位正方形の (0,0) (1,0) (1,1) (0,1) を q[0] q[1] q[2] q[3] に写す変換を作る（Heckbert の方法）。
    init(unitSquareTo q: [P2]) {
        precondition(q.count == 4, "四隅は4点必要")
        let x0 = q[0].x, y0 = q[0].y
        let x1 = q[1].x, y1 = q[1].y
        let x2 = q[2].x, y2 = q[2].y
        let x3 = q[3].x, y3 = q[3].y

        let sx = x0 - x1 + x2 - x3
        let sy = y0 - y1 + y2 - y3
        let dx1 = x1 - x2, dx2 = x3 - x2
        let dy1 = y1 - y2, dy2 = y3 - y2
        let det = dx1 * dy2 - dx2 * dy1

        var g = 0.0, h = 0.0
        if (abs(sx) > 1e-12 || abs(sy) > 1e-12), abs(det) > 1e-12 {
            g = (sx * dy2 - dx2 * sy) / det
            h = (dx1 * sy - sx * dy1) / det
        }
        let a = x1 - x0 + g * x1
        let b = x3 - x0 + h * x3
        let c = x0
        let d = y1 - y0 + g * y1
        let e = y3 - y0 + h * y3
        let f = y0
        m = simd_double3x3(rows: [
            SIMD3(a, b, c),
            SIMD3(d, e, f),
            SIMD3(g, h, 1),
        ])
    }

    func apply(_ p: P2) -> P2 {
        let r = m * SIMD3(p.x, p.y, 1)
        let w = abs(r.z) < 1e-12 ? 1e-12 : r.z
        return P2(r.x / w, r.y / w)
    }

    var inverse: Homography {
        let det = m.determinant
        if abs(det) < 1e-15 { return .identity }
        return Homography(m: m.inverse)
    }
}

// MARK: - Catmull-Rom 補間

@inline(__always)
func catmullRom(_ p0: P2, _ p1: P2, _ p2: P2, _ p3: P2, _ t: Double) -> P2 {
    let t2 = t * t, t3 = t2 * t
    let a = 2 * p1
    let b = (p2 - p0) * t
    let c = (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
    let d = (3 * p1 - p0 - 3 * p2 + p3) * t3
    return 0.5 * (a + b + c + d)
}

// MARK: - 補助

/// 描画先の大きさに、指定アスペクト比のキャンバスを中央に収めた矩形（左上原点）。
func canvasRect(in size: CGSize, aspect: Double, margin: CGFloat = 0) -> CGRect {
    canvasRect(in: size, aspect: aspect, margin: margin, showing: CGRect(x: 0, y: 0, width: 1, height: 1))
}

/// bounds（キャンバス座標。キャンバスの外も含められる）が全部見えるように置いたときの、キャンバスの矩形。
func canvasRect(in size: CGSize, aspect: Double, margin: CGFloat, showing bounds: CGRect) -> CGRect {
    let avail = CGSize(width: max(size.width - margin * 2, 1), height: max(size.height - margin * 2, 1))
    let bw = max(bounds.width, 1e-6), bh = max(bounds.height, 1e-6)
    // キャンバスの幅 w（高さは w / aspect）
    let w = min(avail.width / bw, avail.height * aspect / bh)
    let h = w / aspect
    let x = (size.width - bw * w) / 2 - bounds.minX * w
    let y = (size.height - bh * h) / 2 - bounds.minY * h
    return CGRect(x: x, y: y, width: w, height: h)
}

/// 点が多角形の内側にあるか（偶奇規則）。
func pointInPolygon(_ p: P2, _ poly: [P2]) -> Bool {
    guard poly.count >= 3 else { return false }
    var inside = false
    var j = poly.count - 1
    for i in 0..<poly.count {
        let a = poly[i], b = poly[j]
        if (a.y > p.y) != (b.y > p.y) {
            let x = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
            if p.x < x { inside.toggle() }
        }
        j = i
    }
    return inside
}

/// 点と線分の距離。
func distanceToSegment(_ p: P2, _ a: P2, _ b: P2) -> Double {
    let ab = b - a
    let len2 = simd_length_squared(ab)
    if len2 < 1e-18 { return simd_distance(p, a) }
    let t = max(0, min(1, simd_dot(p - a, ab) / len2))
    return simd_distance(p, a + ab * t)
}
