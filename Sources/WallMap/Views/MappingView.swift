import MetalKit
import SwiftUI

/// 編集画面のプレビューと出力ウィンドウの両方で使う描画ビュー。マウス・キーで点を動かせる。
@MainActor
final class MappingView: MTKView, MTKViewDelegate {
    static let editorMargin: CGFloat = 28
    /// ハンドルをつかめる距離（ポイント）
    static let grabRadius = 10.0
    /// 吸い付く距離（ポイント）
    static let snapRadius = 8.0

    private let model: AppModel
    let isOutput: Bool
    /// 出力のとき、何台目のプロジェクターか（0 から）
    let projector: Int
    private var drag: DragTarget? {
        didSet { if drag != oldValue { startDrag() } }
    }
    private var lastPoint = P2.zero
    private var undoPending = false
    /// ドラッグを始めたときの点の位置と、マウスで動かした量（吸い付きの前）
    private var dragOrigin: [P2] = []
    private var dragTotal = P2.zero
    private var snapTargets = SnapTargets()

    init(model: AppModel, isOutput: Bool, projector: Int = 0) {
        self.model = model
        self.isOutput = isOutput
        self.projector = projector
        super.init(frame: .zero, device: model.renderer.device)
        colorPixelFormat = Renderer.colorFormat
        depthStencilPixelFormat = Renderer.depthStencilFormat
        preferredFramesPerSecond = 60
        framebufferOnly = true
        // sRGB として描き、ディスプレイ・プロジェクターの色に合わせて OS に変換させる
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var margin: CGFloat { isOutput ? 0 : Self.editorMargin }

    /// 編集画面に見せる範囲（キャンバス座標）。キャンバスからはみ出た点があれば広がる。
    /// ドラッグ中は動かさない（つかんでいる点が逃げないように）。
    private var viewBounds = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// 見せる範囲。出力ではそのプロジェクターが受け持つ部分、編集画面では viewBounds。
    private var shownBounds: CGRect {
        isOutput ? model.project.projectors.slice(projector, canvasWidth: model.project.canvasWidth) : viewBounds
    }

    private var canvasRectInPoints: CGRect {
        canvasRect(in: bounds.size, aspect: model.project.aspect, margin: margin, showing: shownBounds)
    }

    /// 見せる範囲を、すべての点が入る範囲へ少しずつ近づける。
    private func updateViewBounds() {
        guard !isOutput else { return }
        guard drag == nil else { return }
        let target = model.contentBounds()
        let k = 0.25
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { abs(a - b) < 0.0005 ? b : a + (b - a) * k }
        viewBounds = CGRect(
            x: mix(viewBounds.minX, target.minX), y: mix(viewBounds.minY, target.minY),
            width: mix(viewBounds.width, target.width), height: mix(viewBounds.height, target.height)
        )
    }

    // MARK: - 描画

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        updateViewBounds()
        let scale = bounds.width > 0 ? drawableSize.width / bounds.width : 1
        let shown = shownBounds
        let rect = canvasRect(in: drawableSize, aspect: model.project.aspect, margin: margin * scale,
                              showing: shown)
        // 出力では、隣のプロジェクターと重なる部分の明るさを落とす
        let blend = isOutput ? model.project.projectors.blend(projector, canvasWidth: model.project.canvasWidth) : nil
        model.renderer.draw(in: self, model: model, isOutput: isOutput, canvas: rect,
                            blend: blend.map { ($0, shown) }, pointScale: scale)
    }

    // MARK: - 座標

    private func canvasPoint(_ event: NSEvent) -> P2 {
        let p = convert(event.locationInWindow, from: nil)
        let r = canvasRectInPoints
        let yDown = bounds.height - p.y
        return P2((p.x - r.minX) / r.width, (yDown - r.minY) / r.height)
    }

    /// キャンバス上の2点の、画面上の距離（ポイント）。
    private func screenDistance(_ a: P2, _ b: P2) -> Double {
        let r = canvasRectInPoints
        return hypot((a.x - b.x) * r.width, (a.y - b.y) * r.height)
    }

