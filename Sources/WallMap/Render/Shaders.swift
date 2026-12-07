/// Metal シェーダー。SwiftPM のコマンドラインビルドでも動くよう、起動時に文字列からコンパイルする。
enum Shaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // ---- 面 ----

    struct SurfaceVertex { float2 position; float2 uv; float2 local; };
    struct SurfaceOut { float4 position [[position]]; float2 uv; float2 local; };

    // color: 色
    // params: 不透明度, 種別(0 テストパターン / 1 単色 / 2 素材 / 3 暗いテストパターン), 経過秒, テクスチャあり
    // crop: 素材から切り出す範囲 (x, y, w, h)
    // fit: 中心からの拡大率 (x, y), 範囲外を透明にするか
    struct SurfaceUniforms { float4 color; float4 params; float4 crop; float4 fit; };
    struct FeatherUniforms { float4 feather; float4 params; };

    // view: キャンバス座標 → 描画先全体（0〜1）への変換。xy が倍率、zw がずれ
    static float4 toClip(float2 p, float4 view) {
        float2 q = p * view.xy + view.zw;
        return float4(q.x * 2.0 - 1.0, 1.0 - q.y * 2.0, 0.0, 1.0);
    }

    vertex SurfaceOut surface_vertex(uint vid [[vertex_id]],
                                     const device SurfaceVertex* verts [[buffer(0)]],
                                     constant float4& view [[buffer(1)]]) {
        SurfaceOut o;
        o.position = toClip(verts[vid].position, view);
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

    // 出力はアルファ乗算済み
    fragment float4 surface_fragment(SurfaceOut in [[stage_in]],
                                     constant SurfaceUniforms& u [[buffer(0)]],
                                     texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        int kind = int(u.params.y + 0.5);
        float2 l = in.local;
        float4 c;
        if (kind == 2) {
            float2 f = (l - 0.5) * u.fit.xy + 0.5;
            if (u.fit.z > 0.5 && (any(f < 0.0) || any(f > 1.0))) {
                return float4(0.0);   // 比率を保って収めたときの余白
            }
            if (u.params.w > 0.5) {
                c = tex.sample(s, u.crop.xy + clamp(f, 0.0, 1.0) * u.crop.zw);
            } else {
                c = float4(testPattern(l, u.color.rgb, u.params.z).rgb * 0.3, 1.0);  // 読み込み中
            }
        } else if (kind == 1) {
            c = float4(u.color.rgb, 1.0);
        } else {
            c = testPattern(l, u.color.rgb, u.params.z);
            if (kind == 3) { c.rgb *= 0.35; }
        }
        return c * clamp(u.params.x, 0.0, 1.0);
    }

    static float ramp(float x, float w) {
        return w <= 0.0 ? 1.0 : clamp(x / w, 0.0, 1.0);
    }

    // エッジブレンド: すでに描いた色にこの値を掛ける（光量を線形に落とし、ガンマで画素値に戻す）
    fragment float4 feather_fragment(SurfaceOut in [[stage_in]],
                                     constant FeatherUniforms& u [[buffer(0)]]) {
        float2 l = in.local;
        float f = ramp(l.x, u.feather.x) * ramp(1.0 - l.x, u.feather.y)
                * ramp(l.y, u.feather.z) * ramp(1.0 - l.y, u.feather.w);
        f = f * f * (3.0 - 2.0 * f);
        f = pow(f, 1.0 / max(u.params.x, 0.1));
        return float4(f);
    }

    // ---- ガイド・マスク ----

    struct OverlayVertex { float4 position; float4 color; };
    struct OverlayOut { float4 position [[position]]; float4 color; };

    vertex OverlayOut overlay_vertex(uint vid [[vertex_id]],
                                     const device OverlayVertex* verts [[buffer(0)]],
                                     constant float4& view [[buffer(1)]]) {
        OverlayOut o;
        o.position = toClip(verts[vid].position.xy, view);
        o.color = verts[vid].color;
        return o;
    }

    fragment float4 overlay_fragment(OverlayOut in [[stage_in]]) {
        return float4(in.color.rgb * in.color.a, in.color.a);
    }
    """
}
