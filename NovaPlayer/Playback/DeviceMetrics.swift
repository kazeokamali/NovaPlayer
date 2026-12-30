import AVFAudio
import Darwin
import UIKit

struct DeviceMetrics: Equatable {
    let audioRoute: String
    let outputSampleRate: Double?
    let outputChannels: Int?
    let maximumFramesPerSecond: Int
    let nativeWidth: Int
    let nativeHeight: Int
    let systemName: String
    let systemVersion: String
    let appVersion: String
    let buildNumber: String
    let memoryFootprintBytes: UInt64?
    let cpuPercent: Double?

    @MainActor
    static func read() -> DeviceMetrics {
        let audio = AVAudioSession.sharedInstance()
        let outputs = audio.currentRoute.outputs.map { routeLabel($0.portType) }
        let rate = audio.sampleRate
        let channels = audio.outputNumberOfChannels
        let screen = UIScreen.main
        let pixels = screen.nativeBounds.size
        let device = UIDevice.current
        let bundle = Bundle.main
        return DeviceMetrics(
            audioRoute: outputs.isEmpty ? "暂无输出" : outputs.joined(separator: "、"),
            outputSampleRate: !outputs.isEmpty && rate.isFinite && rate > 0 ? rate : nil,
            outputChannels: !outputs.isEmpty && channels > 0 ? channels : nil,
            maximumFramesPerSecond: screen.maximumFramesPerSecond,
            nativeWidth: Int(pixels.width),
            nativeHeight: Int(pixels.height),
            systemName: device.systemName,
            systemVersion: device.systemVersion,
            appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—",
            buildNumber: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—",
            memoryFootprintBytes: memoryFootprint(),
            cpuPercent: sampleCPU()
        )
    }

    // Only report the transport. A port name can contain the owner's name.
    static func routeLabel(_ port: AVAudioSession.Port) -> String {
        switch port {
        case .builtInSpeaker: "内置扬声器"
        case .builtInReceiver: "内置听筒"
        case .headphones: "有线耳机"
        case .bluetoothA2DP: "蓝牙音频（A2DP）"
        case .bluetoothHFP: "蓝牙免提（HFP）"
        case .bluetoothLE: "低功耗蓝牙"
        case .airPlay: "隔空播放"
        case .carAudio: "车载音响"
        case .usbAudio: "USB 音频"
        case .HDMI: "HDMI 音频"
        case .displayPort: "DisplayPort 音频"
        case .lineOut: "线路输出"
        default: "其他音频输出"
        }
    }

    private static func memoryFootprint() -> UInt64? {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS, info.phys_footprint > 0 else { return nil }
        return info.phys_footprint
    }

    @MainActor
    private static var lastCPU: (time: ContinuousClock.Instant, seconds: Double, percent: Double?)?

    // Process user + kernel time across all threads. One fully occupied core is 100%.
    @MainActor
    private static func sampleCPU() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else {
            lastCPU = nil
            return nil
        }
        let now = ContinuousClock().now
        let seconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        var percent: Double?
        if let previous = lastCPU {
            let elapsed = previous.time.duration(to: now) / Duration.seconds(1)
            // Ignore duplicate reads and start fresh after the panel has been hidden.
            if elapsed < 0.25 { return previous.percent }
            if elapsed <= 3, seconds >= previous.seconds {
                percent = (seconds - previous.seconds) / elapsed * 100
            }
        }
        lastCPU = (now, seconds, percent)
        return percent
    }
}
