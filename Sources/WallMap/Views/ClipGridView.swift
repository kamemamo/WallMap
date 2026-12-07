import SwiftUI
import UniformTypeIdentifiers

/// 縦が投影レイヤー、横が切り替える素材のグリッド。マスを押すとその素材に切り替わる。
struct ClipGridView: View {
    @Environment(AppModel.self) private var model

    static let cellWidth: CGFloat = 118
    static let cellHeight: CGFloat = 84
    static let headerWidth: CGFloat = 210

    var body: some View {
        VStack(spacing: 0) {
            // 本番中に触る操作はここにまとめる
            HStack(spacing: 10) {
                Text("クリップ")
                    .font(.headline)
                Button { model.isPlaying.toggle() } label: {
                    Label(model.isPlaying ? "一時停止" : "再生", systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                        .frame(minWidth: 64, alignment: .leading)
                }
                .help("動画の再生 / 一時停止 (⌘R)")
                Button { model.stopAll() } label: { Label("全部消す", systemImage: "stop.fill") }
                    .help("すべての投影レイヤーをフェードアウトする (⌘.)")
                Text("マスを押すと切り替え ・ 列の ▶︎ で全部一斉 ・ 左の素材をマスへドラッグ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()

            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: 4) {
                    ColumnHeaderRow()
                    // 上の行ほど手前の投影レイヤー
                    ForEach(Array(model.project.surfaces.reversed())) { surface in
                        HStack(spacing: 4) {
                            RowHeader(surface: surface)
                                .frame(width: Self.headerWidth, height: Self.cellHeight)
                            ForEach(0..<model.project.columnCount, id: \.self) { column in
                                ClipCell(surfaceID: surface.id, column: column)
                                    .frame(width: Self.cellWidth, height: Self.cellHeight)
                            }
                        }
                    }
                    // 行（投影レイヤー）の追加は行の下、列の追加は列の右
                    HStack(spacing: 10) {
                        Button { model.addSurface() } label: {
                            Label("投影レイヤー（行）を追加", systemImage: "plus")
                        }
                        .controlSize(.small)
                        .frame(width: Self.headerWidth, alignment: .leading)
                        .help("投影レイヤーを追加（⌘T）")
                        if model.project.surfaces.isEmpty {
                            Text("行を作り、左の素材をマスへドラッグしてください")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(8)
            }
        }
        .background(.background)
    }
}

private struct ColumnHeaderRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: ClipGridView.headerWidth, height: 1)
            ForEach(0..<model.project.columnCount, id: \.self) { column in
                Button { model.triggerColumn(column) } label: {
                    Label("\(column + 1)", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .frame(width: ClipGridView.cellWidth)
                .help("\(column + 1) 列目の素材に全部一斉に切り替える（空のマスの行は消える）")
            }
            Button { model.addColumn() } label: { Image(systemName: "plus") }
                .buttonStyle(.borderless)
                .help("列を追加")
            Button { model.removeLastColumn() } label: { Image(systemName: "minus") }
                .buttonStyle(.borderless)
                .disabled(model.project.columnCount <= 1)
                .help("右端の列を消す")
        }
        .controlSize(.small)
    }
}

/// 行の頭。投影レイヤーの名前・表示・不透明度。
private struct RowHeader: View {
    @Environment(AppModel.self) private var model
    let surface: Surface

    var body: some View {
        let selected = model.highlightedSurfaceID == surface.id
        let binding = model.surfaceBinding(surface.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Button { model.toggleVisible(.surface(surface.id)) } label: {
                    Image(systemName: surface.visible ? "eye" : "eye.slash")
                }
                .buttonStyle(.borderless)
                .help(surface.visible ? "隠す" : "表示する")
                Circle()
                    .fill(Color(.sRGB, red: surface.color.r, green: surface.color.g, blue: surface.color.b))
                    .frame(width: 8, height: 8)
                    .help("ガイドの色")
                Text(surface.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(surface.visible ? .primary : .tertiary)
                Spacer(minLength: 0)
                Button { model.trigger(surface.id, column: nil) } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(.borderless)
                    .help("この投影レイヤーを消す（フェードアウト）")
            }
            HStack(spacing: 4) {
                Image(systemName: "circle.lefthalf.filled")
                    .foregroundStyle(.secondary)
                Slider(value: binding.opacity, in: 0...1)
                    .help("不透明度")
            }
        }
        .controlSize(.small)
        .padding(6)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.1))
        )
        .contentShape(Rectangle())
        .onTapGesture { model.selection = .surface(surface.id) }
        .contextMenu {
            Button("上へ（手前に）") { model.moveSurface(surface.id, up: true) }
            Button("下へ（奥に）") { model.moveSurface(surface.id, up: false) }
            Divider()
            Button("複製") {
                model.selection = .surface(surface.id)
                model.duplicateSelected()
            }
            Button("投影レイヤーを削除", role: .destructive) { model.delete(.surface(surface.id)) }
        }
    }
}

