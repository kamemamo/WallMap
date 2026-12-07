import Foundation
import simd
import Testing
@testable import WallMap

private let screen = P2(1920, 1080)   // キャンバス 1 = 画面 1920×1080 ポイントとして測る

@Test func snapsToNearbyCorner() throws {
    var t = SnapTargets()
    t.addPolygon([P2(0.2, 0.2), P2(0.4, 0.2), P2(0.4, 0.4), P2(0.2, 0.4)],
                 corners: [P2(0.2, 0.2), P2(0.4, 0.2), P2(0.4, 0.4), P2(0.2, 0.4)])
    let p = P2(0.4 + 3 / 1920.0, 0.2 - 2 / 1080.0)   // 右上の角から (3, -2) ポイント
    let s = try #require(Snapper.snap([p], to: t, scale: screen, threshold: 8))
    #expect(simd_distance(p + s.offset, P2(0.4, 0.2)) < 1e-12)
    #expect(s.marker == P2(0.4, 0.2))
}

@Test func cornerWinsOverCloserEdge() throws {
    var t = SnapTargets()
    t.addPolygon([P2(0.2, 0.2), P2(0.4, 0.2), P2(0.4, 0.4), P2(0.2, 0.4)], corners: [P2(0.4, 0.2)])
    // 上の辺には 1 ポイント、角には 6 ポイント
    let p = P2(0.4 - 6 / 1920.0, 0.2 + 1 / 1080.0)
    let s = try #require(Snapper.snap([p], to: t, scale: screen, threshold: 8))
    #expect(s.marker == P2(0.4, 0.2))
}

@Test func snapsOntoEdge() throws {
    var t = SnapTargets()
    t.addPolygon([P2(0.2, 0.2), P2(0.4, 0.2), P2(0.4, 0.4), P2(0.2, 0.4)], corners: [])
    let p = P2(0.3, 0.2 + 5 / 1080.0)
    let s = try #require(Snapper.snap([p], to: t, scale: screen, threshold: 8))
    #expect(abs((p + s.offset).y - 0.2) < 1e-12)
    #expect(abs((p + s.offset).x - 0.3) < 1e-12)   // 辺に沿った向きには動かさない
}

@Test func noSnapWhenFar() {
    let t = SnapTargets.canvas()
    #expect(Snapper.snap([P2(0.3, 0.3)], to: t, scale: screen, threshold: 8) == nil)
}

@Test func movingGroupSnapsByNearestPoint() throws {
    var t = SnapTargets()
    t.points = [P2(0.5, 0.5)]
    // 2点をまとめて動かす。2点目が (0.5, 0.5) の近く
    let pts = [P2(0.1, 0.1), P2(0.5 + 4 / 1920.0, 0.5)]
    let s = try #require(Snapper.snap(pts, to: t, scale: screen, threshold: 8))
    #expect(abs(s.offset.x + 4 / 1920.0) < 1e-12 && abs(s.offset.y) < 1e-12)
}
