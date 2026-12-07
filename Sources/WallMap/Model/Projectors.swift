import CoreGraphics
import Foundation

/// 横に並べたプロジェクター。2台以上のときはキャンバスを左から順に分けて映し、
/// 隣どうしが重なる部分（のりしろ）の明るさをなだらかに落として、つなぎ目を目立たなくする。
struct ProjectorLayout: Codable, Equatable {
    /// 台数（1〜4）
    var count = 1
    /// 隣のプロジェクターと重なる幅（キャンバスのピクセル）
    var overlap = 0
    /// プロジェクターのガンマ。重なり部分の明るさを揃えるための補正に使う
    var gamma = 2.2

    static let maxCount = 4

    enum CodingKeys: String, CodingKey { case count, overlap, gamma }

    var isSplit: Bool { count > 1 }

    /// 1台が映す幅（キャンバスのピクセル）。
    func projectorWidth(canvasWidth: Int) -> Double {
        guard count > 1 else { return Double(canvasWidth) }
        return (Double(canvasWidth) + Double(count - 1) * Double(overlap)) / Double(count)
    }

    /// 1台の解像度・台数・のりしろから、キャンバスの幅を決める。
    static func canvasWidth(projectorWidth: Int, count: Int, overlap: Int) -> Int {
        max(1, count * projectorWidth - max(0, count - 1) * overlap)
    }

    /// i 台目が映すキャンバスの範囲（キャンバス座標 0〜1）。
    func slice(_ i: Int, canvasWidth: Int) -> CGRect {
        guard count > 1, canvasWidth > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let pw = projectorWidth(canvasWidth: canvasWidth)
        let x = Double(i) * (pw - Double(overlap))
        return CGRect(x: x / Double(canvasWidth), y: 0, width: pw / Double(canvasWidth), height: 1)
    }

    /// i 台目の、のりしろで明るさを落とす幅（その台の画面の幅を 1 とした割合）。
    func blend(_ i: Int, canvasWidth: Int) -> Feather? {
        guard count > 1, overlap > 0 else { return nil }
        let w = min(0.5, Double(overlap) / projectorWidth(canvasWidth: canvasWidth))
        return Feather(left: i > 0 ? w : 0, right: i < count - 1 ? w : 0, top: 0, bottom: 0, gamma: gamma)
    }
}

extension ProjectorLayout {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = min(max(try c.value(.count, default: 1), 1), Self.maxCount)
        overlap = max(0, try c.value(.overlap, default: 0))
        gamma = try c.value(.gamma, default: 2.2)
    }
}