private struct ClipCell: View {
    @Environment(AppModel.self) private var model
    let surfaceID: UUID
    let column: Int
    @State private var dropTargeted = false

    var body: some View {
        let clip = model.surface(surfaceID)?.clip(at: column)
        let active = model.isActive(surfaceID, column)
        let selected = model.selection == .clip(surfaceID, column)

        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.black.opacity(clip == nil ? 0.12 : 0.7))
            if let clip {
                ClipThumbnail(clip: clip)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Text(model.title(of: clip))
                    .font(.caption2)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                    .padding(3)
            } else {
                // 空のマス: 押すと入れるものを選ぶメニューが出る
                Menu {
                    choices()
                } label: {
                    Image(systemName: "plus")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(borderColor(active: active, selected: selected),
                              lineWidth: active || selected || dropTargeted ? 3 : 1)
        }
        .overlay(alignment: .topTrailing) {
            if active {
                Image(systemName: "play.circle.fill")
                    .foregroundStyle(.white, .green)
                    .padding(4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.selection = .clip(surfaceID, column)
            if clip != nil { model.trigger(surfaceID, column: column) }
        }
        .modifier(ClipDragSource(
            payload: clip == nil ? nil : ClipDragPayload(surfaceID: surfaceID, column: column).string,
            title: clip.map { model.title(of: $0) } ?? ""
        ))
        .onDrop(of: [.fileURL, .utf8PlainText], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
        .contextMenu { menu(clip: clip) }
        .help(clip == nil ? "空のマス: ＋を押してファイルや素材を選ぶか、左の素材をドラッグ"
                          : "押すとこの素材に切り替える ・ ドラッグでほかのマスへ移す（Option を押しながらで複製）")
    }

    private func borderColor(active: Bool, selected: Bool) -> Color {
        if dropTargeted { return .yellow }
        if active { return .green }
        if selected { return .accentColor }
        return Color.secondary.opacity(0.3)
    }

    /// マスに入れるものの選択肢（空のマスの＋と右クリックで共用）。
    @ViewBuilder
    private func choices() -> some View {
        Button("ファイルを選ぶ…") { model.importMedia(to: .cell(surfaceID, column)) }
        if !model.project.media.isEmpty {
            Section("読み込んだ素材") {
                ForEach(model.project.media) { m in
                    Button {
                        model.putMedia(m.id, surfaceID: surfaceID, column: column)
                    } label: {
                        Label((m.name as NSString).deletingPathExtension,
                              systemImage: m.kind == .video ? "film" : "photo")
                    }
                }
            }
        }
        Section("ライブ入力") {
            LiveChoices(kind: .camera, surfaceID: surfaceID, column: column)
            LiveChoices(kind: .syphon, surfaceID: surfaceID, column: column)
        }
        Section("そのほか") {
            Button { set(.testPattern) } label: { Label("テストパターン", systemImage: "checkerboard.rectangle") }
            Button { set(.solidColor) } label: { Label("単色", systemImage: "square.fill") }
        }
    }

    @ViewBuilder
    private func menu(clip: Clip?) -> some View {
        choices()
        if clip != nil {
            Divider()
            Button("空にする", role: .destructive) { model.setClip(nil, surfaceID: surfaceID, column: column) }
        }
    }

    private func set(_ source: SourceKind) {
        var clip = model.surface(surfaceID)?.clip(at: column) ?? Clip()
        clip.source = source
        model.setClip(clip, surfaceID: surfaceID, column: column)
        model.selection = .clip(surfaceID, column)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        var urls: [URL] = []
        let group = DispatchGroup()
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { urls.append(url) } }
                    DispatchQueue.main.async { group.leave() }
                }
            } else if provider.canLoadObject(ofClass: NSString.self) {
                // ほかのマス（"wallmap-clip:…"）か、サイドバーの素材（ID の文字列）
                handled = true
                let copy = NSEvent.modifierFlags.contains(.option)
                _ = provider.loadObject(ofClass: NSString.self) { str, _ in
                    guard let s = str as? String else { return }
                    Task { @MainActor in
                        if let from = ClipDragPayload(string: s) {
                            model.moveClip(from: (from.surfaceID, from.column), to: (surfaceID, column), copy: copy)
                        } else if let id = UUID(uuidString: s) {
                            model.putMedia(id, surfaceID: surfaceID, column: column)
                        }
                    }
                }
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { model.addMedia(urls: urls, to: .cell(surfaceID, column)) }
        }
        return handled
    }
}

