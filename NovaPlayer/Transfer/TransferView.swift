import SwiftUI
import UIKit

@MainActor
final class TransferSession: ObservableObject {
    @Published private(set) var address = ""
    @Published private(set) var code = ""
    @Published private(set) var status = "正在开启…"
    @Published private(set) var active = false
    @Published private(set) var current: (name: String, bytes: Int64, total: Int64)?
    @Published private(set) var saved: [String] = []
    private var receiver: WiFiReceiver?
    private var generation = 0

    func start() {
        guard receiver == nil else { return }
        guard let ip = WiFiReceiver.wifiAddress() else {
            status = "请连接有 IPv4 地址的 Wi-Fi，再点重新开启。"
            return
        }
        let id = generation
        do {
            let server = try WiFiReceiver(address: ip) { [weak self] event in
                Task { @MainActor in
                    guard let self, self.generation == id else { return }
                    self.update(event)
                }
            }
            receiver = server
            status = "正在开启…"
            active = true
            server.start()
        } catch {
            status = "暂时无法开启，请检查 Wi-Fi 后重试。"
        }
    }

    func stop(_ reason: String = "接收已关闭。") {
        generation &+= 1
        receiver?.stop()
        receiver = nil
        address = ""
        code = ""
        active = false
        current = nil
        status = reason
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func update(_ event: WiFiReceiver.Event) {
        guard let receiver else { return }
        switch event {
        case .ready:
            address = "http://" + receiver.authority
            code = receiver.code
            status = "等待电脑连接"
            UIApplication.shared.isIdleTimerDisabled = true
        case .paired: status = "电脑已连接，可以传入文件"
        case let .receiving(name, bytes, total):
            status = "正在接收"
            current = (name, bytes, total)
        case .saved(let name):
            saved.insert(name, at: 0)
            current = nil
            status = "已接收 \(saved.count) 个文件"
        case .interrupted(let message):
            current = nil
            status = message
        case .stopped(let message): stop(message)
        }
    }
}

struct TransferView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var session = TransferSession()
    @State private var confirmStop = false
    @State private var showFiles = false
    let openFiles: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer").font(.title2)
                        Image(systemName: "arrow.right").font(.caption)
                        Image(systemName: "iphone").font(.title2)
                        Text(session.status).font(.subheadline.weight(.medium))
                    }.foregroundStyle(.mint)
                    if !session.address.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("1   电脑和手机连接同一局域网，在电脑浏览器输入").font(.subheadline)
                            Text(session.address)
                                .font(.system(.title3, design: .monospaced).bold())
                                .lineLimit(1).minimumScaleFactor(0.65).textSelection(.enabled)
                            Divider()
                            Text("2   输入本次配对码，拖入视频、字幕或音轨").font(.subheadline)
                            Text(session.code).font(.system(size: 36, weight: .bold, design: .rounded))
                                .monospacedDigit().tracking(6).foregroundStyle(.mint)
                                .accessibilityLabel(session.code.map(String.init).joined(separator: " "))
                        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.white.opacity(0.07), in: .rect(cornerRadius: 18))
                    }
                    if let file = session.current {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(file.name).font(.headline).lineLimit(2).truncationMode(.middle)
                            ProgressView(value: Double(file.bytes) / Double(file.total))
                            Text("\(MediaReport.bytes(file.bytes)) / \(MediaReport.bytes(file.total))")
                                .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("请保持此页打开。仅在可信网络使用，局域网 HTTP 传输未加密。退出此页、切到后台或闲置 15 分钟会关闭接收。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !session.active {
                        Button("重新开启") { session.start() }
                            .buttonStyle(.borderedProminent).foregroundStyle(.black)
                    }
                    if !session.saved.isEmpty {
                        Button { finish(open: true) } label: {
                            Label("查看本机视频", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 34)
                        }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                        Text("已保存到“文件 → NovaPlayer”").font(.subheadline.bold())
                        ForEach(session.saved, id: \.self) { name in
                            Label(name, systemImage: "checkmark.circle").font(.subheadline)
                                .lineLimit(2).truncationMode(.middle)
                        }
                    }
                }.padding(20).frame(maxWidth: 580, alignment: .leading).frame(maxWidth: .infinity)
            }
            .navigationTitle("电脑传片").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(session.active ? "结束" : "完成") { finish(open: false) }
                }
            }
        }
        .interactiveDismissDisabled(session.current != nil)
        .onAppear { session.start() }
        .onDisappear { session.stop() }
        .onChange(of: phase) { _, value in
            if value == .background { session.stop("已切到后台，接收已关闭。未传完的文件需要重传。") }
            if value == .active && session.active { UIApplication.shared.isIdleTimerDisabled = true }
        }
        .confirmationDialog("文件还没传完，结束接收？", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("停止并丢弃未完成的文件", role: .destructive) { close() }
            Button("继续接收", role: .cancel) {}
        }
    }

    private func finish(open: Bool) {
        showFiles = open
        if session.current == nil { close() }
        else { confirmStop = true }
    }

    private func close() {
        session.stop()
        if showFiles { openFiles() }
        dismiss()
    }
}
