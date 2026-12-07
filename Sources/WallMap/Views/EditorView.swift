import AppKit
import SwiftUI

struct EditorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            VSplitView {
                VStack(spacing: 0) {
                    MappingCanvas(model: model)
                        .frame(minWidth: 480, minHeight: 260)
                    Divider()
                    HintBar()
                }
                ClipGridView()
                    .frame(minHeight: 150, idealHeight: 260)
            }
            .inspector(isPresented: $model.showInspector) {
                InspectorView()
                    .inspectorColumnWidth(min: 280, ideal: 310, max: 420)
            }
            .toolbar { EditorToolbar() }
        }
        .navigationTitle(model.projectURL?.deletingPathExtension().lastPathComponent ?? "WallMap")
        .background(DeleteKeyCatcher { model.clearSelectedClip() })
        .task {
            // 素材を選ぶウインドウを先に用意しておく（画面が出てから少し待って、起動を遅らせない）
            try? await Task.sleep(for: .seconds(1))
            model.prepareMediaPanel()
        }
        .alert("WallMap", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("OK") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in model.addMedia(urls: [url]) }
                }
            }
            return true
        }
    }
}

/// ツールバー。左から「作る」「合わせる」「出す」の順に、使う場面ごとにまとめる。
/// 本番中に触る再生・全部消すは、下のクリップグリッドの上にある。
private struct EditorToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        @Bindable var model = model

        // 作る
        ToolbarItemGroup(placement: .navigation) {
            Button { model.addSurface() } label: { Label("投影レイヤー", systemImage: "plus.rectangle") }
                .labelStyle(.titleAndIcon)
                .help("投影レイヤーを追加 (⌘T)")
            Button { model.addMask() } label: { Label("マスク", systemImage: "rectangle.dashed") }
                .labelStyle(.titleAndIcon)
                .help("マスクを追加 (⇧⌘M)")
            Button { model.importMedia() } label: { Label("素材", systemImage: "photo.badge.plus") }
                .labelStyle(.titleAndIcon)
                .help("動画・画像を素材の一覧に読み込む (⌘I)。グリッドのマスへはドラッグで入れます")
        }

        // 合わせる
        ToolbarItemGroup(placement: .principal) {
            Picker("編集モード", selection: $model.editMode) {
                ForEach(EditMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("四隅: 台形補正 (⌘1) / メッシュ: 曲面に合わせる細かい変形 (⌘2)")
            Toggle(isOn: $model.snapEnabled) {
                Label("スナップ", systemImage: "dot.squareshape.split.2x2")
            }
            .labelStyle(.titleAndIcon)
            .help("ドラッグ中に、ほかの投影レイヤーやマスク・キャンバスの角や辺へ吸い付く (⌘;)。⌘ を押しながらドラッグすると一時的に吸い付かない")
            Toggle(isOn: $model.showTestPattern) {
                Label("テストパターン", systemImage: "checkerboard.rectangle")
            }
            .labelStyle(.titleAndIcon)
            .help("すべての投影レイヤーにテストパターンを出す（位置合わせ用, ⇧⌘T）")
        }

        // 出す
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                OutputMenuItems()
                Divider()
                Button("出力を閉じる") { model.closeOutput() }
                    .disabled(model.outputStatus == nil)
                Divider()
                Button("プロジェクターとキャンバスの設定…") { model.showProjectSettings() }
            } label: {
                Label(model.outputStatus.map { "出力: \($0)" } ?? "出力", systemImage: "videoprojector")
            }
            .labelStyle(.titleAndIcon)
            .help("出力先を選ぶ")

            Toggle(isOn: $model.showGuidesOnOutput) {
                Label("出力にガイド", systemImage: "squareshape.split.2x2.dotted")
            }
            .labelStyle(.titleAndIcon)
            .help("出力にもガイドを表示し、出力側でも操作できるようにする (⌘G)。本番中は切っておくと誤操作を防げます")

            Button { model.showInspector.toggle() } label: { Label("インスペクタ", systemImage: "sidebar.right") }
                .labelStyle(.iconOnly)
                .help("右の設定欄を出す / 隠す")
        }
    }
}

/// 出力先の選択肢（ツールバーとメニューで共用）。
struct OutputMenuItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let layout = model.project.projectors
        if layout.isSplit {
            Button("外部ディスプレイへ左から順に全画面出力") { model.showOutputsOnExternalScreens() }
            Divider()
            ForEach(0..<layout.count, id: \.self) { i in
                Menu("プロジェクター \(i + 1)") {
                    ScreenChoices(projector: i)
                    Divider()
                    Button("この出力を閉じる") { model.closeOutput(projector: i) }
                }
            }
        } else {
            ScreenChoices(projector: 0)
        }
    }
}

private struct ScreenChoices: View {
    @Environment(AppModel.self) private var model
    let projector: Int

    var body: some View {
        ForEach(model.screens) { s in
            Button("\(s.name)（\(Int(s.size.width))×\(Int(s.size.height))）に全画面出力") {
                model.showOutput(on: s.id, projector: projector)
            }
        }
        Button("ウィンドウで出力") { model.showOutput(on: nil, projector: projector) }
    }
}

private struct HintBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            Text(hint)
            Spacer()
            Text("キャンバス \(model.project.canvasWidth)×\(model.project.canvasHeight)")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var hint: String {
        switch model.selection {
        case .surface:
            model.editMode == .corners
                ? "四隅をドラッグで台形補正 ・ 中をドラッグで移動 ・ Shift で微調整 ・ ⌘ で吸い付きなし ・ 矢印キーで 1px（Shift 10px / Option 0.1px）・ Tab で次の点"
                : "メッシュの点をドラッグで変形 ・ 点の数はインスペクタで変更 ・ 矢印キーで 1px ・ Tab で次の点"
        case .mask:
            "点をドラッグ ・ 辺をダブルクリックで点を追加 ・ 点を選んで Delete で削除"
        case .clip:
            "マスを押すと切り替え ・ 収め方や切り抜きはインスペクタで ・ 空のマスには左の素材をドラッグ"
        case nil:
            "投影レイヤーをクリックで選択 ・ ⌘T で投影レイヤーを追加 ・ 動画や画像はウィンドウへドロップすると素材に入ります"
        }
    }
}

/// 編集ウインドウで Delete キーを押したとき、マスを選んでいればそのマスを空にする。
/// 文字の入力中（名前や数値の欄）は普通に文字を消す。
private struct DeleteKeyCatcher: NSViewRepresentable {
    let action: () -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.action = action
    }

    final class CatcherView: NSView {
        var action: (() -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      event.keyCode == 51 || event.keyCode == 117,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      !(window.firstResponder is NSText),   // 文字の入力中
                      self.action?() == true
                else { return event }
                return nil
            }
        }

        override func removeFromSuperview() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            super.removeFromSuperview()
        }
    }
}
