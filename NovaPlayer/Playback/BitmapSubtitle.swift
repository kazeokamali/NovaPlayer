import SwiftUI

// VobSub is opened via its index; the companion .sub contains DVD subpictures.
struct VobSubPair {
    let index: OpenFile
    let data: OpenFile
    init?(_ files: [OpenFile]) {
        guard let idx = files.first(where: { $0.url.pathExtension.lowercased() == "idx" }),
              let sub = files.first(where: { $0.url.pathExtension.lowercased() == "sub" }),
              idx.url.deletingPathExtension().standardizedFileURL == sub.url.deletingPathExtension().standardizedFileURL,
              idx.readable, sub.readable else { return nil }
        index = idx
        data = sub
    }
}

// Blu-ray SUP display sets. Keep compressed objects and only expand the visible
// display set. Limits apply to individual objects as well as the whole stream.
struct BitmapSubtitle {
    struct Object {
        let width: Int
        let height: Int
        var runs: [UInt8]
        var complete: Bool

        func image(palette: [UInt8: UInt32]) -> CGImage? {
            guard complete, width > 0, height > 0, width * height <= 8_388_608 else { return nil }
            var pixels = [UInt32](repeating: 0, count: width * height)
            var x = 0, y = 0, i = 0
            while i < runs.count && y < height {
                var color = runs[i]
                i += 1
                var count = 1
                if color == 0 {
                    guard i < runs.count else { return nil }
                    let flags = runs[i]
                    i += 1
                    if flags == 0 { x = 0; y += 1; continue }
                    count = Int(flags & 0x3f)
                    if flags & 0x40 != 0 {
                        guard i < runs.count else { return nil }
                        count = count * 256 + Int(runs[i])
                        i += 1
                    }
                    if flags & 0x80 != 0 {
                        guard i < runs.count else { return nil }
                        color = runs[i]
                        i += 1
                    }
                }
                guard x + count <= width else { return nil }
                let value = palette[color] ?? 0
                for p in x..<(x + count) { pixels[y * width + p] = value }
                x += count
            }
            guard y == height || (y == height - 1 && x == width),
                  let provider = CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    struct Frame {
        let start: Double
        let canvas: CGSize
        let layers: [(CGPoint, Object)]
        let palette: [UInt8: UInt32]
    }

    let name: String
    let frames: [Frame]

    func index(at seconds: Double) -> Int? {
        var low = 0, high = frames.count
        while low < high {
            let mid = (low + high) / 2
            if frames[mid].start <= seconds { low = mid + 1 } else { high = mid }
        }
        return low > 0 && !frames[low - 1].layers.isEmpty ? low - 1 : nil
    }

    static func read(_ file: OpenFile) throws -> Self {
        defer { withExtendedLifetime(file) {} }
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        let limit = 64 * 1024 * 1024
        let bytes = try handle.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else { throw SubtitleCue.Issue.tooLarge }
        return try parse(bytes, name: file.url.lastPathComponent)
    }

    static func parse(_ bytes: Data, name: String) throws -> Self {
        let invalid = SubtitleCue.Issue.unreadable
        var frames: [Frame] = [], objects: [Int: Object] = [:], palettes: [UInt8: [UInt8: UInt32]] = [:]
        var placements: [(Int, CGPoint)] = []
        var offset = bytes.startIndex, start = 0.0, canvas = CGSize.zero, paletteID: UInt8 = 0
        var total = 0
        func word(_ i: Int) -> Int { Int(bytes[i]) * 256 + Int(bytes[i + 1]) }
        while offset + 13 <= bytes.endIndex {
            guard word(offset) == 0x5047 else { throw invalid }
            let type = bytes[offset + 10], p = offset + 13, end = p + word(offset + 11)
            guard end <= bytes.endIndex else { throw invalid }
            switch type {
            case 0x16:
                guard end >= p + 11, bytes[p + 10] <= 8 else { throw invalid }
                start = Double(word(offset + 2) * 65536 + word(offset + 4)) / 90000
                canvas = CGSize(width: word(p), height: word(p + 2))
                guard canvas.width > 0, canvas.height > 0 else { throw invalid }
                if bytes[p + 7] & 0x80 != 0 { objects.removeAll(); palettes.removeAll() }
                paletteID = bytes[p + 9]
                placements.removeAll()
                var i = p + 11
                for _ in 0..<Int(bytes[p + 10]) {
                    guard i + 8 <= end else { throw invalid }
                    placements.append((word(i), CGPoint(x: word(i + 4), y: word(i + 6))))
                    i += bytes[i + 3] & 0x80 == 0 ? 8 : 16
                }
            case 0x14:
                guard p + 2 <= end else { throw invalid }
                var table = palettes[bytes[p]] ?? [:]
                for i in stride(from: p + 2, to: end - 4, by: 5) {
                    let l = (Double(bytes[i + 1]) - 16) * 1.164
                    let cr = Double(bytes[i + 2]) - 128, cb = Double(bytes[i + 3]) - 128
                    func channel(_ v: Double) -> UInt32 { UInt32(min(255, max(0, v.rounded()))) }
                    let r = channel(l + 1.793 * cr), g = channel(l - 0.533 * cr - 0.213 * cb), b = channel(l + 2.112 * cb)
                    table[bytes[i]] = r | (g << 8) | (b << 16) | (UInt32(bytes[i + 4]) << 24)
                }
                palettes[bytes[p]] = table
            case 0x15:
                guard p + 4 <= end else { throw invalid }
                let id = word(p), first = bytes[p + 3] & 0x80 != 0
                if first {
                    guard p + 11 <= end else { throw invalid }
                    objects[id] = Object(width: word(p + 7), height: word(p + 9), runs: [], complete: false)
                }
                guard objects[id]?.complete == false else { throw invalid }
                objects[id]?.runs.append(contentsOf: bytes[(p + (first ? 11 : 4))..<end])
                objects[id]?.complete = bytes[p + 3] & 0x40 != 0
            case 0x80:
                guard frames.count < 50_000, start >= (frames.last?.start ?? 0) else { throw invalid }
                var layers: [(CGPoint, Object)] = []
                var pixels = 0
                for (id, point) in placements {
                    guard let object = objects[id], object.complete else { continue }
                    pixels += object.width * object.height
                    total += object.runs.count
                    guard pixels <= 8_388_608, total <= 128 * 1024 * 1024 else { throw invalid }
                    layers.append((point, object))
                }
                frames.append(Frame(start: start, canvas: canvas, layers: layers, palette: palettes[paletteID] ?? [:]))
            default: break
            }
            offset = end
        }
        guard frames.contains(where: { !$0.layers.isEmpty }) else { throw invalid }
        return Self(name: name, frames: frames)
    }
}

struct BitmapOverlay: View {
    let subtitle: BitmapSubtitle
    let seconds: Double
    @State private var images: [(CGPoint, CGImage)] = []
    var body: some View {
        let index = subtitle.index(at: seconds)
        GeometryReader { geo in
            if let index {
                let frame = subtitle.frames[index]
                let scale = min(geo.size.width / frame.canvas.width, geo.size.height / frame.canvas.height)
                let x = (geo.size.width - frame.canvas.width * scale) / 2
                let y = (geo.size.height - frame.canvas.height * scale) / 2
                ForEach(images.indices, id: \.self) { i in
                    let layer = images[i]
                    Image(decorative: layer.1, scale: 1)
                        .resizable().frame(width: CGFloat(layer.1.width) * scale, height: CGFloat(layer.1.height) * scale)
                        .offset(x: x + layer.0.x * scale, y: y + layer.0.y * scale)
                }
            }
        }
        .task(id: index) {
            images = []
            guard let index else { return }
            let frame = subtitle.frames[index]
            let decoded = await Task.detached(priority: .userInitiated) {
                frame.layers.compactMap { point, object in object.image(palette: frame.palette).map { (point, $0) } }
            }.value
            if !Task.isCancelled { images = decoded }
        }
    }
}
