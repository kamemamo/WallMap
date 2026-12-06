/// Metal シェーダー。SwiftPM のコマンドラインビルドでも動くよう、起動時に文字列からコンパイルする。
enum Shaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // ---- 面 ----

    struct SurfaceVertex { float2 position; float2 uv; float2 local; };
    struct SurfaceOut { float4 position [[position]]; float2 uv; float2 local; };

    // color: 色 / feather: 左右上下のブレンド幅
    // params: 不透明度, ガンマ, ソース種別, 経過秒 / params2: テクスチャあり, 未使用...
    struct SurfaceUniforms { float4 color; float4 feather; float4 params; float4 params2; };

    vertex SurfaceOut surface_vertex(uint vid [[vertex_id]],
                                     const device SurfaceVertex* verts [[buffer(0)]]) {
        SurfaceOut o;
        float2 p = verts[vid].position;
        o.position = float4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
        o.uv = verts[vid].uv;
        o.local = verts[vid].local;
        return o;
    }

    // 最寄りの整数格子までの距離（画面ピクセル単位）で線を引く
    static float gridLine(float2 g, float width) {
        float2 fw = max(fwidth(g), float2(1e-5));
        float2 d = abs(fract(g + 0.5) - 0.5) / fw;
        return 1.0 - smoothstep(width - 0.5, width + 0.5, min(d.x, d.y));
    }

    static float lineAt(float value, float width) {
        float fw = max(fwidth(value), 1e-5);
        return 1.0 - smoothstep(width - 0.5, width + 0.5, abs(value) / fw);
    }

    static float4 testPattern(float2 p, float3 tint, float time) {
        float2 g = p * 8.0;
        float checker = fmod(floor(g.x) + floor(g.y), 2.0);
        float3 col = mix(float3(0.08), tint * 0.30, checker);
        col = mix(col, float3(0.70), gridLine(g, 0.6));
        // 対角線
        col = mix(col, float3(0.85), 0.6 * max(lineAt(p.x - p.y, 0.8), lineAt(p.x + p.y - 1.0, 0.8)));
        // 中心十字
        col = mix(col, tint, max(lineAt(p.x - 0.5, 1.2), lineAt(p.y - 0.5, 1.2)));
        // 円
        col = mix(col, tint, lineAt(length(p - 0.5) - 0.3, 1.2));
        // 外枠
        float2 e = min(p, 1.0 - p) / max(fwidth(p), float2(1e-5));
        col = mix(col, float3(1.0), 1.0 - smoothstep(2.5, 3.5, min(e.x, e.y)));
        // 下端を流れるバー（コマ落ちの確認用）
        float bx = fract(time * 0.25);
        float bar = lineAt(p.x - bx, 3.0) * step(0.93, p.y);
        col = mix(col, float3(1.0), bar);
        return float4(col, 1.0);
    }

    static float ramp(float x, float w) {
        return w <= 0.0 ? 1.0 : clamp(x / w, 0.0, 1.0);
    }

    fragment float4 surface_fragment(SurfaceOut in [[stage_in]],
                                     constant SurfaceUniforms& u [[buffer(0)]],
                                     texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        int kind = int(u.params.z + 0.5);
        float4 c;
        if (kind == 2 && u.params2.x > 0.5) {
            c = tex.sample(s, in.uv);
        } else if (kind == 1) {
            c = float4(u.color.rgb, 1.0);
        } else {
            c = testPattern(in.local, u.color.rgb, u.params.w);
            if (kind == 2) { c.rgb *= 0.35; }   // メディア未設定・読み込み中は暗いパターン
        }

        // エッジブレンド: 光量を線形に落とし、プロジェクターのガンマで画素値に戻す
        float2 l = in.local;
        float f = ramp(l.x, u.feather.x) * ramp(1.0 - l.x, u.feather.y)
                * ramp(l.y, u.feather.z) * ramp(1.0 - l.y, u.feather.w);
        f = f * f * (3.0 - 2.0 * f);
        f = pow(f, 1.0 / max(u.params.y, 0.1));

        // c はアルファ乗算済み（画像テクスチャも乗算済みで作っている）
        float k = clamp(u.params.x * f, 0.0, 1.0);
        return c * k;
    }

    // ---- ガイド・マスク ----

    struct OverlayVertex { float4 position; float4 color; };
    struct OverlayOut { float4 position [[position]]; float4 color; };

    vertex OverlayOut overlay_vertex(uint vid [[vertex_id]],
                                     const device OverlayVertex* verts [[buffer(0)]]) {
        OverlayOut o;
        float2 p = verts[vid].position.xy;
        o.position = float4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
        o.color = verts[vid].color;
        return o;
    }

    fragment float4 overlay_fragment(OverlayOut in [[stage_in]]) {
        return float4(in.color.rgb * in.color.a, in.color.a);
    }
    """
}
