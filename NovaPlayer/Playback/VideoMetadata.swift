import AVFoundation
import CoreMedia
import Foundation

/// Source metadata only. Never infer display output from the file.
struct VideoMetadata: Equatable, Sendable {
    var estimatedDataRate: Double? // Video track only, in bits per second.
    var fourCC: String?
    var colorPrimaries: String?
    var transferFunction: String?
    var yCbCrMatrix: String?
    var bitDepth: Int?
    var chromaSubsampling: String?

    var dolbyVision = false
    var hasMasteringData = false
    var hdr10Plus = false
    var dynamicRange: String? {
        if dolbyVision { return "Dolby Vision" }
        if hdr10Plus { return "HDR10+ · 动态元数据" }
        guard let transfer = transferFunction?.uppercased() else { return nil }
        if transfer.contains("2084") || transfer.contains("PQ") {
            return hasMasteringData && bitDepth == 10 && colorPrimaries?.contains("2020") == true
                ? "HDR10 · PQ" : "HDR · PQ"
        }
        if transfer.contains("HLG") { return "HDR · HLG" }
        return transfer.contains("709") || transfer.contains("SRGB") ? "SDR" : nil
    }
    var isHDR: Bool { dynamicRange.map { $0 != "SDR" } ?? false }

    static func prefix(_ url: URL) -> Data {
        guard url.isFileURL, let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 8 * 1024 * 1024)) ?? Data()
    }

    mutating func inspectHDR10Plus(_ data: Data) {
        // HDR10+ ITU-T T.35 country/provider/application identifier in an HEVC SEI.
        guard fourCC == "hvc1" || fourCC == "hev1" || fourCC == "hevc" else { return }
        hdr10Plus = data.range(of: Data([0xb5, 0, 0x3c, 0, 1, 4, 1])) != nil
    }

    static func read(_ url: URL) async -> VideoMetadata? {
        guard !Task.isCancelled, url.isFileURL,
              (url.host ?? "").isEmpty || url.host?.lowercased() == "localhost" else { return nil }
        if ["mkv", "webm"].contains(url.pathExtension.lowercased()) {
            let data = prefix(url)
            var result = MatroskaInfo(data).metadata()
            result?.inspectHDR10Plus(data)
            return result
        }
        guard ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) else { return nil }

        // A local reference movie could otherwise cause a second network request.
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        guard let tracks = try? await asset.loadTracks(withMediaType: .video),
              tracks.count == 1, let track = tracks.first, !Task.isCancelled else { return nil }

        var result = VideoMetadata()
        if let rate = try? await track.load(.estimatedDataRate), rate.isFinite, rate > 0 {
            result.estimatedDataRate = Double(rate)
        }
        guard !Task.isCancelled else { return nil }
        // Multiple sample descriptions can signal a format change within the track.
        if let formats = try? await track.load(.formatDescriptions),
           formats.count == 1, let format = formats.first {
            result.readFormat(format)
        }
        if result.isHDR { result.inspectHDR10Plus(prefix(url)) }
        return Task.isCancelled || result == VideoMetadata() ? nil : result
    }

    private mutating func readFormat(_ format: CMFormatDescription) {
        func string(_ key: CFString) -> String? {
            let text = CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
            guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }
        colorPrimaries = string(kCMFormatDescriptionExtension_ColorPrimaries)
        transferFunction = string(kCMFormatDescriptionExtension_TransferFunction)
        yCbCrMatrix = string(kCMFormatDescriptionExtension_YCbCrMatrix)
        // The legacy Depth key can describe the whole pixel, not a single component.
        if let bits = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent
        ) as? Int, bits > 0 {
            bitDepth = bits
        }

        let subtype = CMFormatDescriptionGetMediaSubType(format)
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: subtype >> $0) }
        if bytes.allSatisfy({ (32...126).contains($0) }), bytes.contains(where: { $0 != 32 }) {
            fourCC = String(bytes: bytes, encoding: .ascii)
        }
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey:
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        dolbyVision = ["dvh1", "dvhe", "dva1", "dvav"].contains(fourCC ?? "") ||
            atoms?["dvcC"] != nil || atoms?["dvvC"] != nil
        hasMasteringData = CMFormatDescriptionGetExtension(format, extensionKey:
            kCMFormatDescriptionExtension_MasteringDisplayColorVolume) != nil || atoms?["mdcv"] != nil
        switch subtype {
        case kCMVideoCodecType_422YpCbCr8:
            bitDepth = bitDepth ?? 8
            chromaSubsampling = "4:2:2"
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ,
             kCMVideoCodecType_AppleProRes422LT, kCMVideoCodecType_AppleProRes422Proxy:
            chromaSubsampling = "4:2:2"
        default:
            guard let data = atoms?["hvcC"] as? Data, let hevc = Self.hevcFormat(data) else { return }
            bitDepth = bitDepth ?? hevc.bitDepth
            chromaSubsampling = hevc.chromaSubsampling
        }
    }

    static func hevcFormat(_ data: Data) -> (bitDepth: Int?, chromaSubsampling: String?)? {
        // ISO/IEC 14496-15 HEVCDecoderConfigurationRecord v1. Copy only the fixed
        // header so indices are zero-based even when passed a slice of Data.
        let header = Array(data.prefix(23))
        guard header.count == 23, header[0] == 1,
              header[13] & 0xF0 == 0xF0, header[15] & 0xFC == 0xFC,
              header[16] & 0xFC == 0xFC, header[17] & 0xF8 == 0xF8,
              header[18] & 0xF8 == 0xF8 else { return nil }
        let chroma = Int(header[16] & 3)
        let lumaBits = 8 + Int(header[17] & 7)
        let chromaBits = 8 + Int(header[18] & 7)
        let sampling = ["4:0:0", "4:2:0", "4:2:2", "4:4:4"][chroma]
        return (chroma == 0 || lumaBits == chromaBits ? lumaBits : nil, sampling)
    }
}