private struct ClipThumbnail: View {
    @Environment(AppModel.self) private var model
    let clip: Clip

    var body: some View {
        Group {
            switch clip.source {
            case .solidColor:
                Rectangle().fill(Color(.sRGB, red: clip.color.r, green: clip.color.g, blue: clip.color.b))
            case .testPattern:
                Image(systemName: "checkerboard.rectangle")
                    .font(.title)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .camera, .syphon:
                Image(systemName: clip.source.symbol)
                    .font(.title)
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.sRGB, red: 0.10, green: 0.16, blue: 0.24))
            case .media:
                if let item = model.project.mediaItem(clip.mediaID) {
                    if let image = model.thumbnails.images[item.id] {
                        // 埋める表示の画像は自分の大きさを枠より大きく申告するので、
                        // 枠の大きさの透明な面に重ねて切り抜く（マスからはみ出さないように）
                        Color.clear.overlay {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipped()
                    } else {
                        Image(systemName: item.kind == .video ? "film" : "photo")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .task(id: item.id) { await model.thumbnails.load(item) }
                    }
                } else {
                    Image(systemName: "questionmark.square.dashed")
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

/// Webカメラ・Syphon の入力を選ぶ小メニュー（マスの＋・右クリック・インスペクタで共用）。
struct LiveChoices: View {
    @Environment(AppModel.self) private var model
    let kind: SourceKind
    let surfaceID: UUID
    let column: Int

    var body: some View {
        let list = model.liveSources(kind)
        Menu {
            if list.isEmpty {
                Text(kind == .camera ? "カメラが見つかりません" : "Syphon で映像を出しているアプリがありません")
            }
            ForEach(list) { source in
                Button(source.name) { model.putLive(source, surfaceID: surfaceID, column: column) }
            }
        } label: {
            Label(kind.label, systemImage: kind.symbol)
        }
    }
}

extension SourceKind {
    /// 一覧やマスに出す記号
    var symbol: String {
        switch self {
        case .testPattern: "checkerboard.rectangle"
        case .solidColor: "square.fill"
        case .media: "film"
        case .camera: "web.camera"
        case .syphon: "point.3.connected.trianglepath.dotted"
        }
    }
}

/// マスをドラッグするときに運ぶ文字列（どの投影レイヤーの何列目か）。
struct ClipDragPayload: Equatable {
    static let prefix = "wallmap-clip:"
    let surfaceID: UUID
    let column: Int

    init(surfaceID: UUID, column: Int) {
        self.surfaceID = surfaceID
        self.column = column
    }

    init?(string: String) {
        guard string.hasPrefix(Self.prefix) else { return nil }
        let parts = string.dropFirst(Self.prefix.count).split(separator: ":")
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), let c = Int(parts[1]), c >= 0 else { return nil }
        surfaceID = id
        column = c
    }

    var string: String { "\(Self.prefix)\(surfaceID.uuidString):\(column)" }
}

/// 中身のあるマスだけをドラッグできるようにする。
private struct ClipDragSource: ViewModifier {
    let payload: String?
    let title: String

    func body(content: Content) -> some View {
        if let payload {
            content.draggable(payload) {
                Label(title, systemImage: "rectangle.on.rectangle")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            }
        } else {
            content
        }
    }
}
