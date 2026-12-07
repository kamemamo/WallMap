import Foundation
import ImageIO
import Metal
import simd
import Testing
@testable import WallMap

private func close(_ a: P2, _ b: P2, _ eps: Double = 1e-9) -> Bool {
    abs(a.x - b.x) < eps && abs(a.y - b.y) < eps
}

@Test func homographyMapsUnitSquareCornersToQuad() {
    let quad = [P2(0.1, 0.2), P2(0.9, 0.1), P2(0.8, 0.95), P2(0.15, 0.7)]
    let h = Homography(unitSquareTo: quad)
    #expect(close(h.apply(P2(0, 0)), quad[0]))
    #expect(close(h.apply(P2(1, 0)), quad[1]))
    #expect(close(h.apply(P2(1, 1)), quad[2]))
    #expect(close(h.apply(P2(0, 1)), quad[3]))
}

@Test func homographyInverseRoundTrips() {
    let h = Homography(unitSquareTo: [P2(0.2, 0.1), P2(0.85, 0.2), P2(0.9, 0.9), P2(0.05, 0.8)])
    let inv = h.inverse
    for p in [P2(0.3, 0.4), P2(0, 0), P2(0.99, 0.5)] {
        #expect(close(inv.apply(h.apply(p)), p, 1e-9))
    }
}

@Test func homographyOfParallelogramIsAffine() {
    let h = Homography(unitSquareTo: [P2(0, 0), P2(2, 0), P2(3, 1), P2(1, 1)])
    #expect(close(h.apply(P2(0.5, 0.5)), P2(1.5, 0.5)))
}

@Test func identityMeshIsIdentity() {
    for (c, r) in [(2, 2), (3, 5), (6, 4)] {
        let m = MeshGrid.identity(cols: c, rows: r)
        for p in [P2(0, 0), P2(0.25, 0.75), P2(0.5, 0.5), P2(1, 1), P2(0.13, 0.91)] {
            #expect(close(m.evaluate(p.x, p.y), p, 1e-9))
        }
    }
}

@Test func meshPassesThroughControlPoints() {
    var m = MeshGrid.identity(cols: 4, rows: 3)
    m[1, 1] = P2(0.4, 0.6)
    m[2, 2] = P2(0.7, 1.1)
    for r in 0..<3 {
        for c in 0..<4 {
            #expect(close(m.evaluate(Double(c) / 3, Double(r) / 2), m[c, r], 1e-9))
        }
    }
}

@Test func resamplingKeepsShape() {
    var m = MeshGrid.identity(cols: 3, rows: 3)
    m[1, 1] = P2(0.6, 0.4)
    let fine = m.resampled(cols: 5, rows: 5)
    for p in [P2(0.5, 0.5), P2(0.25, 0.25), P2(0.75, 0.5)] {
        #expect(simd_distance(fine.evaluate(p.x, p.y), m.evaluate(p.x, p.y)) < 0.01)
    }
    #expect(close(fine.evaluate(0.5, 0.5), P2(0.6, 0.4), 1e-9))
}

@Test func tessellationOutlineFollowsCorners() {
    let s = Surface.rect(name: "t", x: 0.1, y: 0.2, w: 0.5, h: 0.4, color: .palette(0))
    let mesh = s.tessellate()
    #expect(mesh.vertices.count % SurfaceMesh.floatsPerVertex == 0)
    #expect(mesh.indices.allSatisfy { Int($0) < mesh.vertices.count / SurfaceMesh.floatsPerVertex })
    #expect(pointInPolygon(P2(0.35, 0.4), mesh.outline))
    #expect(!pointInPolygon(P2(0.05, 0.4), mesh.outline))
}

@Test func projectRoundTripsThroughJSON() throws {
    var p = Project.sample
    p.masks.append(MaskShape(name: "m", inverted: true, points: [P2(0, 0), P2(1, 0), P2(0.5, 1)]))
    let data = try JSONEncoder().encode(p)
    let back = try JSONDecoder().decode(Project.self, from: data)
    #expect(back == p)
}

@Test func canvasRectLetterboxes() {
    let r = canvasRect(in: CGSize(width: 2000, height: 1000), aspect: 16.0 / 9.0)
    #expect(abs(r.height - 1000) < 1e-9)
    #expect(abs(r.width - 1000 * 16 / 9) < 1e-9)
    #expect(abs(r.midX - 1000) < 1e-9)
}