    private func screenDistanceToSegment(_ p: P2, _ a: P2, _ b: P2) -> Double {
        let r = canvasRectInPoints
        let s = P2(r.width, r.height)
        return distanceToSegment(p * s, a * s, b * s)
    }

    // MARK: - マウス

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        drag = nil
        // ライブ中の誤操作を防ぐため、出力側はガイド表示中だけ操作できる
        if isOutput && !model.showGuidesOnOutput { return }

        let p = canvasPoint(event)
        lastPoint = p
        undoPending = true

        if event.clickCount == 2,
           model.insertMaskPoint(near: p, within: Self.grabRadius, distance: screenDistanceToSegment) {
            if let sel = model.selection, let i = model.selectedPoint { drag = model.handleTarget(sel, i) }
            undoPending = false
            return
        }

        if let sel = model.selection {
            let hs = model.handles(for: sel)
            let nearest = hs.indices.min { screenDistance(hs[$0], p) < screenDistance(hs[$1], p) }
            if let i = nearest, screenDistance(hs[i], p) < Self.grabRadius,
               let target = model.handleTarget(sel, i) {
                model.selectedPoint = i
                drag = target
                return
            }
        }
        if let hit = model.hitTest(p) {
            model.selection = hit
            model.selectedPoint = nil
            drag = model.moveTarget(hit)
            return
        }
        model.selection = nil
    }

    private func startDrag() {
        dragTotal = .zero
        model.snapMarker = nil
        guard let drag else {
            dragOrigin = []
            return
        }
        dragOrigin = model.dragPoints(drag)
        snapTargets = model.snapTargets(excluding: drag)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let p = canvasPoint(event)
        var d = p - lastPoint
        lastPoint = p
        // Shift を押している間は 1/10 の速さで動く（微調整）
        if event.modifierFlags.contains(.shift) { d *= 0.1 }
        if undoPending {
            model.pushUndo()
            undoPending = false
        }
        dragTotal += d

        // マウスで動かした位置から、近くの角や辺へ吸い付かせる（⌘ を押している間は吸い付かない）
        var offset = dragTotal
        model.snapMarker = nil
        if model.snapEnabled, !event.modifierFlags.contains(.command), !dragOrigin.isEmpty {
            let r = canvasRectInPoints
            let moved = dragOrigin.map { $0 + dragTotal }
            if let snap = Snapper.snap(moved, to: snapTargets, scale: P2(r.width, r.height),
                                       threshold: Self.snapRadius) {
                offset += snap.offset
                model.snapMarker = snap.marker
            }
        }
        guard let current = model.dragPoints(drag).first, let origin = dragOrigin.first else {
            model.move(drag, by: d)
            return
        }
        model.move(drag, by: origin + offset - current)
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
        model.snapMarker = nil
    }

    // MARK: - キー

    override func keyDown(with event: NSEvent) {
        if isOutput && !model.showGuidesOnOutput {
            super.keyDown(with: event)
            return
        }
        let f = event.modifierFlags
        let step = f.contains(.shift) ? 10.0 : (f.contains(.option) ? 0.1 : 1.0)
        switch event.keyCode {
        case 123: model.nudge(dx: -step, dy: 0)
        case 124: model.nudge(dx: step, dy: 0)
        case 125: model.nudge(dx: 0, dy: step)
        case 126: model.nudge(dx: 0, dy: -step)
        case 48: model.cycleHandle(backward: f.contains(.shift))
        case 51, 117: if !model.clearSelectedClip() { model.deleteSelectedMaskPoint() }
        case 53:
            if model.selectedPoint != nil { model.selectedPoint = nil } else { model.selection = nil }
        default: super.keyDown(with: event)
        }
    }
}

/// SwiftUI に MappingView を置くためのラッパー。
struct MappingCanvas: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> MappingView {
        MappingView(model: model, isOutput: false)
    }

    func updateNSView(_ nsView: MappingView, context: Context) {}
}
