import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section {
                ForEach(model.project.surfaces) { s in
                    ItemRow(name: s.name, icon: "square.on.square", visible: s.visible) {
                        model.toggleVisible(.surface(s.id))
                    }
                    .tag(Selection.surface(s.id))
                    .contextMenu { itemMenu(.surface(s.id)) }
                }
                .onMove { model.moveSurfaces(from: $0, to: $1) }
            } header: {
                Text("面（下ほど手前）")
            }

            Section("マスク") {
                ForEach(model.project.masks) { m in
                    ItemRow(name: m.name + (m.inverted ? "（反転）" : ""), icon: "rectangle.dashed",
                            visible: m.visible) {
                        model.toggleVisible(.mask(m.id))
                    }
                    .tag(Selection.mask(m.id))
                    .contextMenu { itemMenu(.mask(m.id)) }
                }
                .onMove { model.moveMasks(from: $0, to: $1) }
            }

            Section("メディア") {
                if model.project.media.isEmpty {
                    Text("動画・画像をドロップ")
                        .foregroundStyle(.tertiary)
                }
                ForEach(model.project.media) { m in
                    HStack {
                        Image(systemName: m.kind == .video ? "film" : "photo")
                            .foregroundStyle(.secondary)
                        Text(m.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if m.kind == .video {
                            Button { model.toggleMute(m.id) } label: {
                                Image(systemName: m.muted ? "speaker.slash" : "speaker.wave.2")
                            }
                            .buttonStyle(.borderless)
                            .help(m.muted ? "音を出す" : "消音")
                        }
                    }
                    .contextMenu {
                        if let name = model.selectedSurfaceName {
                            Button("「\(name)」に映す") { model.assignMediaToSelectedSurface(m.id) }
                            Divider()
                        }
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
            }
        }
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
