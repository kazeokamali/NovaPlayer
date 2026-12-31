import Foundation

// Only metadata preceding the first cluster is considered. Never scan whole movies
// or allocate according to a length supplied by an EBML element.
struct MatroskaInfo {
    let bytes: [UInt8]
    init(_ data: Data) { bytes = Array(data.prefix(8 * 1024 * 1024)) }

    private func elements(_ range: Range<Int>) -> [(Int, Range<Int>)] {
        var offset = range.lowerBound
        var values: [(Int, Range<Int>)] = []
        func integer(_ id: Bool) -> Int? {
            guard offset < range.upperBound, bytes[offset] != 0 else { return nil }
            let length = bytes[offset].leadingZeroBitCount + 1
            guard length <= (id ? 4 : 8), offset + length <= range.upperBound else { return nil }
            var value = Int(bytes[offset])
            if !id { value &= (1 << (8 - length)) - 1 }
            for i in 1..<length { value = (value << 8) | Int(bytes[offset + i]) }
            offset += length
            return value
        }
        while values.count < 1024, let id = integer(true), let size = integer(false) {
            if id == 0x1f43b675 { break }
            let end = min(range.upperBound, offset + size)
            if end - offset < size && id != 0x18538067 { break }
            values.append((id, offset..<end))
            offset = end
        }
        return values
    }

    private func child(_ id: Int, in range: Range<Int>) -> Range<Int>? {
        elements(range).first(where: { $0.0 == id })?.1
    }

    private func number(_ id: Int, in range: Range<Int>) -> Int? {
        guard let r = child(id, in: range), (1...4).contains(r.count) else { return nil }
        return bytes[r].reduce(0) { $0 * 256 + Int($1) }
    }

    private var segment: Range<Int>? { child(0x18538067, in: bytes.indices) }

    func metadata() -> VideoMetadata? {
        guard let segment, let tracks = child(0x1654ae6b, in: segment) else { return nil }
        let videos = elements(tracks).filter { $0.0 == 0xae && number(0x83, in: $0.1) == 1 }
        guard videos.count == 1, let track = videos.first?.1, let video = child(0xe0, in: track) else { return nil }
        var result = VideoMetadata()
        if let id = child(0x86, in: track), bytes[id].elementsEqual("V_MPEGH/ISO/HEVC".utf8),
           let config = child(0x63a2, in: track), let format = VideoMetadata.hevcFormat(Data(bytes[config].prefix(23))) {
            result.bitDepth = format.bitDepth
            result.chromaSubsampling = format.chromaSubsampling
            result.fourCC = "hevc"
        }
        if let color = child(0x55b0, in: video) {
            if let bits = number(0x55b2, in: color), (8...16).contains(bits) { result.bitDepth = bits }
            result.colorPrimaries = [1:"BT.709", 9:"BT.2020", 12:"P3 D65"][number(0x55bb, in: color) ?? -1]
            result.yCbCrMatrix = [1:"BT.709", 9:"BT.2020 NCL", 10:"BT.2020 CL"][number(0x55b1, in: color) ?? -1]
            result.transferFunction = [1:"BT.709", 16:"SMPTE ST 2084 PQ", 18:"HLG"][number(0x55ba, in: color) ?? -1]
            result.hasMasteringData = child(0x55d0, in: color) != nil
        }
        result.dolbyVision = elements(track).contains { id, r in
            guard id == 0x41e4, let kind = number(0x41e7, in: r) else { return false }
            return kind == 0x64766343 || kind == 0x64767643
        }
        return result == VideoMetadata() ? nil : result
    }

    func fontData() -> [Data] {
        guard let segment, let attachments = child(0x1941a469, in: segment) else { return [] }
        return elements(attachments).prefix(24).compactMap { id, r in
            guard id == 0x61a7, let name = child(0x466e, in: r), name.count < 512,
                  let filename = String(bytes: bytes[name], encoding: .utf8),
                  ["otf","ttf"].contains((filename as NSString).pathExtension.lowercased()),
                  let data = child(0x465c, in: r), (12...4_194_304).contains(data.count) else { return nil }
            return Data(bytes[data])
        }
    }
}
