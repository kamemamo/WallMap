import Foundation
import Testing
@testable import WallMap

/// Webカメラ・Syphon の選び先が保存して読み直しても残る。
@Test func liveClipRoundTrips() throws {
    var clip = Clip(source: .syphon)
    clip.liveID = "VJApp\u{1F}Main"
    clip.liveName = "VJApp – Main"
    clip.fit = .cover
    let data = try JSONEncoder().encode(clip)
    let back = try JSONDecoder().decode(Clip.self, from: data)
    #expect(back == clip)
    #expect(back.source.isLive)
    #expect(back.source.usesTexture)
}

/// 前の版で保存したマス（liveID なし）もそのまま読める。
@Test func oldClipDecodesWithoutLiveFields() throws {
    let json = #"{"id":"6B1F2D3E-0000-4000-8000-000000000001","source":"testPattern"}"#
    let clip = try JSONDecoder().decode(Clip.self, from: Data(json.utf8))
    #expect(clip.source == .testPattern)
    #expect(clip.liveID == nil)
    #expect(!clip.source.usesTexture)
}

/// つながっていない入力は、保存しておいた名前で表示する。
@MainActor @Test func disconnectedLiveClipShowsSavedName() {
    let model = AppModel()
    var clip = Clip(source: .camera)
    clip.liveID = "no-such-camera"
    clip.liveName = "外付けカメラ"
    #expect(model.title(of: clip) == "外付けカメラ（未接続）")
    clip.liveID = nil
    #expect(model.title(of: clip) == "（Webカメラ：未選択）")
}
