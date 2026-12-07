import AppKit
import SwiftUI

struct InspectorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Picker("表示する設定", selection: $model.inspectorPage) {
                Text(selectionTitle).tag(InspectorPage.selection)
                Text("プロジェクト").tag(InspectorPage.project)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .help("選んでいるものの設定 / キャンバスとプロジェクターの設定")
            Divider()

            switch model.inspectorPage {
            case .project:
                ProjectInspector()
            case .selection:
                switch model.selection {
                case .surface(let id): SurfaceInspector(id: id).id(id)
                case .mask(let id): MaskInspector(id: id).id(id)
                case .clip(let id, let column): ClipInspector(surfaceID: id, column: column).id("\(id)-\(column)")
                case nil: NothingSelected()
                }
            }
        }
    }

    private var selectionTitle: String {
        switch model.selection {
        case .surface: "投影レイヤー"
        case .mask: "マスク"
        case .clip: "マス"
        case nil: "選択中"
        }
    }
}

/// 何も選んでいないときの案内。
private struct NothingSelected: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Text("投影レイヤー・マスク・グリッドのマスを選ぶと、ここに設定が出ます。")
                    .foregroundStyle(.secondary)
                Button("キャンバスとプロジェクターの設定を開く") { model.showProjectSettings() }
            }
            Section("はじめかた") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 「プロジェクト」タブでプロジェクターの台数と解像度を決める")
                    Text("2. ツールバーの「出力」でプロジェクターへ映す")
                    Text("3. 「出力にガイド」をオンにして、投影レイヤーの四隅を壁や物体に合わせる（曲面はメッシュで）")
                    Text("4. 素材を読み込み、左の一覧から下のグリッドのマスへドラッグして並べる（行が投影レイヤー、横が切り替える素材）")
                    Text("5. はみ出す所はマスクで黒く隠す")
                    Text("6. 本番前に「出力にガイド」をオフにし、マスや列の ▶︎ で切り替える")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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
            Section("投影レイヤー") {
                TextField("名前", text: s.name)
                Toggle("表示", isOn: s.visible)
                ColorPicker("ガイドの色", selection: s.color.swiftUIColor, supportsOpacity: false)
            }

            Section {
                SliderRow("不透明度", value: s.opacity, in: 0...1)
                SliderRow("フェード（秒）", value: s.fade, in: 0...5)
                HStack {
                    Button("上へ（手前に）") { model.moveSurface(id, up: true) }
                    Button("下へ（奥に）") { model.moveSurface(id, up: false) }
                }
            } header: {
                Text("映し方")
            } footer: {
                Text("素材は下のグリッドのこの行で切り替えます。フェードはマスを押したときに前の素材から何秒かけて切り替えるか（0 ですぐ）").font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("映す比率", value: ratioText(surface.contentAspect(
                    canvasWidth: model.project.canvasWidth, canvasHeight: model.project.canvasHeight)))
                Toggle("最初に入れた素材の比率に合わせる", isOn: s.fitToFirstMaterial)
                Menu("素材の比率に合わせる") {
                    let onThis = model.materials(on: id)
                    if !onThis.isEmpty {
                        Section("ここに映している素材") {
                            ForEach(onThis) { m in
                                Button(materialLabel(m)) { model.fitSurface(id, to: m.id) }
                            }
                        }
                    }
                    let others = model.project.media.filter { m in m.aspect != nil && !onThis.contains { $0.id == m.id } }
                    if !others.isEmpty {
                        Section("ほかの素材") {
                            ForEach(others) { m in
                                Button(materialLabel(m)) { model.fitSurface(id, to: m.id) }
                            }
                        }
                    }
                    if model.project.media.isEmpty {
                        Text("素材がまだありません")
                    }
                }
            } header: {
                Text("大きさ")
            } footer: {
                Text("素材は「映す比率」の長方形に収めてから四隅へ変形するので、四隅を動かしても黒みの量は変わりません。「最初に入れた素材の比率に合わせる」は四隅やメッシュを動かすと自動でオフになります。「素材の比率に合わせる」は中心と横幅を保って長方形に戻すので、四隅の位置合わせはやり直しになります（⌘Z で戻せます）")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("四隅（キャンバス px）") {
                ForEach(0..<4, id: \.self) { i in
                    CornerRow(label: ["左上", "右上", "右下", "左下"][i],
                              x: Binding(get: { s.wrappedValue.corners[i].x * w },
                                         set: { s.wrappedValue.lockContentAspect(canvasWidth: model.project.canvasWidth, canvasHeight: model.project.canvasHeight)
                                                s.wrappedValue.corners[i].x = $0 / w
                                                s.wrappedValue.fitToFirstMaterial = false }),
                              y: Binding(get: { s.wrappedValue.corners[i].y * h },
                                         set: { s.wrappedValue.lockContentAspect(canvasWidth: model.project.canvasWidth, canvasHeight: model.project.canvasHeight)
                                                s.wrappedValue.corners[i].y = $0 / h
                                                s.wrappedValue.fitToFirstMaterial = false }))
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
                Text("縁のぼかし")
            } footer: {
                Text("この投影レイヤーの縁をなだらかに暗くします。プロジェクターを横に並べたときの重なり（のりしろ）は、「プロジェクト」タブの「プロジェクター」で設定します").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private func ratioText(_ aspect: Double) -> String {
    let common: [(String, Double)] = [("16:9", 16.0 / 9), ("4:3", 4.0 / 3), ("16:10", 1.6), ("1:1", 1), ("9:16", 9.0 / 16), ("3:4", 0.75), ("21:9", 21.0 / 9)]
    if let hit = common.first(where: { abs($0.1 - aspect) < 0.01 }) {
        return "\(hit.0)（\(String(format: "%.2f", aspect))）"
    }
    return String(format: "%.2f : 1", aspect)
}

private func materialLabel(_ m: MediaItem) -> String {
    let name = (m.name as NSString).deletingPathExtension
    guard let a = m.aspect else { return name }
    return "\(name)　\(ratioText(a))"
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

// MARK: - クリップ（グリッドのマス）

private struct ClipInspector: View {
    @Environment(AppModel.self) private var model
    let surfaceID: UUID
    let column: Int

    var body: some View {
        let layerName = model.surface(surfaceID)?.name ?? ""
        let exists = model.surface(surfaceID)?.clip(at: column) != nil
        let c = model.clipBinding(surfaceID, column)
        let clip = c.wrappedValue

        Form {
            Section("\(layerName) ・ \(column + 1) 列目") {
                if exists {
                    Picker("種類", selection: c.source) {
                        ForEach(SourceKind.allCases) { Text($0.label).tag($0) }
                    }
                    if clip.source == .media {
                        Picker("素材", selection: c.mediaID) {
                            Text("未選択").tag(UUID?.none)
                            ForEach(model.project.media) { m in Text(m.name).tag(UUID?.some(m.id)) }
                        }
                    }
                    if clip.source.isLive {
                        LabeledContent("入力", value: model.title(of: clip))
                        LiveChoices(kind: clip.source, surfaceID: surfaceID, column: column)
                    }
                    if clip.source.usesTexture {
                        Picker("収め方", selection: c.fit) {
                            ForEach(FitMode.allCases) { Text($0.label).tag($0) }
                        }
                    } else {
                        ColorPicker("色", selection: c.color.swiftUIColor, supportsOpacity: false)
                    }
                    Button(model.isActive(surfaceID, column) ? "頭から出し直す" : "このマスに切り替える") {
                        model.trigger(surfaceID, column: column)
                    }
                } else {
                    Text("空のマスです").foregroundStyle(.secondary)
                    if !model.project.media.isEmpty {
                        Menu("素材を入れる") {
                            ForEach(model.project.media) { m in
                                Button(m.name) { model.putMedia(m.id, surfaceID: surfaceID, column: column) }
                            }
                        }
                    }
                    Button("テストパターンを入れる") {
                        model.setClip(Clip(source: .testPattern), surfaceID: surfaceID, column: column)
                    }
                    Button("単色を入れる") {
                        model.setClip(Clip(source: .solidColor), surfaceID: surfaceID, column: column)
                    }
                    LiveChoices(kind: .camera, surfaceID: surfaceID, column: column)
                    LiveChoices(kind: .syphon, surfaceID: surfaceID, column: column)
                }
                Button("動画・画像を読み込んで入れる…") { model.importMedia(to: .cell(surfaceID, column)) }
            }

            if exists && clip.source.usesTexture {
                Section {
                    SliderRow("左", value: c.crop.x, in: 0...1)
                    SliderRow("上", value: c.crop.y, in: 0...1)
                    SliderRow("幅", value: c.crop.w, in: 0.01...1)
                    SliderRow("高さ", value: c.crop.h, in: 0.01...1)
                    Button("切り抜きをリセット") { c.wrappedValue.crop = CropRect() }
                } header: {
                    Text("素材の切り抜き")
                } footer: {
                    Text("1本の動画を複数の投影レイヤーに分けて映すときに使います").font(.caption).foregroundStyle(.secondary)
                }
            }

            if exists {
                Section {
                    Button("空にする", role: .destructive) { model.setClip(nil, surfaceID: surfaceID, column: column) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - プロジェクター

/// プロジェクターの台数・1台の解像度・のりしろ。
private struct ProjectorSection: View {
    @Environment(AppModel.self) private var model
    @Binding var count: Int
    @Binding var width: Int
    @Binding var height: Int
    @Binding var overlap: Int
    let presets: [(String, Int, Int)]

    var body: some View {
        let layout = model.project.projectors
        let canvasW = ProjectorLayout.canvasWidth(projectorWidth: width, count: count, overlap: count > 1 ? overlap : 0)
        let changed = count != layout.count
            || (count > 1 && (overlap != layout.overlap || canvasW != model.project.canvasWidth
                              || height != model.project.canvasHeight))
        Section {
            Stepper("台数 \(count)（横に並べる）", value: $count, in: 1...ProjectorLayout.maxCount)
            if count > 1 {
                LabeledContent("1台の解像度") {
                    HStack(spacing: 4) {
                        TextField("幅", value: $width, format: .number.grouping(.never))
                            .frame(width: 64)
                        Text("×")
                        TextField("高さ", value: $height, format: .number.grouping(.never))
                            .frame(width: 64)
                    }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                }
                Menu("よく使う解像度") {
                    ForEach(presets, id: \.0) { p in
                        Button(p.0) { width = p.1; height = p.2 }
                    }
                    if !model.screens.isEmpty {
                        Divider()
                        ForEach(model.screens) { s in
                            Button("\(s.name) に合わせる") {
                                width = Int(s.size.width); height = Int(s.size.height)
                            }
                        }
                    }
                }
                LabeledContent("のりしろ（px）") {
                    TextField("のりしろ", value: $overlap, format: .number.grouping(.never))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                }
                LabeledContent("キャンバス", value: "\(canvasW)×\(height)")
            }
            HStack {
                Spacer()
                Button("適用") {
                    model.applyProjectors(count: count, projectorWidth: width, projectorHeight: height, overlap: overlap)
                }
                .disabled(!changed)
            }
            if layout.isSplit {
                SliderRow("ガンマ", value: Binding(
                    get: { model.project.projectors.gamma },
                    set: { model.project.projectors.gamma = $0 }
                ), in: 1...3)
            }
        } header: {
            Text("プロジェクター")
        } footer: {
            Text(count > 1
                 ? "キャンバスを左から \(count) 台に分けて映します。のりしろは隣のプロジェクターと重ねる幅で、その部分は両方の明るさをなだらかに落として足し合わせます（1台の幅の 10〜20% が目安）。重なりが明るすぎる・暗すぎるときはガンマで調整します。出力は「出力」メニューでプロジェクターごとに選びます"
                 : "2台以上にすると、横長のキャンバスを分けて映し、つなぎ目にのりしろ（エッジブレンド）を作れます")
                .font(.caption).foregroundStyle(.secondary)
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
            let mask = m.wrappedValue
            Section("マスク") {
                TextField("名前", text: m.name)
                Toggle("表示", isOn: m.visible)
                Toggle(mask.allSurfaces ? "反転（外側を黒にする）" : "反転（外側を切り抜く）", isOn: m.inverted)
                LabeledContent("点の数", value: "\(mask.points.count)")
            }
            Section {
                Picker("効く範囲", selection: Binding(
                    get: { mask.allSurfaces },
                    set: { model.setMaskAppliesToAll(id, $0) }
                )) {
                    Text("すべての投影レイヤー").tag(true)
                    Text("選んだ投影レイヤーだけ").tag(false)
                }
                .pickerStyle(.radioGroup)
                if !mask.allSurfaces {
                    // 上ほど手前
                    ForEach(model.project.surfaces.reversed()) { surface in
                        Toggle(isOn: Binding(
                            get: { mask.surfaceIDs.contains(surface.id) },
                            set: { model.setMask(id, cuts: surface.id, $0) }
                        )) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color(.sRGB, red: surface.color.r, green: surface.color.g, blue: surface.color.b))
                                    .frame(width: 8, height: 8)
                                Text(surface.name)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    if mask.surfaceIDs.isEmpty {
                        Text("どの投影レイヤーも選んでいないので、このマスクは何も隠しません")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("効く範囲")
            } footer: {
                Text(mask.allSurfaces
                     ? "すべての投影レイヤーの上に黒で重なります（会場の壁の外など、何も映したくない所に）"
                     : "選んだ投影レイヤーの映像だけを切り抜きます。下にあるほかの投影レイヤーはそのまま見えます")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("操作") {
                Text("点をドラッグして形を合わせます。辺をダブルクリックで点を追加、点を選んで Delete キーで削除できます。")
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
    // プロジェクターの並べ方（「適用」で反映）
    @State private var pCount = 1
    @State private var pWidth = 1920
    @State private var pHeight = 1080
    @State private var pOverlap = 0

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
            ProjectorSection(count: $pCount, width: $pWidth, height: $pHeight, overlap: $pOverlap,
                             presets: presets)

            if !model.project.projectors.isSplit {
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
            }
        }
        .formStyle(.grouped)
        .onAppear {
            width = model.project.canvasWidth
            height = model.project.canvasHeight
            loadProjectors()
        }
        .onChange(of: model.project.canvasWidth) { _, v in width = v; loadProjectors() }
        .onChange(of: model.project.canvasHeight) { _, v in height = v; loadProjectors() }
        .onChange(of: model.project.projectors) { _, _ in loadProjectors() }
    }

    /// いまの設定を入力欄に読み込む。
    private func loadProjectors() {
        let layout = model.project.projectors
        pCount = layout.count
        pWidth = Int(layout.projectorWidth(canvasWidth: model.project.canvasWidth).rounded())
        pHeight = model.project.canvasHeight
        // 1台のときは、2台にしたときの目安として幅の 15% を入れておく
        pOverlap = layout.isSplit ? layout.overlap : Int((Double(pWidth) * 0.15).rounded())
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
