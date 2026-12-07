import MetalKit
import QuartzCore

enum RendererError: LocalizedError {
    case noDevice
    case setupFailed(String)

    var errorDescription: String? {
        switch self {
        case .noDevice: "Metal が使える GPU が見つかりません"
        case .setupFailed(let s): "描画の準備に失敗しました: \(s)"
        }
    }
}

/// 編集画面と出力ウィンドウで共有する描画器。
@MainActor
final class Renderer {
    static let colorFormat: MTLPixelFormat = .bgra8Unorm
    static let depthStencilFormat: MTLPixelFormat = .depth32Float_stencil8

    let device: MTLDevice
    let media: MediaLibrary
    /// Webカメラ・Syphon
    let live: LiveInputs
    private let queue: MTLCommandQueue
    private let surfacePipeline: MTLRenderPipelineState
    private let featherPipeline: MTLRenderPipelineState
    private let overlayPipeline: MTLRenderPipelineState
    private let stencilPipeline: MTLRenderPipelineState
    private let dsOff: MTLDepthStencilState
    private let dsInvert: MTLDepthStencilState
    private let dsInside: MTLDepthStencilState
    private let dsOutside: MTLDepthStencilState
    private let dsReset: MTLDepthStencilState
    // 投影レイヤーごとのマスク（ステンシルの 0 ビット目で内外を求め、7 ビット目に「隠す所」をためる）
    private let dsParity: MTLDepthStencilState
    private let dsMarkHidden: MTLDepthStencilState
    private let dsClearParity: MTLDepthStencilState
    private let dsVisible: MTLDepthStencilState
    /// いま描いている投影レイヤーに使うステンシルの状態（切り抜くマスクが無ければ dsOff）
    private var surfaceDS: MTLDepthStencilState
    private let dummyTexture: MTLTexture
    private let startTime = CACurrentMediaTime()

    /// 面の分割結果のキャッシュ（面が変わらなければ再計算しない）。
    private var meshCache: [UUID: (surface: Surface, mesh: SurfaceMesh)] = [:]

    private struct SurfaceUniforms {
        var color: SIMD4<Float>
        var params: SIMD4<Float>
        var crop: SIMD4<Float>
        var fit: SIMD4<Float>
    }

    private struct FeatherUniforms {
        var feather: SIMD4<Float>
        var params: SIMD4<Float>
    }

