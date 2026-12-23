import SwiftUI
import AVFoundation
import AVKit

/// 自制播放器内核：网页视频接管后在此播放。
/// v0.1 能力：播放/暂停、进度拖动、倍速、旋转、画中画、后台音频、字幕开关（引擎 v0.2 接入）。
struct PlayerView: View {
    let urlString: String
    var referer: String?

    @Environment(\.dismiss) private var dismiss
    @StateObject private var vm = PlayerModel()
    @StateObject private var captions = CaptionEngine()
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerLayerView(player: vm.player)
                .ignoresSafeArea()
                .onTapGesture { toggleControls() }

            if captions.enabled {
                VStack {
                    Spacer()
                    Text(captions.currentLine.isEmpty ? captions.status : captions.currentLine)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.bottom, showControls ? 96 : 32)
                }
            }

            if showControls {
                controls
            }
        }
        .onAppear {
            vm.start(urlString: urlString, referer: referer)
            captions.attach(player: vm.player)
            requestOrientation(.landscapeRight)
            scheduleHide()
        }
        .onDisappear {
            vm.stop()
            requestOrientation(.portrait)
        }
    }

    private var controls: some View {
        VStack {
            HStack(spacing: 16) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                }
                Spacer()
                Button { vm.rotate() } label: {
                    Image(systemName: "rotate.right")
                }
                Button {
                    captions.setEnabled(!captions.enabled)
                    scheduleHide()
                } label: {
                    Image(systemName: captions.enabled ? "captions.bubble.fill" : "captions.bubble")
                }
                if vm.pipSupported {
                    Button { vm.togglePiP() } label: {
                        Image(systemName: "pip.enter")
                    }
                }
                Menu {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button("\(rate, specifier: "%g")x") {
                            vm.setRate(Float(rate))
                            scheduleHide()
                        }
                    }
                } label: {
                    Text("\(vm.rate, specifier: "%g")x").font(.callout.bold())
                }
            }
            .font(.title3)
            .foregroundStyle(.white)
            .padding()

            Spacer()

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text(timeString(vm.currentTime))
                        .font(.caption.monospacedDigit())
                    Slider(value: Binding(
                        get: { vm.duration > 0 ? vm.currentTime / vm.duration : 0 },
                        set: { vm.seek(toFraction: $0) }
                    ))
                    Text(timeString(vm.duration))
                        .font(.caption.monospacedDigit())
                }
                Button {
                    vm.togglePlay()
                    scheduleHide()
                } label: {
                    Image(systemName: vm.isPlaying ? "pause.fill" : "play.fill")
                        .font(.largeTitle)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .background(
            LinearGradient(colors: [.black.opacity(0.45), .clear, .clear, .black.opacity(0.45)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        )
    }

    private func toggleControls() {
        withAnimation { showControls.toggle() }
        if showControls { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled {
                await MainActor.run { withAnimation { showControls = false } }
            }
        }
    }

    private func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    private func requestOrientation(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
        else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        uiView.playerLayer.player = player
    }
}

final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

@MainActor
final class PlayerModel: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    let player = AVPlayer()
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var rate: Float = 1.0

    private var timeObserver: Any?
    private var pipController: AVPictureInPictureController?
    private var orientation: UIInterfaceOrientationMask = .landscapeRight

    var pipSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func start(urlString: String, referer: String?) {
        guard let url = URL(string: urlString) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        var headers: [String: String] = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1"
        ]
        if let referer { headers["Referer"] = referer }
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            guard let self else { return }
            self.currentTime = time.seconds.isFinite ? time.seconds : 0
            if let d = self.player.currentItem?.duration.seconds, d.isFinite {
                self.duration = d
            }
            self.isPlaying = self.player.rate > 0
        }
    }

    func stop() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if pipController?.isPictureInPictureActive != true {
            player.pause()
        }
    }

    func togglePlay() {
        if player.rate > 0 {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            player.rate = rate
            isPlaying = true
        }
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        if player.rate > 0 { player.rate = newRate }
    }

    func seek(toFraction fraction: Double) {
        guard duration > 0 else { return }
        let target = CMTime(seconds: duration * fraction, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// 每点一次旋转 90 度：右横屏 → 竖屏 → 左横屏 → 右横屏
    /// （倒竖屏在无 Home 键 iPhone 上会被系统忽略，不纳入循环）
    func rotate() {
        switch orientation {
        case .landscapeRight: orientation = .portrait
        case .portrait: orientation = .landscapeLeft
        default: orientation = .landscapeRight
        }
        guard let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
        else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation))
    }

    func togglePiP() {
        if pipController == nil {
            // 需要拿到承载 player 的 AVPlayerLayer；从 key window 视图树里找
            if let layer = findPlayerLayer() {
                pipController = AVPictureInPictureController(playerLayer: layer)
                pipController?.delegate = self
            }
        }
        guard let pipController else { return }
        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        } else {
            pipController.startPictureInPicture()
        }
    }

    private func findPlayerLayer() -> AVPlayerLayer? {
        func search(_ view: UIView) -> AVPlayerLayer? {
            if let v = view as? PlayerUIView { return v.playerLayer }
            for sub in view.subviews {
                if let found = search(sub) { return found }
            }
            return nil
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                if let found = search(window) { return found }
            }
        }
        return nil
    }
}