@Test func movingMeshCornerKeepsOtherPointsAndCornerHandles() {
    var s = Surface.rect(name: "t", x: 0.1, y: 0.1, w: 0.6, h: 0.5, color: .palette(0))
    s.corners[1] = P2(0.8, 0.2)   // 台形にしておく
    s.mesh = s.mesh.resampled(cols: 3, rows: 3)
    s.mesh[1, 1] = P2(0.55, 0.45)
    let before = s.mesh.points.map(s.homography.apply)
    let br = s.meshCornerIndices[2]
    let target = before[br] + P2(0.05, 0.03)

    s.normalizeMeshCorners(moving: 2, to: target)
    let after = s.mesh.points.map(s.homography.apply)

    #expect(close(s.corners[2], target, 1e-9))
    #expect(close(after[br], target, 1e-9))
    for j in after.indices where j != br {
        #expect(close(after[j], before[j], 1e-9))
    }
    // 四隅モードのハンドル（corners）が面の見た目の角と一致する
    for (c, idx) in s.meshCornerIndices.enumerated() {
        #expect(close(s.corners[c], after[idx], 1e-9))
    }
}

@Test func fittedSurfaceKeepsMediaAspectOnCanvas() {
    for aspect in [4.0 / 3.0, 16.0 / 9.0, 9.0 / 16.0, 3.0] {
        let s = Surface.fitted(name: "m", aspect: aspect, canvasWidth: 1920, canvasHeight: 1080, color: .palette(0))
        let wPx = (s.corners[1].x - s.corners[0].x) * 1920
        let hPx = (s.corners[3].y - s.corners[0].y) * 1080
        #expect(abs(wPx / hPx - aspect) < 1e-9)
        #expect(wPx <= 1920 * 0.6 + 1e-9 && hPx <= 1080 * 0.6 + 1e-9)
        #expect(close((s.corners[0] + s.corners[2]) / 2, P2(0.5, 0.5)))
    }
}

@Test func imageSizeIsRead() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("wallmap-test-\(UUID()).png")
    defer { try? FileManager.default.removeItem(at: url) }
    let ctx = CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(dest))
    #expect(MediaInfo.imageSize(at: url) == CGSize(width: 300, height: 100))
    let img = MediaInfo.orientedImage(at: url)
    #expect(img?.width == 300 && img?.height == 100)
}

@Test func imageTextureKeepsColorChannels() throws {
    // オレンジ（R が強く B が弱い）の JPEG を保存し、アプリと同じ方法でテクスチャにする
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("wallmap-color-\(UUID()).jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let ctx = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(red: 1.0, green: 0.5, blue: 0.0, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(dest))

    let device = try #require(MTLCreateSystemDefaultDevice())
    let image = try #require(MediaInfo.orientedImage(at: url))
    let tex = try #require(MediaInfo.makeTexture(from: image, device: device, queue: device.makeCommandQueue()))
    #expect(tex.pixelFormat == .rgba8Unorm)
    var px = [UInt8](repeating: 0, count: 4)
    tex.getBytes(&px, bytesPerRow: 4 * tex.width, from: MTLRegionMake2D(10, 10, 1, 1), mipmapLevel: 0)
    #expect(px[0] > 230)               // R
    #expect(px[1] > 100 && px[1] < 160) // G
    #expect(px[2] < 25)                // B
    #expect(px[3] == 255)              // A
}

@Test func canvasRectShowsOutsidePoints() {
    let size = CGSize(width: 2000, height: 1000)
    // キャンバスの右に 0.5 はみ出した範囲まで見せる
    let r = canvasRect(in: size, aspect: 2, margin: 0, showing: CGRect(x: 0, y: 0, width: 1.5, height: 1))
    #expect(abs(r.width - 2000 / 1.5) < 1e-6)
    #expect(abs(r.height - r.width / 2) < 1e-6)
    // はみ出た所の右端が画面の右端に来る
    #expect(abs(r.minX + r.width * 1.5 - 2000) < 1e-6)
    // 範囲がキャンバスだけなら今まで通り
    #expect(canvasRect(in: size, aspect: 2, margin: 10, showing: CGRect(x: 0, y: 0, width: 1, height: 1))
            == canvasRect(in: size, aspect: 2, margin: 10))
}
