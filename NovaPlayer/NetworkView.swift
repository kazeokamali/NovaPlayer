import SwiftUI

// Browsing is opt-in. Resolve published WebDAV services, then let the user
// review the suggested address before any directory request is sent.
final class DAVDiscovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    struct Result: Identifiable {
        let id: ObjectIdentifier
        let name: String
        let address: URL
    }

    @Published private(set) var results: [Result] = []
    @Published private(set) var searching = false
    @Published private(set) var status = ""
    private var browsers: [NetServiceBrowser] = []
    private var services: [NetService] = []
    private var timeout: Task<Void, Never>?

    func search() {
        stop()
        results = []
        searching = true
        status = "正在查找同一网络中的 WebDAV 服务…"
        for type in ["_webdav._tcp.", "_webdavs._tcp."] {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browsers.append(browser)
            browser.searchForServices(ofType: type, inDomain: "local.")
        }
        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        timeout?.cancel()
        for browser in browsers { browser.delegate = nil; browser.stop() }
        for service in services { service.delegate = nil; service.stop() }
        browsers.removeAll()
        services.removeAll()
        if searching {
            status = results.isEmpty ? "未找到广播服务。请检查本地网络权限，或手动输入目录地址。" : ""
        }
        searching = false
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard searching, services.count < 64 else { return }
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let ids = services.filter { $0.name == service.name && $0.type == service.type }.map(ObjectIdentifier.init)
        results.removeAll { ids.contains($0.id) }
        services.removeAll { ids.contains(ObjectIdentifier($0)) }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        status = "搜索不可用，请在「设置 → 隐私与安全性 → 本地网络」中允许 NovaPlayer。"
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard searching, services.contains(where: { $0 === sender }), let host = sender.hostName,
              (1...65535).contains(sender.port) else { return }
        var parts = URLComponents()
        parts.scheme = sender.type.hasPrefix("_webdavs.") ? "https" : "http"
        parts.host = host.hasSuffix(".") ? String(host.dropLast()) : host
        parts.port = sender.port
        parts.path = "/"
        if let txt = sender.txtRecordData(), let value = NetService.dictionary(fromTXTRecord: txt)["path"],
           let path = String(data: value, encoding: .utf8), path.hasPrefix("/") { parts.path = path }
        guard let address = parts.url, !results.contains(where: { $0.address == address }) else { return }
        results.append(Result(id: ObjectIdentifier(sender), name: sender.name, address: address))
    }
}

