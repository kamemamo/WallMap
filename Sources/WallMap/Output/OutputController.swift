import AppKit

/// 縁なしウィンドウでもキー入力を受けられるようにする。
private final class OutputWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// プロジェクターへの出力ウィンドウを管理する。
@MainActor
final class OutputController: NSObject, NSWindowDelegate {
    private weak var model: AppModel?
    private var window: NSWindow?

    init(model: AppModel) {
        self.model = model
    }

    /// - Parameter screenID: 出力先ディスプレイ。nil なら普通のウィンドウで出す。
    func show(screenID: CGDirectDisplayID?) {
        close()
        guard let model else { return }
        let view = MappingView(model: model, isOutput: true)
        let win: NSWindow

        if let screenID, let screen = NSScreen.screens.first(where: { $0.displayID == screenID }) {
            win = OutputWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.setFrame(screen.frame, display: false)
            // メニューバーより上に出して画面全体を覆う
            win.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            win.hidesOnDeactivate = false
            model.outputStatus = screen.localizedName
        } else {
            win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered, defer: false
            )
            win.title = "WallMap 出力"
            win.center()
            model.outputStatus = "ウィンドウ"
        }

        win.backgroundColor = .black
        win.isReleasedWhenClosed = false
        win.contentView = view
        win.delegate = self
        if win is OutputWindow {
            // 編集画面のフォーカスを奪わない
            win.orderFrontRegardless()
        } else {
            win.makeKeyAndOrderFront(nil)
        }
        window = win
    }

    func close() {
        guard let window else { return }
        window.delegate = nil
        window.orderOut(nil)
        window.close()
        self.window = nil
        model?.outputStatus = nil
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        model?.outputStatus = nil
    }
}
