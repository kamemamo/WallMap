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
            HStack(spacing: 10) {
                Text("クリップ")
                    .font(.headline)
                Text("マスを押すと切り替え ・ 列の ▶︎ で全部一斉 ・ 左の素材をマスへドラッグ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button { model.stopAll() } label: { Label("全部消す", systemImage: "stop.fill") }
                    .help("すべての投影レイヤーをフェードアウトする")
                Button { model.addSurface() } label: { Label("投影レイヤー", systemImage: "plus") }
                    .help("投影レイヤーを追加（⌘T）")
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
                    if model.project.surfaces.isEmpty {
                        Text("「＋ 投影レイヤー」で行を作り、素材をマスへドラッグしてください")
                            .foregroundStyle(.secondary)
                            .padding(8)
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
                Image(systemName: "plus")
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .onDrop(of: [.fileURL, .utf8PlainText], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
        .contextMenu { menu(clip: clip) }
        .help(clip == nil ? "空のマス: 左の素材をドラッグするか、右クリックで選ぶ" : "押すとこの素材に切り替える")
    }

    private func borderColor(active: Bool, selected: Bool) -> Color {
        if dropTargeted { return .yellow }
        if active { return .green }
        if selected { return .accentColor }
        return Color.secondary.opacity(0.3)
    }

    @ViewBuilder
    private func menu(clip: Clip?) -> some View {
        if !model.project.media.isEmpty {
            Menu("素材を入れる") {
                ForEach(model.project.media) { m in
                    Button(m.name) { model.putMedia(m.id, surfaceID: surfaceID, column: column) }
                }
            }
        }
        Button("動画・画像を読み込んで入れる…") { model.importMedia(to: .cell(surfaceID, column)) }
        Button("テストパターンにする") { set(.testPattern) }
        Button("単色にする") { set(.solidColor) }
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
                // サイドバーのメディア（ID の文字列）
                handled = true
                _ = provider.loadObject(ofClass: NSString.self) { str, _ in
                    guard let s = str as? String, let id = UUID(uuidString: s) else { return }
                    Task { @MainActor in model.putMedia(id, surfaceID: surfaceID, column: column) }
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
