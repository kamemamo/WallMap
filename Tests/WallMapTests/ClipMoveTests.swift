import Foundation
import Testing
@testable import WallMap

/// 投影レイヤー2つ、1つ目の 0 列目にテストパターン・1 列目に単色が入ったモデル。
@MainActor private func makeModel() -> (AppModel, UUID, UUID) {
    let model = AppModel()
    model.addSurface()
    let a = model.project.surfaces[0].id
    let b = model.project.surfaces[1].id
    for s in model.project.surfaces { for c in 0..<model.project.columnCount { model.setClip(nil, surfaceID: s.id, column: c) } }
    model.setClip(Clip(source: .testPattern), surfaceID: a, column: 0)
    model.setClip(Clip(source: .solidColor), surfaceID: a, column: 1)
    return (model, a, b)
}

@MainActor @Test func moveClipToEmptyCell() {
    let (model, a, b) = makeModel()
    model.moveClip(from: (a, 0), to: (b, 2), copy: false)
    #expect(model.surface(a)?.clip(at: 0) == nil)
    #expect(model.surface(b)?.clip(at: 2)?.source == .testPattern)
    #expect(model.selection == .clip(b, 2))
}

@MainActor @Test func moveClipOntoFilledCellSwaps() {
    let (model, a, _) = makeModel()
    model.moveClip(from: (a, 0), to: (a, 1), copy: false)
    #expect(model.surface(a)?.clip(at: 0)?.source == .solidColor)
    #expect(model.surface(a)?.clip(at: 1)?.source == .testPattern)
}

@MainActor @Test func copyClipKeepsOriginal() {
    let (model, a, b) = makeModel()
    model.moveClip(from: (a, 0), to: (b, 0), copy: true)
    let original = model.surface(a)?.clip(at: 0)
    let copied = model.surface(b)?.clip(at: 0)
    #expect(original?.source == .testPattern)
    #expect(copied?.source == .testPattern)
    #expect(original?.id != copied?.id)
}

@MainActor @Test func moveClipUndoesInOneStep() {
    let (model, a, b) = makeModel()
    let before = model.project
    model.moveClip(from: (a, 0), to: (b, 1), copy: false)
    model.undo()
    #expect(model.project == before)
}

/// 映っているマスを同じ行で動かしても、映っているものは変わらない。
@MainActor @Test func playingClipFollowsWithinLayer() {
    let (model, a, _) = makeModel()
    model.trigger(a, column: 0)
    model.moveClip(from: (a, 0), to: (a, 3), copy: false)
    #expect(model.playback[a]?.column == 3)
}

/// 映っているマスを別の行へ移したら、元の行は消える。
@MainActor @Test func playingClipMovedToOtherLayerStopsSource() {
    let (model, a, b) = makeModel()
    model.trigger(a, column: 0)
    model.moveClip(from: (a, 0), to: (b, 0), copy: false)
    #expect(model.playback[a]?.column == nil)
}

@Test func dragPayloadRoundTrips() {
    let p = ClipDragPayload(surfaceID: UUID(), column: 5)
    #expect(ClipDragPayload(string: p.string) == p)
    #expect(ClipDragPayload(string: UUID().uuidString) == nil)
    #expect(ClipDragPayload(string: "wallmap-clip:nope:1") == nil)
}

/// 選んでいるマスを Delete で空にする（取り消しで戻る）。マス以外を選んでいるときは何もしない。
@MainActor @Test func clearSelectedClipEmptiesCell() {
    let (model, a, _) = makeModel()
    model.selection = .clip(a, 1)
    #expect(model.clearSelectedClip())
    #expect(model.surface(a)?.clip(at: 1) == nil)
    model.undo()
    #expect(model.surface(a)?.clip(at: 1)?.source == .solidColor)

    model.selection = .clip(a, 3)            // 空のマス
    #expect(!model.clearSelectedClip())
    model.selection = .surface(a)            // 投影レイヤーは消さない
    #expect(!model.clearSelectedClip())
    #expect(model.surface(a) != nil)
}

/// 左の一覧で選んだ投影レイヤー・マスクを Delete で消す（取り消しで戻る）。マスを選んでいるときは消さない。
@MainActor @Test func deleteSelectedLayerRemovesSurfaceOrMask() {
    let (model, a, b) = makeModel()
    model.addMask()
    let mask = model.project.masks.last!.id

    model.selection = .surface(b)
    #expect(model.deleteSelectedLayer())
    #expect(model.surface(b) == nil)
    #expect(model.selection == nil)
    model.undo()
    #expect(model.surface(b) != nil)

    model.selection = .mask(mask)
    #expect(model.deleteSelectedLayer())
    #expect(!model.project.masks.contains { $0.id == mask })

    model.selection = .clip(a, 0)            // マスは別の扱い（空にする）なので、ここでは消さない
    #expect(!model.deleteSelectedLayer())
    #expect(model.surface(a) != nil)
}
