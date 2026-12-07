import Foundation
import Testing
@testable import WallMap

/// 前の版のマスクは、すべての投影レイヤーに効く。
@Test func oldMaskAppliesToAllSurfaces() throws {
    let json = #"{"name":"マスク 1","points":[[0,0],[1,0],[0,1]]}"#
    let m = try JSONDecoder().decode(MaskShape.self, from: Data(json.utf8))
    #expect(m.allSurfaces)
    #expect(m.surfaceIDs.isEmpty)
    #expect(!m.cuts(UUID()))
}

@Test func maskTargetRoundTrips() throws {
    let s = UUID()
    var m = MaskShape(name: "穴", points: [P2(0, 0), P2(1, 0), P2(0, 1)])
    m.allSurfaces = false
    m.surfaceIDs = [s]
    let back = try JSONDecoder().decode(MaskShape.self, from: JSONEncoder().encode(m))
    #expect(back == m)
    #expect(back.cuts(s))
}

@MainActor @Test func switchingMaskToSelectedSeedsFrontSurface() {
    let model = AppModel()
    model.addSurface()
    model.addMask()
    let mask = model.project.masks.last!.id
    let front = model.project.surfaces.last!.id
    model.setMaskAppliesToAll(mask, false)
    #expect(model.project.masks.last!.surfaceIDs == [front])
    model.undo()
    #expect(model.project.masks.last!.allSurfaces)
}

@MainActor @Test func deletingSurfaceRemovesItFromMasks() {
    let model = AppModel()
    model.addSurface()
    model.addMask()
    let mask = model.project.masks.last!.id
    let back = model.project.surfaces[0].id
    model.setMaskAppliesToAll(mask, false)
    model.setMask(mask, cuts: back, true)
    #expect(model.project.masks.last!.surfaceIDs.count == 2)
    model.delete(.surface(back))
    #expect(!model.project.masks.last!.surfaceIDs.contains(back))
    // 選んでいた投影レイヤーが無くなっても、すべてに効くようにはならない
    #expect(!model.project.masks.last!.allSurfaces)
}
