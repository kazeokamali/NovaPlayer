import SwiftUI

struct TranscriptView: View {
    let source: SubtitleSource
    let position: Double
    let delay: Int
    let duration: Double
    let canSeek: Bool
    let jump: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var cues: [SubtitleCue] = []
    @State private var query = ""
    @State private var issue: String?

    private var results: [SubtitleCue] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? cues : cues.filter { $0.text.localizedCaseInsensitiveContains(term) }
    }

    private var current: Int? {
        let time = position - Double(delay) / 1000
        return cues.last(where: { $0.start <= time })?.id ?? cues.first?.id
    }

    var body: some View {
        NavigationStack {
            Group {
                if let issue {
                    ContentUnavailableView("无法读取台词", systemImage: "text.bubble", description: Text(issue))
                } else if cues.isEmpty {
                    ProgressView("正在读取台词…")
                } else {
                    timeline
                }
            }
            .navigationTitle("搜索台词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .task {
            do {
                let file = source.prepared?.file ?? source.file
                let rows = try await Task.detached(priority: .userInitiated) { try SubtitleCue.read(file) }.value
                if !Task.isCancelled { cues = rows }
            } catch { issue = error.localizedDescription }
        }
    }

    private var timeline: some View {
        let matches = results
        let selectedID = current
        return ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(source.name).lineLimit(1).truncationMode(.middle)
                        Text(canSeek ? "\(matches.count) 条 · 点台词跳转，已计入字幕延迟" : "\(matches.count) 条 · 当前视频无法跳转")
                            .foregroundStyle(.secondary)
                    }.font(.caption)
                    Spacer()
                    if let selectedID, query.isEmpty {
                        Button("当前位置", systemImage: "scope") {
                            withAnimation { proxy.scrollTo(selectedID, anchor: .center) }
                        }.font(.footnote).fixedSize()
                    }
                }.padding(.horizontal).padding(.vertical, 10)
                List(matches) { cue in
                    let time = cue.target(delayMS: delay)
                    Button {
                        jump(time)
                        dismiss()
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text(PlaybackState.clock(time)).monospacedDigit().font(.footnote).foregroundStyle(.mint)
                            Text(cue.text).multilineTextAlignment(.leading).foregroundStyle(.primary)
                        }.frame(maxWidth: .infinity, minHeight: 38, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSeek || time >= duration)
                    .listRowBackground(selectedID == cue.id ? Color.mint.opacity(0.16) : Color.clear)
                    .id(cue.id)
                }
                .listStyle(.plain)
                .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
                .scrollDismissesKeyboard(.immediately)
                .onAppear { if let selectedID { proxy.scrollTo(selectedID, anchor: .center) } }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "输入台词关键词")
    }
}

struct SubtitleActions: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        if model.loadingSubtitle {
            Label("正在加载字幕…", systemImage: "clock").foregroundStyle(.secondary)
        }
        if model.activeSubtitle?.allowsSearch == true {
            Button { model.showTranscript() } label: {
                Label("搜索台词", systemImage: "text.magnifyingglass")
            }
        }
        if !model.subtitleFiles.isEmpty {
            Menu {
                ForEach(model.subtitleFiles, id: \.self) { name in
                    Button { model.chooseSibling(name) } label: {
                        if model.activeSubtitle?.name == name { Label(name, systemImage: "checkmark") }
                        else { Text(name) }
                    }
                }
            } label: {
                Label("同名字幕（\(model.subtitleFiles.count)）", systemImage: "folder")
            }.disabled(model.loadingSubtitle)
        }
    }
}
