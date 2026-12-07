// アプリのアイコン（Resources/AppIcon.icns）を描き出す。
// 使い方: scripts/make-icon.sh（このファイルを直接 swift で動かしてもよい: swift scripts/make-icon.swift 出力.png 大きさ）
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "icon.png"
let size = args.count > 2 ? Int(args[2]) ?? 1024 : 1024
let s = CGFloat(size) / 1024   // 1024 を基準に描いて縮める

let cs = CGColorSpace(name: CGColorSpace.displayP3)!
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
// 上を 0 とする座標で描く
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: s, y: -s)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}
func gradient(_ colors: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
}

// ---- 下地（macOS の角丸の板） ----
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let platePath = CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: rgb(0, 0, 0, 0.45))
ctx.addPath(platePath); ctx.setFillColor(rgb(0.05, 0.06, 0.10)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(platePath); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0.10, 0.12, 0.20), rgb(0.03, 0.04, 0.08)], [0, 1]),
                       start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

// ---- 投影される壁面（台形補正された四角） ----
let tl = CGPoint(x: 250, y: 250), tr = CGPoint(x: 790, y: 205)
let br = CGPoint(x: 765, y: 640), bl = CGPoint(x: 280, y: 590)
let quad = CGMutablePath()
quad.addLines(between: [tl, tr, br, bl]); quad.closeSubpath()

// プロジェクターの光（レンズから壁面へ広がる）
let lens = CGPoint(x: 512, y: 830)
let beam = CGMutablePath()
beam.addLines(between: [lens, bl, tl, tr, br]); beam.closeSubpath()
ctx.saveGState()
ctx.addPath(beam); ctx.clip()
ctx.drawRadialGradient(gradient([rgb(0.55, 0.85, 1.0, 0.55), rgb(0.40, 0.60, 1.0, 0.10), rgb(0.4, 0.6, 1, 0)], [0, 0.6, 1]),
                       startCenter: lens, startRadius: 0, endCenter: lens, endRadius: 700, options: [])
ctx.restoreGState()

// 壁面の映像（色のグラデーション）
ctx.saveGState()
ctx.addPath(quad); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0.10, 0.85, 1.0), rgb(0.45, 0.35, 1.0), rgb(1.0, 0.30, 0.65)], [0, 0.55, 1]),
                       start: tl, end: br, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
// 位置合わせの格子
func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
    CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
}
ctx.setStrokeColor(rgb(1, 1, 1, 0.35)); ctx.setLineWidth(5)
let n = 6
for i in 1..<n {
    let t = CGFloat(i) / CGFloat(n)
    ctx.move(to: lerp(tl, tr, t)); ctx.addLine(to: lerp(bl, br, t))
    ctx.move(to: lerp(tl, bl, t)); ctx.addLine(to: lerp(tr, br, t))
}
ctx.strokePath()
// 上から下へ少し暗くして立体感を出す
ctx.drawLinearGradient(gradient([rgb(1, 1, 1, 0.18), rgb(0, 0, 0, 0.20)], [0, 1]),
                       start: CGPoint(x: 512, y: 205), end: CGPoint(x: 512, y: 640), options: [])
ctx.restoreGState()

// 輪郭
ctx.addPath(quad); ctx.setStrokeColor(rgb(1, 1, 1, 0.95)); ctx.setLineWidth(9)
ctx.setLineJoin(.round); ctx.strokePath()

// 四隅のつまみ（右上は選択中の色）
for (i, p) in [tl, tr, br, bl].enumerated() {
    let r: CGFloat = 30
    let box = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
    let path = CGPath(roundedRect: box, cornerWidth: 9, cornerHeight: 9, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 12, color: rgb(0, 0, 0, 0.5))
    ctx.addPath(path); ctx.setFillColor(i == 1 ? rgb(1.0, 0.55, 0.15) : rgb(1, 1, 1)); ctx.fillPath()
    ctx.restoreGState()
}

// レンズ
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 40, color: rgb(0.6, 0.9, 1.0, 0.9))
ctx.setFillColor(rgb(0.85, 0.97, 1.0))
ctx.fillEllipse(in: CGRect(x: lens.x - 26, y: lens.y - 26, width: 52, height: 52))
ctx.restoreGState()

ctx.restoreGState()

// ---- 書き出し ----
guard let img = ctx.makeImage() else { exit(1) }
let rep = NSBitmapImageRep(cgImage: img)
guard let data = rep.representation(using: .png, properties: [:]) else { exit(1) }
try data.write(to: URL(fileURLWithPath: outPath))
