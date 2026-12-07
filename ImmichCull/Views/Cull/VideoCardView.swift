import SwiftUI
import AVFoundation

/// Muted-by-default looping playback of an Immich video asset. Rendered through
/// `PlayerLayerView` rather than `VideoPlayer` so the letterbox bars take the
/// card's background colour instead of black — see that file for why.
///
/// Configures `.ambient` audio with `.mixWithOthers` so muted videos never
/// interrupt Spotify, Apple Music, or Podcasts, and pauses cleanly when the
/// app backgrounds or a modal sheet covers the deck.
struct VideoCardView: View {
    let url: URL
    let apiKey: String
    var isPaused = false
    /// Shows mute toggle & compact progress scrubber (off for Live Photo previews).
    var showsControls = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var isMuted = true
    @State private var userPaused = false
    @State private var progress: Double = 0
    @State private var durationSeconds: Double = 0

    var body: some View {
        // No placeholder: the card underneath already shows the poster still, and
        // the player layer is transparent until it has frames, so there's nothing
        // to flash between them.
        ZStack {
            if let player {
                PlayerLayerView(player: player)
                    .allowsHitTesting(false) // Let the card's drag gesture win.
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if showsControls, player != nil {
                HStack(spacing: 8) {
                    Button(userPaused ? "Play" : "Pause",
                           systemImage: userPaused ? "play.fill" : "pause.fill") {
                        userPaused.toggle()
                        syncPlayback()
                    }
                    .labelStyle(.iconOnly)
                    Button(isMuted ? "Unmute" : "Mute",
                           systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                        toggleMute()
                    }
                    .labelStyle(.iconOnly)
                }
                .font(.caption.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: .capsule)
                .environment(\.colorScheme, .dark)
                .padding(12)
            }
        }
        .overlay(alignment: .bottom) {
            if showsControls, durationSeconds > 0 {
                GeometryReader { geo in
                    Capsule()
                        .fill(.white.opacity(0.3))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(.white.opacity(0.9))
                                .frame(width: max(0, geo.size.width * min(max(progress, 0), 1)))
                        }
                }
                .frame(height: 3)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
                .allowsHitTesting(false)
            }
        }
        .task(id: url) {
            setUpPlayer()
            await trackProgress()
        }
        .onChange(of: isPaused) { _, _ in syncPlayback() }
        .onChange(of: scenePhase) { _, _ in syncPlayback() }
        .onDisappear(perform: tearDown)
    }

    private func setUpPlayer() {
        tearDown()
        configureAudioSession(muted: isMuted)
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": ["x-api-key": apiKey]
        ])
        let item = AVPlayerItem(asset: asset)
        let queuePlayer = AVQueuePlayer()
        looper = AVPlayerLooper(player: queuePlayer, templateItem: item)
        queuePlayer.isMuted = isMuted
        player = queuePlayer
        syncPlayback()
    }

    private func syncPlayback() {
        guard let player else { return }
        if isPaused || userPaused || scenePhase != .active {
            player.pause()
        } else {
            player.play()
        }
    }

    private func toggleMute() {
        isMuted.toggle()
        configureAudioSession(muted: isMuted)
        player?.isMuted = isMuted
    }

    private func configureAudioSession(muted: Bool) {
        let session = AVAudioSession.sharedInstance()
        if muted {
            try? session.setCategory(.ambient, options: .mixWithOthers)
        } else {
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
        }
    }

    private func trackProgress() async {
        guard showsControls else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let item = player?.currentItem else { continue }
            let dur = item.duration.seconds
            let cur = item.currentTime().seconds
            if dur.isFinite && dur > 0 && cur.isFinite {
                durationSeconds = dur
                progress = cur / dur
            }
        }
    }

    private func tearDown() {
        player?.pause()
        looper = nil
        player = nil
        progress = 0
        durationSeconds = 0
    }
}
