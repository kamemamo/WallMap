import CoreGraphics
import Foundation
import simd
import Testing
@testable import WallMap

/// シェーダーと同じ式（直線の坂 → smoothstep）で、のりしろでの光量（ガンマ補正前）を求める。
private func light(_ f: Feather, at x: Double) -> Double {
    func ramp(_ x: Double, _ w: Double) -> Double { w <= 0 ? 1 : min(max(x / w, 0), 1) }
    let v = ramp(x, f.left) * ramp(1 - x, f.right)
    return v * v * (3 - 2 * v)
}

@Test func twoProjectorsSplitCanvasWithOverlap() throws {
    // 1920 幅を2台、のりしろ 240 → キャンバス 3600
    let w = ProjectorLayout.canvasWidth(projectorWidth: 1920, count: 2, overlap: 240)
    #expect(w == 3600)
    let layout = ProjectorLayout(count: 2, overlap: 240)
    #expect(layout.projectorWidth(canvasWidth: w) == 1920)
    let a = layout.slice(0, canvasWidth: w), b = layout.slice(1, canvasWidth: w)
    #expect(abs(a.minX) < 1e-12 && abs(a.width * 3600 - 1920) < 1e-9)
    #expect(abs(b.maxX - 1) < 1e-12)
    #expect(abs((a.maxX - b.minX) * 3600 - 240) < 1e-9)   // 重なりは 240px

    let fa = try #require(layout.blend(0, canvasWidth: w))
    let fb = try #require(layout.blend(1, canvasWidth: w))
    #expect(fa.left == 0 && fb.right == 0)                  // 外側の縁は落とさない
    #expect(abs(fa.right - 240.0 / 1920) < 1e-12)

    // 重なりのどこでも、2台の光量を足すと 1 になる（つなぎ目が明るくも暗くもならない）
    for k in 0...20 {
        let x = Double(b.minX) + Double(a.maxX - b.minX) * Double(k) / 20     // キャンバス座標
        let la = light(fa, at: (x - Double(a.minX)) / Double(a.width))
        let lb = light(fb, at: (x - Double(b.minX)) / Double(b.width))
        #expect(abs(la + lb - 1) < 1e-9)
    }
}

@Test func singleProjectorIsWholeCanvas() {
    let layout = ProjectorLayout()
    #expect(layout.slice(0, canvasWidth: 1920) == CGRect(x: 0, y: 0, width: 1, height: 1))
    #expect(layout.blend(0, canvasWidth: 1920) == nil)
}

@Test func threeProjectorsMiddleBlendsBothSides() throws {
    let w = ProjectorLayout.canvasWidth(projectorWidth: 1280, count: 3, overlap: 160)
    let layout = ProjectorLayout(count: 3, overlap: 160)
    let mid = try #require(layout.blend(1, canvasWidth: w))
    #expect(mid.left > 0 && mid.right > 0)
    #expect(abs(layout.slice(2, canvasWidth: w).maxX - 1) < 1e-12)
}

@MainActor @Test func applyProjectorsKeepsPixelPositions() {
    let model = AppModel()
    let before = model.project.surfaces[0].corners.map { $0 * P2(1920, 1080) }
    model.applyProjectors(count: 2, projectorWidth: 1920, projectorHeight: 1080, overlap: 240)
    #expect(model.project.canvasWidth == 3600)
    #expect(model.project.projectors.count == 2)
    let after = model.project.surfaces[0].corners.map { $0 * P2(3600, 1080) }
    for (p, q) in zip(before, after) { #expect(simd_distance(p, q) < 1e-6) }
    model.undo()
    #expect(model.project.canvasWidth == 1920 && model.project.projectors.count == 1)
}

@Test func projectorLayoutRoundTrips() throws {
    var p = Project.sample
    p.projectors = ProjectorLayout(count: 2, overlap: 200, gamma: 2.0)
    let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    #expect(back.projectors == p.projectors)
}