    /// 1回の描画で面に重ねる素材。
    struct ClipPass {
        var clip: Clip
        var alpha: Double
    }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw RendererError.noDevice
        }
        self.device = device
        self.queue = queue
        media = MediaLibrary(device: device)
        live = LiveInputs(device: device)

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: Shaders.source, options: nil)
        } catch {
            throw RendererError.setupFailed("シェーダー: \(error.localizedDescription)")
        }

        func pipeline(_ vertex: String, _ fragment: String, writeColor: Bool,
                      multiply: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            let ca = d.colorAttachments[0]!
            ca.pixelFormat = Renderer.colorFormat
            if multiply {
                // すでに描いた色に、シェーダーの出力を掛ける
                ca.isBlendingEnabled = true
                ca.sourceRGBBlendFactor = .zero
                ca.destinationRGBBlendFactor = .sourceColor
                ca.sourceAlphaBlendFactor = .zero
                ca.destinationAlphaBlendFactor = .sourceAlpha
            } else if writeColor {
                ca.isBlendingEnabled = true
                ca.sourceRGBBlendFactor = .one
                ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
                ca.sourceAlphaBlendFactor = .one
                ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            } else {
                ca.writeMask = []
            }
            d.depthAttachmentPixelFormat = Renderer.depthStencilFormat
            d.stencilAttachmentPixelFormat = Renderer.depthStencilFormat
            return try device.makeRenderPipelineState(descriptor: d)
        }

        do {
            surfacePipeline = try pipeline("surface_vertex", "surface_fragment", writeColor: true)
            featherPipeline = try pipeline("surface_vertex", "feather_fragment", writeColor: true, multiply: true)
            overlayPipeline = try pipeline("overlay_vertex", "overlay_fragment", writeColor: true)
            stencilPipeline = try pipeline("overlay_vertex", "overlay_fragment", writeColor: false)
        } catch {
            throw RendererError.setupFailed(error.localizedDescription)
        }

        func depthStencil(_ compare: MTLCompareFunction?, _ pass: MTLStencilOperation = .keep,
                          read: UInt32 = 0xFF, write: UInt32 = 0xFF) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = .always
            d.isDepthWriteEnabled = false
            if let compare {
                let s = MTLStencilDescriptor()
                s.stencilCompareFunction = compare
                s.stencilFailureOperation = .keep
                s.depthFailureOperation = .keep
                s.depthStencilPassOperation = pass
                s.readMask = read
                s.writeMask = write
                d.frontFaceStencil = s
                d.backFaceStencil = s
            }
            return device.makeDepthStencilState(descriptor: d)!
        }
        dsOff = depthStencil(nil)
        dsInvert = depthStencil(.always, .invert)   // 三角形ファンで奇数回塗られた所が内側
        dsInside = depthStencil(.notEqual)          // 参照値 0 と異なる = 内側
        dsOutside = depthStencil(.equal)            // 参照値 0 と同じ = 外側
        dsReset = depthStencil(.always, .zero)
        dsParity = depthStencil(.always, .invert, write: 0x01)
        // 参照値の 0 ビット目と同じ所（内側 / 外側）に、7 ビット目を立てる
        dsMarkHidden = depthStencil(.equal, .replace, read: 0x01, write: 0x80)
        dsClearParity = depthStencil(.always, .zero, write: 0x01)
        // 7 ビット目が立っていない所だけ描く
        dsVisible = depthStencil(.equal, read: 0x80)
        surfaceDS = dsOff

        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        td.usage = .shaderRead
        guard let dummy = device.makeTexture(descriptor: td) else {
            throw RendererError.setupFailed("テクスチャ")
        }
        dummyTexture = dummy
    }

    // MARK: - 描画

    /// - Parameters:
    ///   - rect: 描画先の中でのキャンバスの位置（ピクセル）。編集画面ではキャンバスの外も見えるよう小さくなる。
    ///   - blend: プロジェクターどうしの重なりで明るさを落とす幅と、そのプロジェクターが映す範囲（キャンバス座標）。
    ///   - pointScale: 1ポイントあたりのピクセル数。
    func draw(in view: MTKView, model: AppModel, isOutput: Bool, canvas rect: CGRect,
              blend: (Feather, CGRect)? = nil, pointScale: CGFloat) {
        guard let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cb = queue.makeCommandBuffer() else { return }

        let bg: Double = isOutput ? 0 : 0.11
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: bg, green: bg, blue: bg + 0.01, alpha: 1)
        rpd.colorAttachments[0].loadAction = .clear
        rpd.stencilAttachment.clearStencil = 0
        rpd.stencilAttachment.loadAction = .clear
        rpd.depthAttachment.loadAction = .clear

        guard let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }

        let project = model.project
        let size = view.drawableSize
        enc.setViewport(MTLViewport(originX: 0, originY: 0, width: size.width, height: size.height, znear: 0, zfar: 1))
        // キャンバス座標 → 描画先全体（0〜1）
        var viewTransform = SIMD4<Float>(
            Float(rect.width / size.width), Float(rect.height / size.height),
            Float(rect.minX / size.width), Float(rect.minY / size.height)
        )
        enc.setVertexBytes(&viewTransform, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        // 素材とマスクはキャンバスの中だけに描く（外は出力されないので）
        let fullScissor = MTLScissorRect(x: 0, y: 0, width: Int(size.width), height: Int(size.height))
        let x0 = max(0, min(Int(rect.minX.rounded()), Int(size.width)))
        let y0 = max(0, min(Int(rect.minY.rounded()), Int(size.height)))
        let x1 = max(x0, min(Int(rect.maxX.rounded()), Int(size.width)))
        let y1 = max(y0, min(Int(rect.maxY.rounded()), Int(size.height)))
        enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: max(x1 - x0, 1), height: max(y1 - y0, 1)))

        let now = CACurrentMediaTime()
        let time = Float(now - startTime)

        // 投影レイヤーごとに、いま映す素材とフェードの具合を決める
        var passesBySurface: [UUID: [ClipPass]] = [:]
        var activeMedia = Set<UUID>()
        for surface in project.surfaces {
            let passes = Self.passes(for: surface, playback: model.playback[surface.id], now: now)
            for p in passes where p.clip.source == .media {
                if let id = p.clip.mediaID { activeMedia.insert(id) }
            }
            passesBySurface[surface.id] = passes
        }
        media.sync(project.media, playing: model.isPlaying, active: activeMedia)
        live.sync(clips: project.surfaces.flatMap { $0.clips.compactMap { $0 } })

        // 編集画面ではキャンバス部分を黒にする
        if !isOutput {
            var bgQuad = OverlayBuilder(pixelSize: rect.size)
            bgQuad.quad(P2(0, 0), P2(1, 0), P2(1, 1), P2(0, 1), SIMD4(0, 0, 0, 1))
            drawOverlay(bgQuad.vertices, enc: enc, pipeline: overlayPipeline, depthStencil: dsOff)
        }

        // 投影レイヤー（配列の後ろほど上に重なる）
        var meshes: [UUID: SurfaceMesh] = [:]
        let showEmptyPattern = !isOutput || model.showGuidesOnOutput
        for surface in project.surfaces {
            let mesh = cachedMesh(for: surface)
            meshes[surface.id] = mesh
            guard surface.visible, let geometry = buffers(for: mesh) else { continue }
            // この投影レイヤーだけを切り抜くマスク
            let cutters = project.masks.filter { $0.visible && $0.points.count >= 3 && $0.cuts(surface.id) }
            if cutters.isEmpty {
                surfaceDS = dsOff
            } else {
                markHidden(by: cutters, enc: enc)
                surfaceDS = dsVisible
                enc.setStencilReferenceValue(0)
            }
            defer {
                if !cutters.isEmpty { clearStencil(enc: enc) }
                surfaceDS = dsOff
            }
            let passes = passesBySurface[surface.id] ?? []
            if model.showTestPattern {
                drawPattern(surface, geometry: geometry, kind: 0, enc: enc, time: time)
            } else if passes.isEmpty {
                // 何も映していない面は、合わせやすいよう暗いテストパターンを出す（本番の出力では出さない）
                if showEmptyPattern { drawPattern(surface, geometry: geometry, kind: 3, enc: enc, time: time) }
            } else {
                let sa = surface.contentAspect(canvasWidth: project.canvasWidth, canvasHeight: project.canvasHeight)
                for pass in passes {
                    drawClip(pass, surface: surface, surfaceAspect: sa, geometry: geometry, enc: enc,
                             project: project, time: time)
                }
            }
            drawFeather(surface, geometry: geometry, enc: enc)
        }

        // すべての投影レイヤーに効くマスク（黒で重ねる）
        for mask in project.masks where mask.visible && mask.points.count >= 3 && mask.allSurfaces {
            drawMask(mask, enc: enc)
        }

        // プロジェクターどうしの重なり（のりしろ）をなだらかに暗くする
        if let (feather, slice) = blend {
            drawProjectorBlend(feather, slice: slice, enc: enc)
        }

        // ガイド（キャンバスの外にはみ出た点も見えるように描く）
        enc.setScissorRect(fullScissor)
        if !isOutput || model.showGuidesOnOutput {
            let overlay = buildGuides(model: model, meshes: meshes, pixelSize: rect.size,
                                      pointScale: pointScale, isOutput: isOutput)
            drawOverlay(overlay, enc: enc, pipeline: overlayPipeline, depthStencil: dsOff)
        }

        enc.endEncoding()
        cb.present(drawable)
        cb.commit()

        // 削除された面のキャッシュを捨てる
        if meshCache.count > project.surfaces.count {
            let ids = Set(project.surfaces.map(\.id))
            meshCache = meshCache.filter { ids.contains($0.key) }
        }
    }

    func cachedMesh(for surface: Surface) -> SurfaceMesh {
        if let c = meshCache[surface.id], c.surface == surface { return c.mesh }
        let mesh = surface.tessellate()
        meshCache[surface.id] = (surface, mesh)
        return mesh
    }

    /// 投影レイヤーの素材と、切り替え中ならフェードアウトしていく前の素材。
    nonisolated static func passes(for layer: Surface, playback: LayerPlayback?, now: Double) -> [ClipPass] {
        guard layer.visible, let playback else { return [] }
        let t = layer.fade <= 0 ? 1 : min(max((now - playback.start) / layer.fade, 0), 1)
        let current = playback.column.flatMap { layer.clip(at: $0) }
        let previous = t < 1 ? playback.previous.flatMap { layer.clip(at: $0) } : nil
        var out: [ClipPass] = []
        if let previous {
            // 新しい素材の下で消えていく。明るさの落ち込みが少ないよう 1 - t² で下げる
            out.append(ClipPass(clip: previous, alpha: current == nil ? 1 - t : 1 - t * t))
        }
        if let current { out.append(ClipPass(clip: current, alpha: t)) }
        return out.map { ClipPass(clip: $0.clip, alpha: $0.alpha * layer.opacity) }
    }

    private struct GeometryBuffers {
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let count: Int
    }

    private func buffers(for mesh: SurfaceMesh) -> GeometryBuffers? {
        guard !mesh.indices.isEmpty,
              let vb = device.makeBuffer(bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Float>.stride),
              let ib = device.makeBuffer(bytes: mesh.indices, length: mesh.indices.count * MemoryLayout<UInt32>.stride)
        else { return nil }
        return GeometryBuffers(vertices: vb, indices: ib, count: mesh.indices.count)
    }

    private func drawGeometry(_ g: GeometryBuffers, enc: MTLRenderCommandEncoder) {
        enc.setVertexBuffer(g.vertices, offset: 0, index: 0)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32,
                                  indexBuffer: g.indices, indexBufferOffset: 0)
    }

    private func drawPattern(_ s: Surface, geometry: GeometryBuffers, kind: Float,
                             enc: MTLRenderCommandEncoder, time: Float) {
        var u = SurfaceUniforms(color: s.color.simd, params: SIMD4(1, kind, time, 0),
                                crop: SIMD4(0, 0, 1, 1), fit: SIMD4(1, 1, 0, 0))
        enc.setRenderPipelineState(surfacePipeline)
        enc.setDepthStencilState(surfaceDS)
        enc.setFragmentBytes(&u, length: MemoryLayout<SurfaceUniforms>.stride, index: 0)
        enc.setFragmentTexture(dummyTexture, index: 0)
        drawGeometry(geometry, enc: enc)
    }

    private func drawClip(_ pass: ClipPass, surface: Surface, surfaceAspect sa: Double, geometry: GeometryBuffers,
                          enc: MTLRenderCommandEncoder, project: Project, time: Float) {
        let clip = pass.clip
        guard pass.alpha > 0.001 else { return }
        var tex: MTLTexture?
        var fit = SIMD4<Float>(1, 1, 0, 0)
        if clip.source.usesTexture {
            let ma: Double
            if clip.source.isLive {
                tex = live.texture(kind: clip.source, id: clip.liveID)
                ma = tex.map { Double($0.width) / Double(max($0.height, 1)) } ?? sa
            } else {
                tex = media.texture(for: clip.mediaID)
                ma = project.mediaItem(clip.mediaID)?.aspect ?? media.textureAspect(for: clip.mediaID) ?? sa
            }
            let cropAspect = ma * clip.crop.w / max(clip.crop.h, 1e-6)
            let k = clip.fit.scale(mediaAspect: cropAspect, surfaceAspect: sa)
            fit = SIMD4(Float(k.x), Float(k.y), clip.fit == .contain ? 1 : 0, 0)
        }
        var u = SurfaceUniforms(
            color: clip.color.simd,
            params: SIMD4(Float(pass.alpha), clip.source.shaderValue, time, tex == nil ? 0 : 1),
            crop: SIMD4(Float(clip.crop.x), Float(clip.crop.y), Float(clip.crop.w), Float(clip.crop.h)),
            fit: fit
        )
        enc.setRenderPipelineState(surfacePipeline)
        enc.setDepthStencilState(surfaceDS)
        enc.setFragmentBytes(&u, length: MemoryLayout<SurfaceUniforms>.stride, index: 0)
        enc.setFragmentTexture(tex ?? dummyTexture, index: 0)
        drawGeometry(geometry, enc: enc)
    }

    /// プロジェクターが映す範囲全体に、のりしろの明るさの落とし方を掛ける。
    private func drawProjectorBlend(_ f: Feather, slice r: CGRect, enc: MTLRenderCommandEncoder) {
        // 位置 (x, y), uv, 範囲の中での位置 (0〜1) の順。三角形2つの帯
        let x0 = Float(r.minX), x1 = Float(r.maxX), y0 = Float(r.minY), y1 = Float(r.maxY)
        var v: [Float] = [
            x0, y0, 0, 0, 0, 0,
            x1, y0, 1, 0, 1, 0,
            x0, y1, 0, 1, 0, 1,
            x1, y1, 1, 1, 1, 1,
        ]
        var u = FeatherUniforms(feather: f.simd, params: SIMD4(Float(f.gamma), 0, 0, 0))
        enc.setRenderPipelineState(featherPipeline)
        enc.setDepthStencilState(dsOff)
        enc.setVertexBytes(&v, length: v.count * MemoryLayout<Float>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<FeatherUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func drawFeather(_ s: Surface, geometry: GeometryBuffers, enc: MTLRenderCommandEncoder) {
        let f = s.feather
        guard f.left > 0 || f.right > 0 || f.top > 0 || f.bottom > 0 else { return }
        var u = FeatherUniforms(feather: f.simd, params: SIMD4(Float(f.gamma), 0, 0, 0))
        enc.setRenderPipelineState(featherPipeline)
        enc.setDepthStencilState(surfaceDS)
        enc.setFragmentBytes(&u, length: MemoryLayout<FeatherUniforms>.stride, index: 0)
        drawGeometry(geometry, enc: enc)
    }

    private static func fan(_ mask: MaskShape) -> [Float] {
        var fan = OverlayBuilder(pixelSize: CGSize(width: 1, height: 1))
        let p0 = mask.points[0]
        for i in 1..<(mask.points.count - 1) {
            fan.tri(p0, mask.points[i], mask.points[i + 1], SIMD4(0, 0, 0, 1))
        }
        return fan.vertices
    }

    private static let fullQuad: [Float] = {
        var full = OverlayBuilder(pixelSize: CGSize(width: 1, height: 1))
        full.quad(P2(-1, -1), P2(2, -1), P2(2, 2), P2(-1, 2), SIMD4(0, 0, 0, 1))
        return full.vertices
    }()

    /// 投影レイヤーを切り抜くマスクの「隠す所」をステンシルの 7 ビット目にためる。
    /// 普通のマスクは内側、反転したマスクは外側を隠す。
    private func markHidden(by masks: [MaskShape], enc: MTLRenderCommandEncoder) {
        for mask in masks {
            enc.setStencilReferenceValue(0)
            drawOverlay(Self.fan(mask), enc: enc, pipeline: stencilPipeline, depthStencil: dsParity)
            // 0 ビット目が 1 = 内側。反転なら 0（外側）の所に印を付ける
            enc.setStencilReferenceValue(mask.inverted ? 0x80 : 0x81)
            drawOverlay(Self.fullQuad, enc: enc, pipeline: stencilPipeline, depthStencil: dsMarkHidden)
            drawOverlay(Self.fullQuad, enc: enc, pipeline: stencilPipeline, depthStencil: dsClearParity)
        }
    }

    private func clearStencil(enc: MTLRenderCommandEncoder) {
        enc.setStencilReferenceValue(0)
        drawOverlay(Self.fullQuad, enc: enc, pipeline: stencilPipeline, depthStencil: dsReset)
    }

    /// ステンシルで多角形（凹形も可）を塗る。
    private func drawMask(_ mask: MaskShape, enc: MTLRenderCommandEncoder) {
        var fan = OverlayBuilder(pixelSize: CGSize(width: 1, height: 1))
        let p0 = mask.points[0]
        for i in 1..<(mask.points.count - 1) {
            fan.tri(p0, mask.points[i], mask.points[i + 1], SIMD4(0, 0, 0, 1))
        }
        var full = OverlayBuilder(pixelSize: CGSize(width: 1, height: 1))
        full.quad(P2(-1, -1), P2(2, -1), P2(2, 2), P2(-1, 2), SIMD4(0, 0, 0, 1))

        enc.setStencilReferenceValue(0)
        drawOverlay(fan.vertices, enc: enc, pipeline: stencilPipeline, depthStencil: dsInvert)
        drawOverlay(full.vertices, enc: enc, pipeline: overlayPipeline,
                    depthStencil: mask.inverted ? dsOutside : dsInside)
        drawOverlay(full.vertices, enc: enc, pipeline: stencilPipeline, depthStencil: dsReset)
    }

    private func drawOverlay(_ vertices: [Float], enc: MTLRenderCommandEncoder,
                             pipeline: MTLRenderPipelineState, depthStencil: MTLDepthStencilState) {
        guard !vertices.isEmpty,
              let vb = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<Float>.stride)
        else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthStencil)
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count / OverlayBuilder.floatsPerVertex)
    }

    // MARK: - ガイド

    private func buildGuides(model: AppModel, meshes: [UUID: SurfaceMesh], pixelSize: CGSize,
                             pointScale: CGFloat, isOutput: Bool) -> [Float] {
        var b = OverlayBuilder(pixelSize: pixelSize)
        let px = Double(pointScale)
        let project = model.project

        let meshColor = SIMD4<Float>(1.0, 0.85, 0.2, 0.7)
        let maskColor = SIMD4<Float>(1.0, 0.3, 0.45, 0.9)

        if !isOutput {
            b.polyline([P2(0, 0), P2(1, 0), P2(1, 1), P2(0, 1)], closed: true, width: 1 * px,
                       color: SIMD4(1, 1, 1, 0.15))
            // プロジェクターの受け持ち範囲と、重なり（のりしろ）
            let layout = project.projectors
            if layout.isSplit {
                let slices = (0..<layout.count).map { layout.slice($0, canvasWidth: project.canvasWidth) }
                for (i, r) in slices.enumerated() {
                    if i > 0 {
                        let ov = P2(Double(slices[i - 1].maxX), Double(r.minX))
                        b.quad(P2(ov.y, 0), P2(ov.x, 0), P2(ov.x, 1), P2(ov.y, 1), SIMD4(1, 0.8, 0.2, 0.12))
                    }
                    let x0 = Double(r.minX), x1 = Double(r.maxX)
                    b.polyline([P2(x0, 0), P2(x1, 0), P2(x1, 1), P2(x0, 1)], closed: true, width: 1 * px,
                               color: SIMD4(1, 0.8, 0.2, 0.55))
                }
            }
        }

        for s in project.surfaces {
            guard let mesh = meshes[s.id] else { continue }
            let selected = model.highlightedSurfaceID == s.id
            if !selected && !s.visible { continue }
            // 投影レイヤーごとの「ガイドの色」で描く。選んでいないものは薄く
            var color = s.color.simd
            color.w = selected ? 1 : 0.45
            b.polyline(mesh.outline, closed: true, width: (selected ? 2.5 : 1) * px, color: color)
            if selected && model.editMode == .mesh {
                for line in s.meshLines() {
                    b.polyline(line, closed: false, width: 1 * px, color: meshColor)
                }
            }
        }
        for m in project.masks where m.points.count >= 2 {
            let selected = model.selection == .mask(m.id)
            if !selected && !m.visible { continue }
            b.polyline(m.points, closed: true, width: (selected ? 2 : 1) * px,
                       color: selected ? maskColor : maskColor * SIMD4(1, 1, 1, 0.5))
        }

        // 吸い付いている場所の印
        if let m = model.snapMarker {
            let w = Double(pixelSize.width), h = Double(pixelSize.height)
            let r = P2(9 * px / w, 9 * px / h)
            let color = SIMD4<Float>(1.0, 0.25, 0.85, 1)
            b.line(m - P2(r.x, 0), m + P2(r.x, 0), width: 1.5 * px, color: color)
            b.line(m - P2(0, r.y), m + P2(0, r.y), width: 1.5 * px, color: color)
            b.polyline((0..<16).map { k in
                let a = Double(k) / 16 * 2 * .pi
                return m + P2(cos(a) * r.x * 0.7, sin(a) * r.y * 0.7)
            }, closed: true, width: 1.5 * px, color: color)
        }

        // 選択中の項目のハンドル
        if let sel = model.selection {
            let handles = model.handles(for: sel)
            for (i, h) in handles.enumerated() {
                let active = model.selectedPoint == i
                b.handle(h, size: (active ? 12 : 9) * px,
                         fill: active ? SIMD4(1, 0.55, 0.1, 1) : SIMD4(1, 1, 1, 1),
                         border: SIMD4(0, 0, 0, 1), borderWidth: 1.5 * px)
            }
        }
        return b.vertices
    }
}

