import AppKit

/// 縁なしウィンドウでもキー入力を受けられるようにする。
private final class OutputWindow: NSWindow {
    /// 全画面出力しているディスプレイ
    var screenID: CGDirectDisplayID?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// プロジェクターへの出力ウィンドウを管理する。プロジェクターが複数なら1台に1つずつ開く。
@MainActor
final class OutputController: NSObject, NSWindowDelegate {
    private weak var model: AppModel?
    /// プロジェクターの番号 → 出力ウィンドウと、その行き先の名前
    private var windows: [Int: (window: NSWindow, name: String)] = [:]

    init(model: AppModel) {
        self.model = model
    }

    var openProjectors: [Int] { windows.keys.sorted() }

    /// - Parameters:
    ///   - screenID: 出力先ディスプレイ。nil なら普通のウィンドウで出す。
    ///   - projector: 何台目のプロジェクターか（0 から）。
    func show(screenID: CGDirectDisplayID?, projector: Int = 0) {
        close(projector: projector)
        guard let model else { return }
        // 同じディスプレイに別のプロジェクターが出ていたら閉じる（重なって見えなくなるので）
        if let screenID {
            for (i, entry) in windows where (entry.window as? OutputWindow)?.screenID == screenID {
                close(projector: i)
            }
        }
        let view = MappingView(model: model, isOutput: true, projector: projector)
        let win: NSWindow
        let name: String

        if let screenID, let screen = NSScreen.screens.first(where: { $0.displayID == screenID }) {
            let w = OutputWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.screenID = screenID
            w.setFrame(screen.frame, display: false)
            // メニューバーより上に出して画面全体を覆う
            w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.hidesOnDeactivate = false
            win = w
            name = screen.localizedName
        } else {
            win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered, defer: false
            )
            win.title = model.project.projectors.isSplit ? "WallMap 出力 \(projector + 1)" : "WallMap 出力"
            win.center()
            win.setFrameOrigin(NSPoint(x: win.frame.minX + CGFloat(projector) * 40, y: win.frame.minY - CGFloat(projector) * 40))
            name = "ウィンドウ"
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
        windows[projector] = (win, name)
        updateStatus()
    }

    /// 外部ディスプレイ（メニューバーのある画面以外）を左から順に、プロジェクター 1, 2, … に割り当てる。
    func showOnExternalScreens() {
        guard let model else { return }
        let main = NSScreen.screens.first
        let external = NSScreen.screens
            .filter { $0 != main }
            .sorted { $0.frame.minX < $1.frame.minX }
        for (i, screen) in external.prefix(model.project.projectors.count).enumerated() {
            show(screenID: screen.displayID, projector: i)
        }
    }

    func close(projector: Int) {
        guard let entry = windows.removeValue(forKey: projector) else { return }
        entry.window.delegate = nil
        entry.window.orderOut(nil)
        entry.window.close()
        updateStatus()
    }

    func close() {
        for i in windows.keys { close(projector: i) }
    }

    /// 台数を減らしたときに、もう無いプロジェクターの出力を閉じる。
    func closeProjectors(from count: Int) {
        for i in windows.keys where i >= count { close(projector: i) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow,
              let i = windows.first(where: { $0.value.window === win })?.key else { return }
        windows[i] = nil
        updateStatus()
    }

    private func updateStatus() {
        guard let model else { return }
        if windows.isEmpty {
            model.outputStatus = nil
        } else if model.project.projectors.isSplit {
            model.outputStatus = windows.keys.sorted().map { "\($0 + 1): \(windows[$0]!.name)" }.joined(separator: " / ")
        } else {
            model.outputStatus = windows.values.first?.name
        }
    }
}
