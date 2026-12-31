import SwiftUI
import AVFoundation

// Only ask for a frame when the user has already opened a local video.
// Browsing history must never mount a drive or start a cloud download.
enum Cover {
    static func url(_ id: UUID) -> URL {
        URL.cachesDirectory.appendingPathComponent("nova-\(id.uuidString).jpg")
    }

    static func remove(_ id: UUID) { try? FileManager.default.removeItem(at: url(id)) }

    static func generate(for id: UUID, file: OpenFile) {
        let output = url(id)
        guard !FileManager.default.fileExists(atPath: output.path) else { return }
        Task.detached(priority: .utility) {
            defer { withExtendedLifetime(file) {} }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 180)
            guard let frame = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)),
                  let data = UIImage(cgImage: frame.image).jpegData(compressionQuality: 0.76) else { return }
            try? data.write(to: output, options: .atomic)
        }
    }
}

struct LibraryView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var model: PlayerModel
    let choose: (ImportKind) -> Void
    private enum Section { case recent, playlist, bookmarks, places }
    @State private var section: Section = .recent
    @State private var showingSettings = false
    @State private var showingTransfer = false
    @State private var openReceivedFiles = false
    @State private var historyFilter = HistoryFilter.all
    @State private var historyOrder = HistoryOrder.recent
    @State private var directorySearch = ""
    @State private var deleting: Movie?
    @State private var editing: Place?
    @State private var alias = ""
    @State private var filter: String?
    @State private var query = ""

    private var movies: [Movie] {
        model.library.history(matching: query, folder: filter, filter: historyFilter, order: historyOrder)
    }

    private func parent(_ movie: Movie) -> String { (movie.key as NSString).deletingLastPathComponent }

    private var recentLocations: [Movie] {
        var paths = Set(model.library.places.map(\.path))
        return model.library.movies.filter { !$0.sample && paths.insert(parent($0)).inserted }
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.04, green: 0.16, blue: 0.18), Color(white: 0.035)],
                           startPoint: .topLeading, endPoint: .center).ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let listing = model.directory {
                        folderContents(listing)
                    } else {
                        header
                        if let filter {
                            Button { self.filter = nil; section = .places } label: {
                                Label("位置  /  " + (filter as NSString).lastPathComponent, systemImage: "chevron.left")
                            }
                            Text("仅显示已打开的视频。要浏览其他文件，请添加这个文件夹。")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Picker("资料库", selection: $section) {
                                Text("最近播放").tag(Section.recent)
                                Text("播放列表").tag(Section.playlist)
                                Text("书签").tag(Section.bookmarks)
                                Text("位置").tag(Section.places)
                            }.pickerStyle(.segmented)
                        }
                        if filter != nil || section == .recent { recent }
                        else if section == .places { locations }
                        else if section == .bookmarks { SavedMarksView(model: model) }
                        else { PlaylistView(model: model, addFiles: { choose(.enqueue) }) }
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 16)
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .sheet(isPresented: $showingTransfer, onDismiss: {
            if openReceivedFiles {
                openReceivedFiles = false
                section = .places
                filter = nil
                model.open(URL.documentsDirectory, as: .folder)
            }
        }) {
            TransferView { openReceivedFiles = true }
        }
        .sheet(isPresented: $showingSettings) { SettingsView(model: model) }
        .onChange(of: filter) { _, _ in historyFilter = .all; query = "" }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, let listing = model.directory, listing.place.isDocumentsFolder {
                refresh(listing)
            }
        }
        .onChange(of: model.directory?.components) { _, _ in directorySearch = "" }
        .confirmationDialog("移除播放记录、收藏和本片书签？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { movie in
            Button("移除记录", role: .destructive) { model.removeMovie(movie) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("视频文件会保留。") }
        .alert("位置名称", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }),
               presenting: editing) { place in
            TextField("留空恢复原名", text: $alias)
            Button("取消", role: .cancel) {}
            Button("保存") { model.editPlace(place, alias: alias) }
        } message: { _ in Text("只修改资料库中的显示名称。") }
    }

    private var header: some View {
        Group {
            HStack {
                Image(systemName: "play.circle.fill").foregroundStyle(.mint).font(.title)
                Text("NovaPlayer").font(.title2.bold())
                Spacer()
                Menu {
                    Picker("再次打开视频时", selection: Binding(get: { model.library.mode }, set: model.setMode)) {
                        ForEach(ResumeMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                } label: {
                    Label(model.library.mode.rawValue, systemImage: "arrow.clockwise.circle")
                        .font(.subheadline).frame(minHeight: 44)
                }.accessibilityLabel("续播设置，\(model.library.mode.rawValue)")
                Button { showingSettings = true } label: {
                    Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel("设置")
            }
            HStack(spacing: 12) {
                Button { choose(.video) } label: {
                    Label("打开视频", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 34)
                }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                Button { choose(.folder) } label: {
                    Label("添加文件夹", systemImage: "folder.badge.plus").frame(maxWidth: .infinity, minHeight: 34)
                }.buttonStyle(.bordered)
            }.font(.subheadline.weight(.semibold)).minimumScaleFactor(0.8)
            HStack(spacing: 12) {
                Button { showingTransfer = true } label: {
                    Label("电脑传片", systemImage: "desktopcomputer").frame(maxWidth: .infinity, minHeight: 44)
                }.accessibilityIdentifier("library.transfer")
                Button { model.showNetwork() } label: {
                    Label("网络播放", systemImage: "globe").frame(maxWidth: .infinity, minHeight: 44)
                }
            }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    @ViewBuilder private var recent: some View {
        let results = movies
        if !model.library.movies.isEmpty || historyFilter != .all || !query.isEmpty {
            HStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索视频或位置", text: $query).autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("清除搜索")
                    }
                }.padding(10).background(.white.opacity(0.08), in: .rect(cornerRadius: 12))
                Menu {
                    Picker("显示", selection: $historyFilter) {
                        ForEach(HistoryFilter.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    Picker("排序", selection: $historyOrder) {
                        ForEach(HistoryOrder.allCases, id: \.self) { Text($0.rawValue) }
                    }
                } label: {
                    Label(historyFilter.rawValue, systemImage: "line.3.horizontal.decrease.circle")
                        .font(.subheadline).frame(minHeight: 44)
                }.accessibilityLabel("筛选和排序，\(historyFilter.rawValue)，\(historyOrder.rawValue)")
            }
        }
        if results.isEmpty {
            if query.isEmpty && historyFilter != .all {
                Button("没有符合条件的影片，显示全部") { historyFilter = .all }.frame(minHeight: 44)
            } else if query.isEmpty {
                ContentUnavailableView("暂无播放记录", systemImage: "clock.arrow.circlepath",
                                       description: Text("打开视频后，这里会记住文件位置和观看进度。"))
            } else { ContentUnavailableView.search(text: query) }
        }
        ForEach(results) { movie in
            HStack(spacing: 4) {
                Button { model.reopen(movie) } label: {
                    MovieRow(movie: movie, location: model.library.location(for: movie))
                }.buttonStyle(.plain)
                Menu {
                    Button(movie.favorite == true ? "取消收藏" : "收藏影片",
                           systemImage: movie.favorite == true ? "star.slash" : "star") { model.toggleFavorite(movie) }
                    if let time = movie.resumeTime {
                        Button("从 \(PlaybackState.clock(time)) 继续") { model.reopen(movie, mode: .resume) }
                    }
                    Menu("加入播放列表", systemImage: "text.badge.plus") {
                        ForEach(model.library.playlists) { list in
                            Button {
                                model.selectList(list.id)
                                model.enqueue(movie)
                                filter = nil
                                section = .playlist
                            } label: {
                                Label(list.name, systemImage: list.items.contains(where: { $0.key == movie.key })
                                      ? "checkmark" : "plus")
                            }
                        }
                    }
                    Button("从头开始") { model.reopen(movie, mode: .restart) }
                    if !movie.sample {
                        Button("查看所在位置", systemImage: "folder") { showLocation(movie) }
                        Button("重新定位文件", systemImage: "scope") { choose(.relocate(movie.id)) }
                    }
                    Divider()
                    Button("移除播放记录", systemImage: "trash", role: .destructive) {
                        if movie.favorite == true || movie.marks?.isEmpty == false { deleting = movie }
                        else { model.removeMovie(movie) }
                    }
                } label: { more }.accessibilityLabel("管理 \(movie.name)")
            }
            Divider()
        }
    }

    private func showLocation(_ movie: Movie) {
        if let place = model.library.places.first(where: { $0.id == movie.folderID }),
           let relative = movie.relativePath {
            model.browse(place, components: relative.split(separator: "/").dropLast().map(String.init))
        } else if let place = model.library.places.first(where: { $0.path == parent(movie) }) {
            model.browse(place)
        } else {
            filter = parent(movie)
            query = ""
        }
    }

    @ViewBuilder private var locations: some View {
        Button { model.open(URL.documentsDirectory, as: .folder) } label: {
            locationRow("本机视频", "文件 › NovaPlayer", "iphone")
        }.buttonStyle(.plain)
        Divider()
        let places = model.library.orderedPlaces.filter { !$0.isDocumentsFolder }
        if places.isEmpty && recentLocations.isEmpty {
            ContentUnavailableView("还没有保存的位置", systemImage: "folder",
                                   description: Text("添加文件夹即可浏览其中的视频，并为常用位置命名、置顶。"))
        }
        if !places.isEmpty { Text("已授权文件夹").font(.headline) }
        ForEach(places) { place in
            HStack {
                Button { model.browse(place) } label: {
                    locationRow(place.name, MediaLibrary.displayPath(URL(fileURLWithPath: place.path)),
                                place.pinned ? "pin.fill" : "folder.fill")
                }.buttonStyle(.plain)
                Menu {
                    Button(place.pinned ? "取消置顶" : "置顶", systemImage: "pin") {
                        model.editPlace(place, togglePin: true)
                    }
                    Button("修改名称", systemImage: "pencil") { alias = place.alias; editing = place }
                    Button("移除位置", systemImage: "minus.circle", role: .destructive) { model.removePlace(place) }
                } label: { more }.accessibilityLabel("管理位置 \(place.name)")
            }
            Divider()
        }
        if !recentLocations.isEmpty {
            Text("最近位置").font(.headline)
            ForEach(recentLocations) { movie in
                Button { filter = parent(movie); query = "" } label: {
                    locationRow(movie.location, "仅显示已打开的视频", "clock")
                }.buttonStyle(.plain)
            }
        }
    }

    private func locationRow(_ name: String, _ detail: String, _ icon: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(.mint).frame(width: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(2).truncationMode(.middle)
            Spacer()
        }.frame(minHeight: 48).contentShape(Rectangle())
    }

    private var more: some View {
        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private func refresh(_ listing: DirectoryListing) {
        model.browse(listing.place, components: listing.components, grant: listing.root)
    }

    @ViewBuilder private func folderContents(_ listing: DirectoryListing) -> some View {
        HStack {
            Button {
                if listing.components.isEmpty { model.directory = nil; section = .places; filter = nil }
                else { model.browse(listing.place, components: Array(listing.components.dropLast()), grant: listing.root) }
            } label: { Label("返回", systemImage: "chevron.left") }
            Spacer()
            Button { refresh(listing) } label: {
                Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
            }.accessibilityLabel("刷新").accessibilityIdentifier("library.refresh").disabled(model.busy)
            Button("资料库") { model.directory = nil; filter = nil }
        }.frame(minHeight: 44)
        Text(([listing.place.name] + listing.components).joined(separator: " › ")).font(.title3.bold())
            .accessibilityIdentifier("library.folder.title")
        if listing.entries.contains(where: { !$0.directory }) {
            Menu {
                ForEach(model.library.playlists) { list in
                    Button(list.name) {
                        model.selectList(list.id)
                        section = .playlist
                        filter = nil
                        model.enqueueDirectory()
                    }
                }
            } label: {
                Label("本层视频加入播放列表", systemImage: "text.badge.plus").font(.subheadline)
            }.buttonStyle(.bordered)
        }
        if listing.entries.isEmpty {
            ContentUnavailableView("没有可播放的视频", systemImage: "film", description:
                listing.place.isDocumentsFolder ? Text("从电脑拷贝完成后，轻点右上方的刷新按钮。字幕和音轨请在播放时加载。") : nil)
        }
        if !listing.entries.isEmpty {
            TextField("在当前文件夹搜索", text: $directorySearch).textFieldStyle(.roundedBorder).autocorrectionDisabled()
        }
        let visible = listing.entries.filter { directorySearch.isEmpty || $0.name.localizedStandardContains(directorySearch) }
        if !listing.entries.isEmpty && visible.isEmpty && !directorySearch.isEmpty { ContentUnavailableView.search(text: directorySearch) }
        ForEach(visible) { entry in
            Button { model.select(entry) } label: {
                HStack(spacing: 14) {
                    Image(systemName: entry.directory ? "folder.fill" : "play.circle")
                        .foregroundStyle(.mint).font(.title3)
                    Text(entry.name).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.leading)
                    Spacer()
                    if entry.directory { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider()
        }
    }
}

private struct SavedMarksView: View {
    @ObservedObject var model: PlayerModel
    @State private var query = ""
    @State private var name = ""
    @State private var editing: MediaLibrary.SavedMark?
    @State private var deleting: MediaLibrary.SavedMark?

    var body: some View {
        let results = model.library.savedMarks(matching: query)
        LazyVStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索书签、影片或位置", text: $query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.accessibilityLabel("清除搜索")
                }
            }.padding(12).background(.white.opacity(0.07), in: .rect(cornerRadius: 12))
            if results.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("还没有书签", systemImage: "bookmark",
                        description: Text("播放本地视频时，点底部书签图标标记想重看的片段。"))
                } else { ContentUnavailableView.search(text: query) }
            } else {
                Text("\(results.count) 个书签 · 点按即可从标记处播放").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(results) { entry in
                HStack(spacing: 4) {
                    Button { model.openMark(entry) } label: {
                        HStack(spacing: 12) {
                            VStack(spacing: 6) {
                                Image(systemName: entry.mark.endTime == nil ? "bookmark.fill" : "repeat")
                                Text(PlaybackState.clock(entry.mark.time)).font(.caption.monospacedDigit())
                            }.frame(minWidth: 66, minHeight: 60).foregroundStyle(.mint)
                                .background(.mint.opacity(0.11), in: .rect(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.mark.name).font(.subheadline.bold()).lineLimit(2)
                                if entry.mark.endTime != nil {
                                    Text(entry.mark.timeLabel).font(.caption2.monospacedDigit()).foregroundStyle(.mint)
                                }
                                Text(entry.movie.name).font(.caption).lineLimit(1).truncationMode(.middle)
                                Text(model.library.location(for: entry.movie))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }.multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Menu {
                        Button("修改名称", systemImage: "pencil") { name = entry.mark.name; editing = entry }
                        Button("删除书签", systemImage: "trash", role: .destructive) { deleting = entry }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("管理书签 \(entry.mark.name)")
                }
                Divider()
            }
        }
        .alert("修改书签名称", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }),
               presenting: editing) { entry in
            TextField("书签名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { model.editSavedMark(entry, name: name) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("删除这个书签？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { entry in
            Button("删除书签", role: .destructive) { model.editSavedMark(entry, name: nil) }
            Button("取消", role: .cancel) {}
        } message: { entry in Text("\(entry.movie.name) · \(entry.mark.name)") }
    }
}

private struct MovieRow: View {
    let movie: Movie
    let location: String
    @State private var image: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Color.mint.opacity(0.12)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    VStack(spacing: 5) {
                        Image(systemName: "film").font(.title3)
                        Text((movie.name as NSString).pathExtension.uppercased()).font(.caption2.bold())
                    }.foregroundStyle(.mint)
                }
            }
            .frame(width: 88, height: 62).clipShape(.rect(cornerRadius: 9))
            .task(id: movie.id) { image = UIImage(contentsOfFile: Cover.url(movie.id).path) }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    if movie.favorite == true {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow).accessibilityLabel("已收藏")
                    }
                    Text(movie.name).font(.subheadline.bold()).lineLimit(1).truncationMode(.middle)
                }
                HStack(spacing: 6) {
                    Text(location).lineLimit(1).truncationMode(.middle)
                    if let marks = movie.marks, !marks.isEmpty {
                        Label("\(marks.count)", systemImage: "bookmark.fill").foregroundStyle(.mint).fixedSize()
                    }
                }.font(.caption).foregroundStyle(.secondary)
                ProgressView(value: min(1, movie.elapsed / max(1, movie.duration)))
                HStack {
                    Text(movie.finished ? "已看完" : "\(PlaybackState.clock(movie.elapsed)) / \(PlaybackState.clock(movie.duration))")
                    Spacer(minLength: 2)
                    Text(movie.lastPlayed, style: .relative).lineLimit(1)
                }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.contentShape(Rectangle())
    }
}