struct NetworkView: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var discovery = DAVDiscovery()
    @State private var kind: NetworkMedia.Kind = .stream
    @State private var input = ""
    @State private var name = ""
    @State private var issue: String?
    @State private var path: [URL] = []
    @FocusState private var focused: Bool

    private var source: NetworkMedia? { try? NetworkMedia(input, kind: kind) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Picker("网络来源", selection: $kind) {
                        ForEach(NetworkMedia.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    TextField(kind == .stream ? "https://…/video.mp4" : "https://nas.local/Movies/", text: $input,
                              axis: .vertical)
                        .lineLimit(1...4).keyboardType(.URL).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().focused($focused)
                    if let issue { Text(issue).foregroundStyle(.orange).font(.footnote) }
                    Button { open(input, kind: kind) } label: {
                        Label(kind == .stream ? "开始播放" : "浏览目录",
                              systemImage: kind == .stream ? "play.fill" : "folder.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 30)
                    }.buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(input.isEmpty)
                } footer: {
                    Text(kind == .stream
                         ? "支持 HTTP、HTTPS 视频直链、HLS 和 RTSP。请使用媒体地址，网页链接无法直接播放。网络播放不自动保存记录。"
                         : "只读浏览无需登录的 WebDAV 目录。可直接输入地址，也可搜索局域网中的服务。")
                }
                if kind == .webDAV {
                    Section("局域网") {
                        Button {
                            focused = false
                            if discovery.searching { discovery.stop() } else { discovery.search() }
                        } label: {
                            HStack {
                                Label(discovery.searching ? "停止搜索" : "查找附近的 WebDAV 服务",
                                      systemImage: "antenna.radiowaves.left.and.right")
                                Spacer()
                                if discovery.searching { ProgressView() }
                            }
                        }
                        ForEach(discovery.results) { result in
                            Button {
                                input = result.address.absoluteString
                                name = result.name
                                discovery.stop()
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(result.name)
                                    Text(result.address.absoluteString).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if !discovery.status.isEmpty {
                            Text(discovery.status).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if let source {
                    Section {
                        if source.canSave {
                            TextField("收藏名称（可选）", text: $name)
                            Button("收藏这个地址", systemImage: "star") {
                                focused = false
                                model.favorite(source, name: name)
                                name = ""
                                input = ""
                            }
                        } else {
                            Text("链接含查询参数，可能带有访问令牌，仅限本次播放。").font(.footnote)
                        }
                    } footer: {
                        if source.canSave { Text("收藏会将完整地址保存在本机，请勿收藏含密钥的链接。") }
                    }
                }
                if let favorites = model.library.networkFavorites, !favorites.isEmpty {
                    Section("已收藏") {
                        ForEach(favorites) { item in
                            HStack {
                                Button { open(item.url.absoluteString, kind: item.kind) } label: {
                                    Label {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.name).lineLimit(1)
                                            Text(item.url.host ?? "").font(.caption).foregroundStyle(.secondary)
                                        }
                                    } icon: { Image(systemName: item.kind == .webDAV ? "folder" : "globe") }
                                }.buttonStyle(.plain)
                                Spacer()
                                Menu {
                                    Button("填入地址", systemImage: "pencil") {
                                        kind = item.kind
                                        input = item.url.absoluteString
                                        name = item.name
                                    }
                                    Button("取消收藏", systemImage: "star.slash", role: .destructive) {
                                        model.removeFavorite(item.id)
                                    }
                                } label: { Image(systemName: "ellipsis").frame(width: 42, height: 42) }
                            }
                        }
                    }
                }
                Section {
                    DisclosureGroup("如何打开电脑或 NAS 的 SMB 共享？") {
                        Text("在 iPhone「文件」里打开「浏览 → … → 连接服务器」，输入 smb://电脑地址 并登录。再回到 NovaPlayer 首页，点「打开视频」或「添加文件夹」，从「浏览」中选择共享内容。可选范围取决于文件提供方。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("网络播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .navigationDestination(for: URL.self) { directory in
                DAVDirectory(directory: directory) { item in
                    open(item.url.absoluteString, kind: item.folder ? .webDAV : .stream)
                }
            }
            .onChange(of: input) { _, _ in issue = nil }
            .onChange(of: kind) { _, _ in issue = nil; discovery.stop() }
        }
        .onDisappear { discovery.stop() }
    }

    private func open(_ raw: String, kind: NetworkMedia.Kind) {
        focused = false
        do {
            let source = try NetworkMedia(raw, kind: kind)
            discovery.stop()
            if kind == .webDAV { path.append(source.url) }
            else {
                dismiss()
                model.openStream(source)
            }
        } catch { issue = error.localizedDescription }
    }
}

private struct DAVDirectory: View {
    let directory: URL
    let select: (DAVEntry) -> Void
    @State private var entries: [DAVEntry]?
    @State private var issue: String?
    @State private var reload = UUID()

    var body: some View {
        Group {
            if let issue {
                ContentUnavailableView {
                    Label("无法浏览目录", systemImage: "wifi.exclamationmark")
                } description: { Text(issue) } actions: { Button("重试") { reload = UUID() } }
            } else if let entries {
                if entries.isEmpty {
                    ContentUnavailableView("没有可播放的视频", systemImage: "film")
                } else {
                    List(entries) { item in
                        Button { select(item) } label: {
                            HStack {
                                Image(systemName: item.folder ? "folder.fill" : "play.circle").foregroundStyle(.mint)
                                Text(item.name).foregroundStyle(.primary).lineLimit(2)
                                Spacer()
                                if item.folder { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                            }.frame(minHeight: 38)
                        }
                    }
                }
            } else { ProgressView("正在读取目录…") }
        }
        .navigationTitle(directory.lastPathComponent == "/" ? (directory.host ?? "WebDAV") : directory.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("刷新", systemImage: "arrow.clockwise") { reload = UUID() } }
        .task(id: reload) {
            entries = nil
            issue = nil
            do {
                let result = try await DAVClient().list(directory)
                if !Task.isCancelled { entries = result }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}
