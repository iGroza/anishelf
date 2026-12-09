import AVKit
import MediaPlayer
import SwiftUI
#if os(iOS)
import AVFAudio
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
final class PlaybackController: ObservableObject {
    let anime: Anime
    let player = AVPlayer()

    @Published var episode: Episode
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var error: String?
    @Published var quality: VideoQuality
    @Published var rate: Float = 1.0
    @Published var isOffline = false
    @Published var isPlaying = false
    @Published var autoPlayCountdown: Int?
    @Published var seekFeedback: String?

    private var timeObserver: Any?
    private var endedObserver: NSObjectProtocol?
    private var itemStatusObservation: NSKeyValueObservation?
    private var rateObservation: NSKeyValueObservation?
    private var lastSaved = Date.distantPast
    private var generation = UUID()
    private var countdownTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var autoSkippedOpeningEpisodeID: String?
    private var autoSkippedEndingEpisodeID: String?
    private var remoteCommandTokens: [Any] = []

    init(selection: PlaybackSelection) {
        anime = selection.anime
        episode = selection.episode
        quality = LibraryStore.shared.preferences.quality
        player.allowsExternalPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
    }

    var playableEpisodes: [Episode] {
        anime.sortedEpisodes.filter {
            DownloadManager.shared.localURL(episodeID: $0.id) != nil
                || $0.streamURL(quality: quality) != nil
        }
    }

