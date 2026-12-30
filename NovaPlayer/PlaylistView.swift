import SwiftUI

struct PlaylistView: View {
    @ObservedObject var model: PlayerModel
    let addFiles: () -> Void
    var selected: () -> Void = {}
    @State private var confirmClear = false

    private var items: [PlaylistItem] { model.playlist.items }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: addFiles) {
                    Label("添加视频", systemImage: "plus.circle.fill").foregroundStyle(.mint)
                }
                Spacer()
                Menu {
                    ForEach(PlayOrder.allCases, id: \.self) { order in
                        Button { model.setOrder(order) } label: {
                            Label(order.rawValue, systemImage: order == model.playlist.order ? "checkmark" : order.symbol)
                        }
                    }
                } label: {
                    Label(model.playlist.order.rawValue, systemImage: model.playlist.order.symbol)
                        .font(.subheadline).foregroundStyle(.mint)
                }
            }.frame(minHeight: 40)
            if model.currentKey != nil && !model.isNetwork {
                if model.listIndex == nil || !model.playingList {
                    Button { model.includeCurrent() } label: {
                        Label(model.listIndex == nil ? "将当前视频加入列表" : "从当前视频开始连播",
                              systemImage: "text.badge.plus")
                    }.buttonStyle(.bordered)
                }
                if let index = model.listIndex {
                    HStack {
                        Button { playNeighbor(-1) } label: { Image(systemName: "backward.end.fill") }
                            .disabled(model.neighbor(-1) == nil).accessibilityLabel("上一部")
                        Spacer()
                        Text("第 \(index + 1) / \(items.count) 部").monospacedDigit().font(.footnote)
                        Spacer()
                        Button { playNeighbor(1) } label: { Image(systemName: "forward.end.fill") }
                            .disabled(model.neighbor(1) == nil).accessibilityLabel("下一部")
                    }.buttonStyle(.bordered)
                }
            }
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list").font(.title).foregroundStyle(.mint)
                    Text("列表还是空的").font(.headline)
                    Text("可以一次选择多个视频，也可以从最近播放或文件夹添加。")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("加入两部测试片") {
                        let urls = ["Tracks.mkv", "Pattern.mp4"].compactMap {
                            Bundle.main.url(forResource: $0, withExtension: nil)
                        }
                        model.enqueueFiles(urls)
                    }.buttonStyle(.bordered)
                }.padding(.vertical, 16).frame(maxWidth: .infinity)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    playlistRow(item, index: index)
                    Divider()
                }
                Button("清空播放列表", role: .destructive) { confirmClear = true }
                    .font(.subheadline).frame(maxWidth: .infinity, minHeight: 40)
                    .confirmationDialog("清空播放列表？", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("清空列表", role: .destructive) { model.clearPlaylist() }
                        Button("取消", role: .cancel) {}
                    } message: { Text("视频文件、观看记录和书签都会保留。") }
            }
        }
    }

    private func playNeighbor(_ delta: Int) {
        guard let item = model.neighbor(delta) else { return }
        model.playItem(item)
        selected()
    }

    private func playlistRow(_ item: PlaylistItem, index: Int) -> some View {
        let current = item.key == model.currentKey
        return HStack(spacing: 8) {
            Button {
                model.playItem(item)
                selected()
            } label: {
                HStack(spacing: 10) {
                    Group {
                        if current { Image(systemName: "play.fill") }
                        else { Text("\(index + 1)").monospacedDigit() }
                    }.font(.footnote.bold()).foregroundStyle(.mint).frame(minWidth: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.subheadline.bold()).foregroundStyle(current ? Color.mint : .primary)
                        Text(item.location).font(.caption).foregroundStyle(.secondary)
                    }.lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle()).frame(minHeight: 46)
            }.buttonStyle(.plain)
            Menu {
                Button("移到最前", systemImage: "arrow.up.to.line") { model.moveItem(item.key, by: -index) }
                    .disabled(index == 0)
                Button("上移", systemImage: "arrow.up") { model.moveItem(item.key, by: -1) }.disabled(index == 0)
                Button("下移", systemImage: "arrow.down") { model.moveItem(item.key, by: 1) }
                    .disabled(index == items.count - 1)
                Button("移出列表", systemImage: "minus.circle", role: .destructive) { model.removeItem(item.key) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("管理 \(item.name)")
        }
    }
}

struct NavigationPointsView: View {
    @ObservedObject var model: PlayerModel
    let selected: () -> Void
    @State private var editing: VideoMark?
    @State private var name = ""

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Button { model.addMark() } label: {
                Label("在 \(PlaybackState.clock(model.state.elapsed)) 添加书签", systemImage: "bookmark.fill")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }.buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(!model.state.canSeek)
            Text(model.isNetwork ? "本次播放的书签" : "我的书签").font(.headline)
            if model.isNetwork { Text("退出此网络视频后将清除书签。").font(.caption).foregroundStyle(.secondary) }
            if model.marks.isEmpty {
                Text("标记想重看的片段，可以为书签命名。").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(model.marks) { mark in
                HStack {
                    point(mark.name, time: mark.time, active: false)
                    Menu {
                        Button("修改名称", systemImage: "pencil") { name = mark.name; editing = mark }
                        Button("删除书签", systemImage: "trash", role: .destructive) { model.deleteMark(mark.id) }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 40, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("管理书签 \(mark.name)")
                }
            }
            Divider()
            Text("视频章节").font(.headline)
            if model.state.chapters.isEmpty {
                Text("本片没有可用章节，仍可手动添加书签。").font(.footnote).foregroundStyle(.secondary)
            }
            let current = model.state.chapters.last { $0.time <= model.state.elapsed }?.id
            ForEach(model.state.chapters) { chapter in
                point(chapter.name, time: chapter.time, active: current == chapter.id)
            }
        }
        .alert("书签名称", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }),
               presenting: editing) { mark in
            TextField("例如 安装步骤", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { model.renameMark(mark.id, to: name) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func point(_ title: String, time: Double, active: Bool) -> some View {
        Button { model.jump(to: time); selected() } label: {
            HStack {
                Text(PlaybackState.clock(time)).font(.footnote.monospacedDigit()).foregroundStyle(.mint)
                Text(title).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if active { Image(systemName: "play.fill").font(.caption).foregroundStyle(.mint) }
            }.frame(minHeight: 38).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!model.state.canSeek && model.state.phase != .ended)
    }
}
