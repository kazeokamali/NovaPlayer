import AVFoundation
import VideoToolbox
import CoreImage

struct DecoderOptions: Codable, Equatable {
    enum Backend: String, Codable, CaseIterable {
        case auto = "自动", vlc = "VLC", apple = "Apple 原生"
    }
    enum Mode: String, Codable, CaseIterable {
        case auto = "自动", preferHardware = "优先硬解", software = "强制软解"

        var options: [String] {
            switch self {
            case .auto: return []
            case .preferHardware: return ["--codec=videotoolbox,any", "--videotoolbox-hw-decoder-only"]
            // Explicit module list prevents VLC from falling through to VideoToolbox.
            case .software:
                return ["--codec=dav1d,vpx,libass,subsdec,webvtt,spudec,dvbsub,flac,opus,vorbis,mpg123,araw,avcodec,none",
                        "--avcodec-hw=none"]
            }
        }
    }

    var backend = Backend.auto
    var mode = Mode.auto
    var fallback = true
    var nativeHDR = true
    var processing = PictureProcessing()

    func prefersNative(url: URL, hdr: Bool) -> Bool {
        guard NetworkMedia.supportsSystemPlayback(url), mode != .software, backend != .vlc else { return false }
        return backend == .apple || (url.isFileURL && (processing.enabled || (nativeHDR && hdr)))
    }

    static let capabilities: [(String, Bool)] = [
        ("H.264", kCMVideoCodecType_H264), ("HEVC", kCMVideoCodecType_HEVC),
        ("AV1", kCMVideoCodecType_AV1), ("VP9", kCMVideoCodecType_VP9)
    ].map { ($0.0, VTIsHardwareDecodeSupported($0.1)) }

    static func capability(_ fourCC: String?) -> String? {
        let name: String
        switch fourCC?.lowercased() {
        case "h264", "avc1", "avc3": name = "H.264"
        case "hevc", "hvc1", "hev1", "dvhe", "dvh1": name = "HEVC"
        case "av01", "av1 ": name = "AV1"
        case "vp09", "vp90": name = "VP9"
        default: return nil
        }
        return capabilities.first(where: { $0.0 == name }).map { $0.1 ? "支持 \(name)" : "未报告 \(name) 支持" }
    }
}

struct PictureProcessing: Codable, Equatable, Sendable {
    var sdr = false
    var sharpen = false
    var denoise = false
    var upscale = false
    var enabled: Bool { sdr || sharpen || denoise || upscale }

    func scale(for size: CGSize) -> CGFloat {
        guard upscale, size.width > 0, size.height > 0 else { return 1 }
        return max(1, min(2, 1920 / max(size.width, size.height), 1080 / min(size.width, size.height)))
    }

    func composition(asset: AVAsset) async throws -> AVVideoComposition {
        let composition = try await AVVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            let input = request.sourceImage
            var image = input.clampedToExtent()
            if denoise {
                image = image.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.025, "inputSharpness": 0.35])
            }
            if sharpen {
                image = image.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": 0.5])
            }
            image = image.cropped(to: input.extent)
            let factor = min(request.renderSize.width / input.extent.width, request.renderSize.height / input.extent.height)
            if upscale && factor > 1.001 {
                image = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: factor, kCIInputAspectRatioKey: 1])
            }
            request.finish(with: image, context: nil)
        })
        guard let result = composition.mutableCopy() as? AVMutableVideoComposition else { throw CocoaError(.fileReadUnknown) }
        let size = result.renderSize
        let factor = scale(for: size)
        if factor > 1 {
            result.renderSize = CGSize(width: floor(size.width * factor / 2) * 2, height: floor(size.height * factor / 2) * 2)
        }
        if sdr {
            // Let AVFoundation color-manage HDR inputs into a Rec.709 composition.
            result.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            result.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            result.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }
        return result
    }
}

struct FrameRateMeter {
    private var last: (count: Int, time: TimeInterval)?
    mutating func sample(_ count: Int?, at time: TimeInterval) -> String? {
        guard let count else { last = nil; return nil }
        defer { last = (count, time) }
        guard let last, count >= last.count, (0.4...4).contains(time - last.time) else { return nil }
        return String(format: "%.1f fps", Double(count - last.count) / (time - last.time))
    }
}
