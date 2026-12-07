import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // swift run で起動したときも普通のアプリとして前面に出す
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct WallMapApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("WallMap", id: "main") {
            EditorView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1400, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新規プロジェクト") { model.newProject() }
                    .keyboardShortcut("n")
                Button("開く…") { model.openProject() }
                    .keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存") { model.save() }
                    .keyboardShortcut("s")
                Button("別名で保存…") { model.saveAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .undoRedo) {
                Button("取り消す") { model.undo() }
                    .keyboardShortcut("z")
                    .disabled(!model.canUndo)
                Button("やり直す") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
            }
            CommandMenu("マッピング") {
                Button("投影レイヤーを追加") { model.addSurface() }
                    .keyboardShortcut("t")
                Button("マスクを追加") { model.addMask() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Button("素材を読み込む…") { model.importMedia() }
                    .keyboardShortcut("i")
                Divider()
                Button("複製") { model.duplicateSelected() }
                    .keyboardShortcut("d")
                    .disabled(model.selection == nil)
                Button("削除") { model.deleteSelected() }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(model.selection == nil)
                Toggle("テストパターン", isOn: Binding(
                    get: { model.showTestPattern }, set: { model.showTestPattern = $0 }
                ))
                .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("全部消す") { model.stopAll() }
                    .keyboardShortcut(".", modifiers: .command)
                Divider()
                Button("四隅モード") { model.editMode = .corners }
                    .keyboardShortcut("1")
                Button("メッシュモード") { model.editMode = .mesh }
                    .keyboardShortcut("2")
                Toggle("スナップ（角や辺に吸い付く）", isOn: Binding(
                    get: { model.snapEnabled }, set: { model.snapEnabled = $0 }
                ))
                .keyboardShortcut(";")
                Divider()
                Button(model.isPlaying ? "動画を一時停止" : "動画を再生") { model.isPlaying.toggle() }
                    .keyboardShortcut("r")
            }
            CommandMenu("出力") {
                ForEach(model.screens) { s in
                    Button("\(s.name)（\(Int(s.size.width))×\(Int(s.size.height))）に全画面出力") {
                        model.showOutput(on: s.id)
                    }
                }
                Button("ウィンドウで出力") { model.showOutput(on: nil) }
                Divider()
                Button("出力を閉じる") { model.closeOutput() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(model.outputStatus == nil)
                Divider()
                Button(model.showGuidesOnOutput ? "出力のガイドを隠す" : "出力にガイドを表示") {
                    model.showGuidesOnOutput.toggle()
                }
                .keyboardShortcut("g")
            }
        }
    }
}