    var next: Episode? {
        let episodes = playableEpisodes
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }),
              index + 1 < episodes.count else { return nil }
        return episodes[index + 1]
    }

    var previous: Episode? {
        let episodes = playableEpisodes
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }),
              index > 0 else { return nil }
        return episodes[index - 1]
    }

    var openingEnd: Double? {
        guard let range = episode.opening?.validRange,
              time >= range.start, time < range.stop else { return nil }
        return range.stop
    }

    var endingEnd: Double? {
        guard let range = episode.ending?.validRange,
              time >= range.start, time < range.stop else { return nil }
        return range.stop
    }

    var activeSkipTarget: (label: String, target: Double)? {
        if let end = openingEnd {
            return ("Пропустить опенинг", end)
        }
        if let end = endingEnd {
            return ("Пропустить эндинг", end)
        }
        return nil
    }

    func start(at position: Double? = nil) {
        error = nil
        cancelAutoPlayCountdown()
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

        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                if item.status == .readyToPlay {
                    let secs = item.duration.seconds
                    if secs.isFinite, secs > 0 { self.duration = secs }
                    self.updateNowPlayingInfo()
                } else if item.status == .failed {
                    self.error = item.error?.localizedDescription ?? "Не удалось открыть видео."
                }
            }
        }

        rateObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                let playing = player.timeControlStatus == .playing
                if self.isPlaying && !playing {
                    self.save()
                }
                self.isPlaying = playing
                self.updateNowPlayingInfo()
            }
        }

        if resume.isFinite, resume > 0 {
            player.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 2),
            queue: .main
        ) { [weak self] currentTime in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                let seconds = currentTime.seconds
                if seconds.isFinite {
                    self.time = max(0, seconds)
                    self.handleAutoSkipIfNeeded()
                }
                if let itemDuration = self.player.currentItem?.duration.seconds,
                   itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                }
                if Date().timeIntervalSince(self.lastSaved) >= 5 {
                    self.save()
                }
                self.updateNowPlayingElapsed()
            }
        }

        endedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                self.save(completed: true)
                if LibraryStore.shared.preferences.autoPlayNext, self.next != nil {
                    self.startAutoPlayCountdown()
                }
            }
        }

        #if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            self.error = error.localizedDescription
        }
        #endif

        configureRemoteCommands()
        updateNowPlayingInfo()
        player.playImmediately(atRate: rate)
    }

    private func handleAutoSkipIfNeeded() {
        let prefs = LibraryStore.shared.preferences
        if prefs.autoSkipIntro,
           autoSkippedOpeningEpisodeID != episode.id,
           let end = openingEnd {
            autoSkippedOpeningEpisodeID = episode.id
            seek(end)
            showFeedback("Опенинг пропущен")
            return
        }
        if prefs.autoSkipOutro,
           autoSkippedEndingEpisodeID != episode.id,
           let end = endingEnd {
            autoSkippedEndingEpisodeID = episode.id
            seek(end)
            showFeedback("Эндинг пропущен")
        }
    }

    func startAutoPlayCountdown() {
        cancelAutoPlayCountdown()
        autoPlayCountdown = 5
        countdownTask = Task { [weak self] in
            for remaining in stride(from: 5, through: 1, by: -1) {
                guard let self, !Task.isCancelled else { return }
                self.autoPlayCountdown = remaining
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            self.autoPlayCountdown = nil
            self.playNext()
        }
    }

    func cancelAutoPlayCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        autoPlayCountdown = nil
    }

    func save(completed: Bool = false) {
        let itemDuration = player.currentItem?.duration.seconds ?? duration
        let currentSeconds = player.currentTime().seconds
        guard currentSeconds.isFinite, itemDuration.isFinite, itemDuration > 0 else { return }
        let nearEnd = (itemDuration - currentSeconds) <= 15 && currentSeconds > 0
        LibraryStore.shared.record(
            episodeID: episode.id,
            seconds: currentSeconds,
            duration: itemDuration,
            completed: completed || nearEnd
        )
        lastSaved = Date()
    }

    func togglePlayPause() {
        if player.timeControlStatus == .playing {
            player.pause()
            save()
        } else {
            player.playImmediately(atRate: rate)
        }
    }

    func skip(by delta: Double) {
        let current = player.currentTime().seconds
        let base = current.isFinite ? current : time
        let upper = duration > 0 ? duration : max(0, base + delta)
        let target = min(max(0, base + delta), upper)
        seek(target)
        let sign = delta >= 0 ? "+" : "−"
        showFeedback("\(sign)\(Int(abs(delta))) сек")
    }

    func adjustVolume(by delta: Float) {
        player.volume = min(max(player.volume + delta, 0), 1)
        showFeedback("Громкость \(Int(player.volume * 100))%")
    }

    func setPlaybackRate(_ newRate: Float) {
        rate = newRate
        if player.timeControlStatus == .playing {
            player.rate = newRate
        }
        updateNowPlayingInfo()
    }

    func playNext() {
        guard let next else { return }
        cancelAutoPlayCountdown()
        save()
        episode = next
        time = 0
        duration = 0
        start()
    }

    func playPrevious() {
        guard let previous else { return }
        cancelAutoPlayCountdown()
        save()
        episode = previous
        time = 0
        duration = 0
        start()
    }

    func changeQuality(_ newQuality: VideoQuality) {
        guard newQuality != quality else { return }
        let position = player.currentTime().seconds
        save()
        quality = newQuality
        start(at: position.isFinite ? position : 0)
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        time = seconds
        updateNowPlayingElapsed()
    }

    func skipActiveInterval() {
        guard let skip = activeSkipTarget else { return }
        ShelfHaptics.impact(.medium)
        seek(skip.target)
        showFeedback(skip.label)
    }

    func showFeedback(_ message: String) {
        feedbackTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            seekFeedback = message
        }
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self?.seekFeedback = nil
            }
        }
    }

    func stop() {
        save()
        cancelAutoPlayCountdown()
        feedbackTask?.cancel()
        generation = UUID()
        player.pause()
        detachObservers()
        clearRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        player.replaceCurrentItem(with: nil)
    }

    private func detachObservers() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endedObserver {
            NotificationCenter.default.removeObserver(endedObserver)
            self.endedObserver = nil
        }
        itemStatusObservation = nil
        rateObservation = nil
    }

    private func configureRemoteCommands() {
        clearRemoteCommands()
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        remoteCommandTokens.append(center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.player.playImmediately(atRate: self?.rate ?? 1) }
            return .success
        })

        center.pauseCommand.isEnabled = true
        remoteCommandTokens.append(center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.player.pause()
                self?.save()
            }
            return .success
        })

        center.togglePlayPauseCommand.isEnabled = true
        remoteCommandTokens.append(center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        })

        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [10]
        remoteCommandTokens.append(center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(by: 10) }
            return .success
        })

        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [10]
        remoteCommandTokens.append(center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(by: -10) }
            return .success
        })

        center.nextTrackCommand.isEnabled = next != nil
        remoteCommandTokens.append(center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playNext() }
            return .success
        })

        center.previousTrackCommand.isEnabled = previous != nil
        remoteCommandTokens.append(center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playPrevious() }
            return .success
        })

        center.changePlaybackPositionCommand.isEnabled = true
        remoteCommandTokens.append(center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(posEvent.positionTime) }
            return .success
        })
    }

    private func clearRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        let commands: [MPRemoteCommand] = [
            center.playCommand,
            center.pauseCommand,
            center.togglePlayPauseCommand,
            center.skipForwardCommand,
            center.skipBackwardCommand,
            center.nextTrackCommand,
            center.previousTrackCommand,
            center.changePlaybackPositionCommand
        ]
        for command in commands {
            for token in remoteCommandTokens {
                command.removeTarget(token)
            }
        }
        remoteCommandTokens.removeAll()
    }

    private func updateNowPlayingInfo() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: episode.title,
            MPMediaItemPropertyAlbumTitle: anime.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        if let posterURL = anime.posterURL {
            Task {
                if let image = await ImageLoader.shared.cachedImage(for: posterURL) {
                    let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    var updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? info
                    updated[MPMediaItemPropertyArtwork] = artwork
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
                }
            }
        }
    }

    private func updateNowPlayingElapsed() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

