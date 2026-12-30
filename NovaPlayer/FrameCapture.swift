import SwiftUI
import Photos
import ImageIO

struct CapturedFrame: Identifiable {
    let url: URL
    let time: Double
    let width: Int
    let height: Int
    var id: URL { url }

    static func destination() -> URL {
        URL.temporaryDirectory.appendingPathComponent("NovaPlayer-\(UUID().uuidString).png")
    }

    // VLCKit writes asynchronously. Never offer an incomplete PNG to Photos or ShareLink.
    static func read(_ url: URL, time: Double) async -> CapturedFrame? {
        for _ in 0..<60 {
            if Task.isCancelled { break }
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               CGImageSourceGetStatus(source) == .statusComplete,
               CGImageSourceGetCount(source) == 1,
               let attributes = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = attributes[kCGImagePropertyPixelWidth] as? Int,
               let height = attributes[kCGImagePropertyPixelHeight] as? Int,
               width > 0, height > 0 {
                return CapturedFrame(url: url, time: time, width: width, height: height)
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        try? FileManager.default.removeItem(at: url)
        return nil
    }

    func preview() async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1280,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct CapturePreview: View {
    let frame: CapturedFrame
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var saving = false
    @State private var saved = false
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Group {
                    if let image { Image(uiImage: image).resizable().scaledToFit() }
                    else { ProgressView() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                Text("\(frame.width) × \(frame.height)   ·   PNG   ·   \(PlaybackState.clock(frame.time))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button { Task { await save() } } label: {
                        Label(saved ? "已保存" : "存入相册", systemImage: saved ? "checkmark" : "square.and.arrow.down")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }.buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(saving || saved)
                    ShareLink(item: frame.url) {
                        Label("分享", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 34)
                    }.buttonStyle(.bordered)
                }
                if let issue { Text(issue).font(.footnote).foregroundStyle(.orange) }
            }
            .padding().navigationTitle("视频截图").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(saving) }
            .interactiveDismissDisabled(saving)
            .task { image = await frame.preview() }
        }
    }

    @MainActor private func save() async {
        guard !saving, !saved else { return }
        saving = true
        defer { saving = false }
        issue = nil
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            issue = "未获相册添加权限。可以在系统设置中允许，或通过分享存到「文件」。"
            return
        }
        let url = frame.url
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
            }
            saved = true
        } catch { issue = "保存失败，请检查可用存储空间，或尝试分享。" }
    }
}
