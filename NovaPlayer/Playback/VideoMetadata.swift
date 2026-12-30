import AVFoundation
import CoreMedia
import Foundation

/// Optional file metadata. VLC remains the sole playback and decoding engine.
struct VideoMetadata: Equatable, Sendable {
    var estimatedDataRate: Double? // Video track only, in bits per second.
    var fourCC: String?
    var colorPrimaries: String?
    var transferFunction: String?
    var yCbCrMatrix: String?
    var bitDepth: Int?
    var chromaSubsampling: String?

    static func read(_ url: URL) async -> VideoMetadata? {
        guard !Task.isCancelled, url.isFileURL,
              (url.host ?? "").isEmpty || url.host?.lowercased() == "localhost",
              ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) else { return nil }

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
        switch subtype {
        case kCMVideoCodecType_422YpCbCr8:
            bitDepth = bitDepth ?? 8
            chromaSubsampling = "4:2:2"
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ,
             kCMVideoCodecType_AppleProRes422LT, kCMVideoCodecType_AppleProRes422Proxy:
            chromaSubsampling = "4:2:2"
        default:
            guard fourCC == "hvc1" || fourCC == "hev1",
                  let atoms = CMFormatDescriptionGetExtension(
                      format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
                  ) as? [String: Any],
                  let data = atoms["hvcC"] as? Data, let hevc = Self.hevcFormat(data) else { return }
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
