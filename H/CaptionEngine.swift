import Foundation
import AVFoundation

/// 字幕引擎接口。v0.1 只留接口与状态，v0.2 接 Haas 流式模型 + 预识别：
/// 播放时提前解码播放点之后的音频窗口，识别结果按时间戳缓存，
/// 播放到对应时刻直接上屏，消除实时识别的固有延迟。
@MainActor
final class CaptionEngine: ObservableObject {
    @Published var enabled = false
    @Published var currentLine: String = ""
    @Published var status: String = "字幕未开启"

    func attach(player: AVPlayer) {
        // v0.2: 在此挂 MTAudioProcessingTap 抓 PCM，喂给 Haas 流式会话，
        // 并启动预识别管线（HLS 分片提前拉取 + 解码）。
        _ = player
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        status = on ? "字幕引擎待接入（v0.2 Haas 预识别）" : "字幕未开启"
        if !on { currentLine = "" }
    }
}
