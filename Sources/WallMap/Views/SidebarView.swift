import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section {
                ForEach(model.project.surfaces.reversed()) { s in
                    ItemRow(name: s.name, icon: "square.on.square", visible: s.visible) {
                        model.toggleVisible(.surface(s.id))
                    }
                    .tag(Selection.surface(s.id))
                    .contextMenu { itemMenu(.surface(s.id)) }
                }
                .onMove { model.moveSurfacesFrontFirst(from: $0, to: $1) }
            } header: {
                Text("投影レイヤー（上ほど手前）")
            }

            Section("マスク") {
                ForEach(model.project.masks) { m in
                    ItemRow(name: m.name + (m.inverted ? "（反転）" : "") + targetLabel(m), icon: "rectangle.dashed",
                            visible: m.visible) {
                        model.toggleVisible(.mask(m.id))
                    }
                    .tag(Selection.mask(m.id))
                    .contextMenu { itemMenu(.mask(m.id)) }
                }
                .onMove { model.moveMasks(from: $0, to: $1) }
            }

            Section {
                if model.project.media.isEmpty {
                    Text("動画・画像をここへドロップ、または ⌘I で読み込み")
                        .foregroundStyle(.tertiary)
                }
                ForEach(model.project.media) { m in
                    HStack(spacing: 8) {
                        MediaThumbnail(item: m)
                            .frame(width: 44, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 1) {
                            Text((m.name as NSString).deletingPathExtension)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(detail(m))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if m.kind == .video {
                            Button { model.toggleMute(m.id) } label: {
                                Image(systemName: m.muted ? "speaker.slash" : "speaker.wave.2")
                            }
                            .buttonStyle(.borderless)
                            .help(m.muted ? "音を出す" : "消音")
                        }
                    }
                    .draggable(m.id.uuidString)
                    .help("グリッドのマスへドラッグして入れられます")
                    .contextMenu {
                        if case .clip(let surfaceID, let column) = model.selection {
                            Button("選んでいるマスに入れる") { model.putMedia(m.id, surfaceID: surfaceID, column: column) }
                            Divider()
                        }
                        Button("同じ比率の投影レイヤーを作る") { model.addSurfaceMatching(m.id) }
                        if m.kind == .video {
                            Button("頭から再生") { model.renderer.media.restart(m.id) }
                        }
                        Button("Finder で表示") {
                            NSWorkspace.shared.activateFileViewerSelecting([m.url])
                        }
                        Divider()
                        Button("削除", role: .destructive) { model.removeMedia(m.id) }
                    }
                }
            } header: {
                Text("素材（マスへドラッグ）")
            }
        }
        // 一覧で投影レイヤーかマスクを選んで Delete で消す
        .onDeleteCommand { model.deleteSelectedLayer() }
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

    /// 選んだ投影レイヤーだけに効くマスクなら、その名前（2つ以上なら数）を添える。
    private func targetLabel(_ m: MaskShape) -> String {
        guard !m.allSurfaces else { return "" }
        let names = model.project.surfaces.filter { m.surfaceIDs.contains($0.id) }.map(\.name)
        switch names.count {
        case 0: return " → なし"
        case 1: return " → \(names[0])"
        default: return " → \(names.count)つ"
        }
    }

    private func detail(_ m: MediaItem) -> String {
        let kind = m.kind == .video ? "動画" : "画像"
        guard let w = m.width, let h = m.height else { return kind }
        return "\(kind) ・ \(Int(w))×\(Int(h))"
    }

    @ViewBuilder
    private func itemMenu(_ sel: Selection) -> some View {
        Button("複製") {
            model.selection = sel
            model.duplicateSelected()
        }
        Divider()
        Button("削除", role: .destructive) { model.delete(sel) }
    }
}

private struct ItemRow: View {
    let name: String
    let icon: String
    let visible: Bool
    let toggle: () -> Void

    var body: some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            Text(name)
                .lineLimit(1)
                .foregroundStyle(visible ? .primary : .tertiary)
            Spacer()
            Button(action: toggle) {
                Image(systemName: visible ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .help(visible ? "隠す" : "表示する")
        }
    }
}

/// 素材一覧の小さなサムネイル。
private struct MediaThumbnail: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
            if let image = model.thumbnails.images[item.id] {
                Color.clear.overlay {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
            } else {
                Image(systemName: item.kind == .video ? "film" : "photo")
                    .foregroundStyle(.white.opacity(0.6))
                    .task(id: item.id) { await model.thumbnails.load(item) }
            }
        }
    }
}