/// ガイド線やハンドルの三角形を作る。座標はキャンバス座標、太さはピクセル。
struct OverlayBuilder {
    static let floatsPerVertex = 8

    let pixelSize: CGSize
    var vertices: [Float] = []

    init(pixelSize: CGSize) {
        self.pixelSize = CGSize(width: max(pixelSize.width, 1), height: max(pixelSize.height, 1))
    }

    private var scale: P2 { P2(Double(pixelSize.width), Double(pixelSize.height)) }

    mutating func vertex(_ p: P2, _ c: SIMD4<Float>) {
        vertices += [Float(p.x), Float(p.y), 0, 1, c.x, c.y, c.z, c.w]
    }

    mutating func tri(_ a: P2, _ b: P2, _ c: P2, _ color: SIMD4<Float>) {
        vertex(a, color); vertex(b, color); vertex(c, color)
    }

    mutating func quad(_ a: P2, _ b: P2, _ c: P2, _ d: P2, _ color: SIMD4<Float>) {
        tri(a, b, c, color)
        tri(a, c, d, color)
    }

    mutating func line(_ p: P2, _ q: P2, width: Double, color: SIMD4<Float>) {
        let s = scale
        let pp = p * s, qq = q * s
        let dir = qq - pp
        let len = simd_length(dir)
        guard len > 1e-6 else { return }
        let n = P2(-dir.y, dir.x) / len * (width / 2)
        // 継ぎ目が欠けないよう少しだけ延ばす
        let ext = dir / len * (width / 2)
        let a = (pp - ext + n) / s, b = (qq + ext + n) / s
        let c = (qq + ext - n) / s, d = (pp - ext - n) / s
        quad(a, b, c, d, color)
    }

    mutating func polyline(_ pts: [P2], closed: Bool, width: Double, color: SIMD4<Float>) {
        guard pts.count >= 2 else { return }
        for i in 0..<(pts.count - 1) { line(pts[i], pts[i + 1], width: width, color: color) }
        if closed { line(pts[pts.count - 1], pts[0], width: width, color: color) }
    }

    mutating func handle(_ p: P2, size: Double, fill: SIMD4<Float>, border: SIMD4<Float>, borderWidth: Double) {
        let s = scale
        func box(_ half: Double, _ color: SIMD4<Float>) {
            let h = P2(half, half) / s
            quad(p - h, P2(p.x + h.x, p.y - h.y), p + h, P2(p.x - h.x, p.y + h.y), color)
        }
        box(size / 2 + borderWidth, border)
        box(size / 2, fill)
    }
}
