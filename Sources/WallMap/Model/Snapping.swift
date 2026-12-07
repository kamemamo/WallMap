import simd

/// 吸い付く先。座標はキャンバス座標（0〜1）。
struct SnapTargets {
    /// 角（投影レイヤーの四隅・マスクの点・キャンバスの角と中心）。辺より優先する
    var points: [P2] = []
    /// 辺（投影レイヤーの輪郭・マスクの辺・キャンバスの縁）
    var segments: [(P2, P2)] = []

    static func canvas() -> SnapTargets {
        let c = [P2(0, 0), P2(1, 0), P2(1, 1), P2(0, 1)]
        return SnapTargets(
            points: c + [P2(0.5, 0.5), P2(0.5, 0), P2(1, 0.5), P2(0.5, 1), P2(0, 0.5)],
            segments: [(c[0], c[1]), (c[1], c[2]), (c[2], c[3]), (c[3], c[0])]
        )
    }

    mutating func addPolygon(_ pts: [P2], corners: [P2]) {
        points += corners
        guard pts.count >= 2 else { return }
        for i in pts.indices {
            segments.append((pts[i], pts[(i + 1) % pts.count]))
        }
    }
}

/// 吸い付いた結果。
struct Snap: Equatable {
    /// 動かす量（キャンバス座標）
    var offset: P2
    /// 吸い付いた場所（画面に印を出す）
    var marker: P2
}

enum Snapper {
    /// 線分上で p にいちばん近い点。
    static func closestPoint(_ p: P2, _ a: P2, _ b: P2) -> P2 {
        let ab = b - a
        let len2 = simd_length_squared(ab)
        if len2 < 1e-18 { return a }
        let t = max(0, min(1, simd_dot(p - a, ab) / len2))
        return a + ab * t
    }

    /// 動かしている点たちを、いちばん近い吸い付き先へ寄せる量を返す。
    /// 角が threshold 以内にあれば角に、なければ辺に吸い付く。
    /// - Parameters:
    ///   - moving: 吸い付かせたい点（四隅をまとめて動かすときは4点）
    ///   - scale: キャンバス座標 → 画面のポイントへの倍率（距離を画面上で測るため）
    ///   - threshold: 吸い付く距離（画面のポイント）
    static func snap(_ moving: [P2], to targets: SnapTargets, scale: P2, threshold: Double) -> Snap? {
        func dist(_ a: P2, _ b: P2) -> Double { simd_distance(a * scale, b * scale) }

        var best: (snap: Snap, d: Double)?
        func consider(from p: P2, to q: P2) {
            let d = dist(p, q)
            guard d <= threshold, d < (best?.d ?? .infinity) else { return }
            best = (Snap(offset: q - p, marker: q), d)
        }

        for p in moving {
            for q in targets.points { consider(from: p, to: q) }
        }
        if let best { return best.snap }

        for p in moving {
            for (a, b) in targets.segments {
                // 画面上での最近点（縦横の倍率が違うので画面座標で求める）
                let q = closestPoint(p * scale, a * scale, b * scale) / scale
                consider(from: p, to: q)
            }
        }
        return best?.snap
    }
}
