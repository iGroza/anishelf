import SwiftUI
import AVKit

@MainActor
final class PlaybackController: ObservableObject {
    let anime: Anime
    let player = AVPlayer()
    @Published var episode: Episode
    @Published var time: Double = 0
    @Published var error: String?
    @Published var quality: VideoQuality
    @Published var rate: Float = 1
    @Published var isOffline = false
    private var observer: Any?
    private var ended: NSObjectProtocol?
    private var itemObservation: NSKeyValueObservation?
    private var lastSaved = Date.distantPast
    private var generation = UUID()

    init(selection: PlaybackSelection) {
        anime = selection.anime
        episode = selection.episode
        quality = LibraryStore.shared.preferences.quality
    }
    var next: Episode? {
        let episodes = anime.sortedEpisodes.filter { $0.streamURL(quality: quality) != nil || DownloadManager.shared.localURL(episodeID: $0.id) != nil }
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }), index + 1 < episodes.count else { return nil }
        return episodes[index + 1]
    }
    var openingEnd: Double? {
        guard let start = episode.opening?.start, let stop = episode.opening?.stop,
              start.isFinite, stop.isFinite, start >= 0, stop > start, stop <= 86_400,
              time >= start, time < stop else { return nil }
        return stop
    }
    func start(at position: Double? = nil) {
        error = nil
        detachObservers()
        generation = UUID()
        let token = generation
        let local = DownloadManager.shared.localURL(episodeID: episode.id)
        isOffline = local != nil
        guard let url = local ?? episode.streamURL(quality: quality) else {
            error = "Для этой серии пока нет доступного видео."
            return
        }
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        let saved = LibraryStore.shared.progressFor(episode)
        let resume = position ?? (saved?.completed == true ? 0 : saved?.seconds ?? 0)
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                if item.status == .failed { self.error = item.error?.localizedDescription ?? "Не удалось открыть видео." }
            }
        }
        if resume.isFinite, resume > 0 {
            player.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                let seconds = time.seconds
                if seconds.isFinite { self.time = max(0, seconds) }
                if Date().timeIntervalSince(self.lastSaved) >= 5 { self.save() }
            }
        }
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                self.save(completed: true)
                if LibraryStore.shared.preferences.autoPlayNext { self.playNext() }
            }
        }
        do { try AVAudioSession.sharedInstance().setActive(true) }
        catch { self.error = error.localizedDescription }
        player.playImmediately(atRate: rate)
    }
    func save(completed: Bool = false) {
        let duration = player.currentItem?.duration.seconds ?? 0
        LibraryStore.shared.record(episodeID: episode.id, seconds: player.currentTime().seconds,
                                   duration: duration, completed: completed)
        lastSaved = Date()
    }
    func playNext() {
        guard let next else { return }
        save()
        episode = next
        time = 0
        start()
    }
    func changeQuality(_ newQuality: VideoQuality) {
        let position = player.currentTime().seconds
        save()
        quality = newQuality
        start(at: position.isFinite ? position : 0)
    }
    func seek(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }
    func stop() {
        save()
        generation = UUID()
        player.pause()
        detachObservers()
        player.replaceCurrentItem(with: nil)
    }
    private func detachObservers() {
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        if let ended { NotificationCenter.default.removeObserver(ended); self.ended = nil }
        itemObservation = nil
    }
}

struct NativePlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.showsPlaybackControls = true
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}

struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var playback: PlaybackController
    init(selection: PlaybackSelection) {
        _playback = StateObject(wrappedValue: PlaybackController(selection: selection))
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .accessibilityLabel("Закрыть плеер")
                VStack(alignment: .leading) {
                    Text(playback.anime.title).font(.headline).lineLimit(1)
                    Text(playback.episode.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if playback.isOffline { Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint).accessibilityLabel("Офлайн") }
            }.padding()
            NativePlayer(player: playback.player)
                .overlay {
                    if let error = playback.error {
                        VStack(spacing: 16) {
                            Text(error).multilineTextAlignment(.center)
                            Button("Повторить") { playback.start(at: playback.time) }.buttonStyle(.borderedProminent)
                        }.padding(28).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20)).padding()
                    }
                }
            HStack {
                Menu {
                    ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Button("\(rate.formatted())×") {
                            playback.rate = rate
                            if playback.player.rate != 0 { playback.player.rate = rate }
                        }
                    }
                } label: { Text("\(playback.rate.formatted())×").monospacedDigit() }
                Menu {
                    ForEach(VideoQuality.allCases) { quality in
                        Button(quality.title) { playback.changeQuality(quality) }
                    }
                } label: { Text(playback.quality.title) }.disabled(playback.isOffline)
                Spacer()
                if let end = playback.openingEnd {
                    Button("Пропустить опенинг") { playback.seek(end) }.buttonStyle(.bordered)
                }
                if playback.next != nil {
                    Button { playback.playNext() } label: { Image(systemName: "forward.end.fill") }
                        .accessibilityLabel("Следующая серия")
                }
            }.padding().tint(.mint)
        }
        .background(.black).foregroundStyle(.white)
        .onAppear { playback.start() }
        .onDisappear { playback.stop() }
        .onChange(of: scenePhase) { _, value in if value != .active { playback.save() } }
    }
}
