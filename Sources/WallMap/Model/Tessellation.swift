import Foundation

/// GPU に渡す面の三角形メッシュ。
struct SurfaceMesh {
    /// 1頂点あたり6つの Float: キャンバス座標 xy, テクスチャ座標 uv, 面の内側座標 local。
    var vertices: [Float]
    var indices: [UInt32]
    /// 面の外周（キャンバス座標）。当たり判定とガイド線に使う。
    var outline: [P2]

    static let floatsPerVertex = 6
}

extension Surface {
    /// 面を細かい三角形に分ける。分割が細かいので四隅補正の遠近も見た目上正しくなる。
    func tessellate() -> SurfaceMesh {
        let su = max(32, (mesh.cols - 1) * 12)
        let sv = max(32, (mesh.rows - 1) * 12)
        let h = homography
        let rowLen = su + 1

        var verts: [Float] = []
        verts.reserveCapacity((su + 1) * (sv + 1) * SurfaceMesh.floatsPerVertex)
        var grid: [P2] = []
        grid.reserveCapacity((su + 1) * (sv + 1))

        for j in 0...sv {
            let v = Double(j) / Double(sv)
            for i in 0...su {
                let u = Double(i) / Double(su)
                let p = h.apply(mesh.evaluate(u, v))
                grid.append(p)
                verts.append(Float(p.x))
                verts.append(Float(p.y))
                verts.append(Float(crop.x + u * crop.w))
                verts.append(Float(crop.y + v * crop.h))
                verts.append(Float(u))
                verts.append(Float(v))
            }
        }

        var idx: [UInt32] = []
        idx.reserveCapacity(su * sv * 6)
        for j in 0..<sv {
            for i in 0..<su {
                let a = UInt32(j * rowLen + i)
                let b = a + 1
                let c = a + UInt32(rowLen)
                let d = c + 1
                idx += [a, b, c, b, d, c]
            }
        }

        var outline: [P2] = []
        for i in 0...su { outline.append(grid[i]) }
        for j in 1...sv { outline.append(grid[j * rowLen + su]) }
        for i in stride(from: su - 1, through: 0, by: -1) { outline.append(grid[sv * rowLen + i]) }
        for j in stride(from: sv - 1, through: 1, by: -1) { outline.append(grid[j * rowLen]) }

        return SurfaceMesh(vertices: verts, indices: idx, outline: outline)
    }

    /// メッシュの制御線（ガイド表示用）。
    func meshLines(samples: Int = 32) -> [[P2]] {
        var lines: [[P2]] = []
        for c in 0..<mesh.cols {
            let u = Double(c) / Double(mesh.cols - 1)
            lines.append((0...samples).map { map(u, Double($0) / Double(samples)) })
        }
        for r in 0..<mesh.rows {
            let v = Double(r) / Double(mesh.rows - 1)
            lines.append((0...samples).map { map(Double($0) / Double(samples), v) })
        }
        return lines
    }
}