#if os(iOS)
struct NativePlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let onDoubleTapSeek: (Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDoubleTapSeek: onDoubleTapSeek)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.showsPlaybackControls = true

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        controller.view.addGestureRecognizer(doubleTap)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.onDoubleTapSeek = onDoubleTapSeek
        if controller.player !== player {
            controller.player = player
        }
    }

    final class Coordinator: NSObject {
        var onDoubleTapSeek: (Double) -> Void

        init(onDoubleTapSeek: @escaping (Double) -> Void) {
            self.onDoubleTapSeek = onDoubleTapSeek
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view, view.bounds.width > 0 else { return }
            let location = gesture.location(in: view)
            let ratio = location.x / view.bounds.width
            if ratio < 0.38 {
                onDoubleTapSeek(-10)
            } else if ratio > 0.62 {
                onDoubleTapSeek(10)
            }
        }
    }
}

struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = UIColor(ShelfStyle.accent)
        picker.prioritizesVideoDevices = true
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#elseif os(macOS)
struct NativePlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

struct AirPlayRoutePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        return picker
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}
#endif

struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var playback: PlaybackController

    private let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    init(selection: PlaybackSelection) {
        _playback = StateObject(wrappedValue: PlaybackController(selection: selection))
    }

    var body: some View {
        VStack(spacing: 10) {
            topBar
            playerStage
            bottomControls
        }
        .padding(.vertical, 8)
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .onAppear { playback.start() }
        .onDisappear { playback.stop() }
        .onChange(of: scenePhase) { _, value in
            if value != .active { playback.save() }
        }
        #if os(macOS)
        .focusable()
        .onKeyPress(.space) {
            playback.togglePlayPause()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            playback.skip(by: -10)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            playback.skip(by: 10)
            return .handled
        }
        .onKeyPress(.upArrow) {
            playback.adjustVolume(by: 0.1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            playback.adjustVolume(by: -0.1)
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "sS")) { _ in
            if playback.activeSkipTarget != nil {
                playback.skipActiveInterval()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "nN")) { _ in
            if playback.next != nil {
                playback.playNext()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "pP")) { _ in
            if playback.previous != nil {
                playback.playPrevious()
                return .handled
            }
            return .ignored
        }
        #endif
    }

    private var topBar: some View {
        ShelfGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    ShelfHaptics.impact(.light)
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .shelfGlass(.interactive(nil), in: Circle())
                .accessibilityLabel("Закрыть плеер")

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(playback.anime.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(playback.episode.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if playback.isOffline {
                        Label("Офлайн", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ShelfStyle.accent)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .shelfGlass(.regular, in: Capsule())

                AirPlayRoutePicker()
                    .frame(width: 38, height: 38)
                    .shelfGlass(.interactive(nil), in: Circle())
                    .accessibilityLabel("AirPlay")
            }
        }
        .padding(.horizontal, 14)
    }

    private var playerStage: some View {
        ZStack {
            #if os(iOS)
            NativePlayer(player: playback.player) { delta in
                ShelfHaptics.impact(.light)
                playback.skip(by: delta)
            }
            #else
            NativePlayer(player: playback.player)
            #endif

            if let feedback = playback.seekFeedback {
                Text(feedback)
                    .font(.headline.monospacedDigit())
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .shelfGlass(.regular, in: Capsule())
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
            }

            if let skip = playback.activeSkipTarget {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            playback.skipActiveInterval()
                        } label: {
                            Label(skip.label, systemImage: "forward.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 11)
                        }
                        .buttonStyle(.plain)
                        .shelfGlass(.interactive(ShelfStyle.accent), in: Capsule())
                        .padding(20)
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if let remaining = playback.autoPlayCountdown, let nextEpisode = playback.next {
                VStack(spacing: 14) {
                    Text("Следующая серия через \(remaining)…")
                        .font(.headline)
                    Text(nextEpisode.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ShelfGlassContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            Button("Отмена") {
                                playback.cancelAutoPlayCountdown()
                            }
                            .shelfGlassButton()

                            Button("Смотреть сейчас") {
                                playback.playNext()
                            }
                            .shelfGlassButton(prominent: true)
                            .tint(ShelfStyle.accent)
                            .foregroundStyle(ShelfStyle.background)
                        }
                    }
                }
                .padding(24)
                .shelfGlass(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding()
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }

            if let error = playback.error {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title)
                        .foregroundStyle(.orange)
                    Text(error)
                        .multilineTextAlignment(.center)
                    Button("Повторить") {
                        playback.start(at: playback.time)
                    }
                    .shelfGlassButton(prominent: true)
                    .tint(ShelfStyle.accent)
                    .foregroundStyle(ShelfStyle.background)
                }
                .padding(28)
                .shelfGlass(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomControls: some View {
        ShelfGlassContainer(spacing: 10) {
            HStack(spacing: 16) {
                Menu {
                    ForEach(rates, id: \.self) { rate in
                        Button {
                            playback.setPlaybackRate(rate)
                        } label: {
                            if rate == playback.rate {
                                Label("\(rate.formatted())×", systemImage: "checkmark")
                            } else {
                                Text("\(rate.formatted())×")
                            }
                        }
                    }
                } label: {
                    Text("\(playback.rate.formatted())×")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Скорость воспроизведения")

                let qualities = playback.episode.availableQualities.isEmpty
                    ? VideoQuality.allCases
                    : playback.episode.availableQualities
                Menu {
                    ForEach(qualities) { quality in
                        Button {
                            playback.changeQuality(quality)
                        } label: {
                            if quality == playback.quality {
                                Label(quality.title, systemImage: "checkmark")
                            } else {
                                Text(quality.title)
                            }
                        }
                    }
                } label: {
                    Text(playback.quality.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(playback.isOffline ? Color.white.opacity(0.45) : Color.white)
                }
                .disabled(playback.isOffline)
                .accessibilityLabel("Качество видео")

                Divider()
                    .frame(height: 18)
                    .overlay(Color.white.opacity(0.2))

                Button {
                    ShelfHaptics.impact(.light)
                    playback.skip(by: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Назад на 10 секунд")

                Button {
                    ShelfHaptics.impact(.light)
                    playback.skip(by: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Вперёд на 10 секунд")

                Spacer(minLength: 4)

                if playback.previous != nil {
                    Button {
                        ShelfHaptics.impact(.light)
                        playback.playPrevious()
                    } label: {
                        Image(systemName: "backward.end.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Предыдущая серия")
                }

                if playback.next != nil {
                    Button {
                        ShelfHaptics.impact(.light)
                        playback.playNext()
                    } label: {
                        Image(systemName: "forward.end.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Следующая серия")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .shelfGlass(.regular, in: Capsule())
        }
        .padding(.horizontal, 14)
        .tint(ShelfStyle.accent)
    }
}
