import AppKit
import SwiftUI

struct InspectorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.selection {
        case .surface(let id): SurfaceInspector(id: id).id(id)
        case .mask(let id): MaskInspector(id: id).id(id)
        case nil: ProjectInspector()
        }
    }
}

// MARK: - 面

private struct SurfaceInspector: View {
    @Environment(AppModel.self) private var model
    let id: UUID

    var body: some View {
        let s = model.surfaceBinding(id)
        let surface = s.wrappedValue
        let w = Double(model.project.canvasWidth)
        let h = Double(model.project.canvasHeight)

        Form {
            Section("面") {
                TextField("名前", text: s.name)
                Toggle("表示", isOn: s.visible)
                SliderRow("不透明度", value: s.opacity, in: 0...1)
            }

            Section("映すもの") {
                Picker("種類", selection: s.source) {
                    ForEach(SourceKind.allCases) { Text($0.label).tag($0) }
                }
                if surface.source == .media {
                    Picker("メディア", selection: s.mediaID) {
                        Text("未選択").tag(UUID?.none)
                        ForEach(model.project.media) { m in
                            Text(m.name).tag(UUID?.some(m.id))
                        }
                    }
                    Button("動画・画像を読み込んでこの面に映す…") { model.importMedia(assignTo: id) }
                }
                if surface.source != .media {
                    ColorPicker("色", selection: s.color.swiftUIColor, supportsOpacity: false)
                }
            }

            if surface.source == .media {
                Section {
                    SliderRow("左", value: s.crop.x, in: 0...1)
                    SliderRow("上", value: s.crop.y, in: 0...1)
                    SliderRow("幅", value: s.crop.w, in: 0.01...1)
                    SliderRow("高さ", value: s.crop.h, in: 0.01...1)
                    Button("切り抜きをリセット") { s.wrappedValue.crop = CropRect() }
                } header: {
                    Text("入力の切り抜き")
                } footer: {
                    Text("1本の動画を複数の面に分けて映すときに使います").font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("四隅（キャンバス px）") {
                ForEach(0..<4, id: \.self) { i in
                    CornerRow(label: ["左上", "右上", "右下", "左下"][i],
                              x: Binding(get: { s.wrappedValue.corners[i].x * w },
                                         set: { s.wrappedValue.corners[i].x = $0 / w }),
                              y: Binding(get: { s.wrappedValue.corners[i].y * h },
                                         set: { s.wrappedValue.corners[i].y = $0 / h }))
                }
                Button("四隅を長方形に戻す") { model.resetCorners(id) }
            }

            Section {
                Stepper("横の点 \(surface.mesh.cols)", value: Binding(
                    get: { surface.mesh.cols },
                    set: { model.setMeshSize(id, cols: $0, rows: surface.mesh.rows) }
                ), in: 2...16)
                Stepper("縦の点 \(surface.mesh.rows)", value: Binding(
                    get: { surface.mesh.rows },
                    set: { model.setMeshSize(id, cols: surface.mesh.cols, rows: $0) }
                ), in: 2...16)
                Button("メッシュの変形をリセット") { model.resetMesh(id) }
            } header: {
                Text("メッシュ")
            } footer: {
                Text("ツールバーで「メッシュ」に切り替えると点を動かせます（⌘2）").font(.caption).foregroundStyle(.secondary)
            }

            Section {
                SliderRow("左", value: s.feather.left, in: 0...0.5)
                SliderRow("右", value: s.feather.right, in: 0...0.5)
                SliderRow("上", value: s.feather.top, in: 0...0.5)
                SliderRow("下", value: s.feather.bottom, in: 0...0.5)
                SliderRow("ガンマ", value: s.feather.gamma, in: 1...3)
            } header: {
                Text("エッジブレンド")
            } footer: {
                Text("プロジェクターの重なる側の縁をなだらかに暗くします。重なり部分が明るすぎる・暗すぎるときはガンマを調整").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct CornerRow: View {
    let label: String
    @Binding var x: Double
    @Binding var y: Double

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                TextField("X", value: $x, format: .number.precision(.fractionLength(1)))
                TextField("Y", value: $y, format: .number.precision(.fractionLength(1)))
            }
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - マスク

private struct MaskInspector: View {
    @Environment(AppModel.self) private var model
    let id: UUID

    var body: some View {
        let m = model.maskBinding(id)
        Form {
            Section("マスク") {
                TextField("名前", text: m.name)
                Toggle("表示", isOn: m.visible)
                Toggle("反転（外側を黒にする）", isOn: m.inverted)
                LabeledContent("点の数", value: "\(m.wrappedValue.points.count)")
            }
            Section("操作") {
                Text("点をドラッグして形を合わせます。辺をダブルクリックで点を追加、点を選んで Delete キーで削除できます。マスクは全ての面の上に黒で重なります。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - プロジェクト

private struct ProjectInspector: View {
    @Environment(AppModel.self) private var model
    @State private var width = 1920
    @State private var height = 1080

    private let presets: [(String, Int, Int)] = [
        ("1920×1080（フル HD）", 1920, 1080),
        ("1280×720", 1280, 720),
        ("1280×800（WXGA）", 1280, 800),
        ("1920×1200（WUXGA）", 1920, 1200),
        ("1024×768（XGA）", 1024, 768),
        ("3840×2160（4K）", 3840, 2160),
    ]

    var body: some View {
        Form {
            Section {
                LabeledContent("幅") {
                    TextField("幅", value: $width, format: .number.grouping(.never))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                LabeledContent("高さ") {
                    TextField("高さ", value: $height, format: .number.grouping(.never))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                HStack {
                    Menu("よく使う解像度") {
                        ForEach(presets, id: \.0) { p in
                            Button(p.0) { width = p.1; height = p.2; apply() }
                        }
                        if !model.screens.isEmpty {
                            Divider()
                            ForEach(model.screens) { s in
                                Button("\(s.name) に合わせる") {
                                    width = Int(s.size.width); height = Int(s.size.height); apply()
                                }
                            }
                        }
                    }
                    Spacer()
                    Button("適用") { apply() }
                        .disabled(width == model.project.canvasWidth && height == model.project.canvasHeight)
                }
            } header: {
                Text("キャンバス（出力解像度）")
            } footer: {
                Text("プロジェクターの解像度に合わせてください。出力先と比率が違うと上下か左右に黒帯が出ます").font(.caption).foregroundStyle(.secondary)
            }

            Section("はじめかた") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. ツールバーの「出力」でプロジェクターを選ぶ")
                    Text("2. 「出力にガイド」をオンにして、面の四隅を壁や物体に合わせる")
                    Text("3. 曲面や歪みはメッシュモードで細かく合わせる")
                    Text("4. 動画・画像を読み込み、面の「映すもの」で選ぶ")
                    Text("5. はみ出す所はマスクで黒く隠す")
                    Text("6. 本番前に「出力にガイド」をオフにする")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            width = model.project.canvasWidth
            height = model.project.canvasHeight
        }
        .onChange(of: model.project.canvasWidth) { _, v in width = v }
        .onChange(of: model.project.canvasHeight) { _, v in height = v }
    }

    private func apply() {
        model.setCanvasSize(width: width, height: height)
    }
}

// MARK: - 部品

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    init(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>) {
        self.title = title
        _value = value
        self.range = range
    }

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range)
                    .labelsHidden()
                Text(value, format: .number.precision(.fractionLength(2)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
            }
        }
    }
}

extension Binding where Value == RGBA {
    var swiftUIColor: Binding<Color> {
        Binding<Color>(
            get: {
                let c = wrappedValue
                return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a)
            },
            set: { color in
                guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
                wrappedValue = RGBA(r: Double(ns.redComponent), g: Double(ns.greenComponent),
                                    b: Double(ns.blueComponent), a: 1)
            }
        )
    }
}
