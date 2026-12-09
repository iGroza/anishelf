import AVKit
import CoreImage
import ImageIO
import MediaPlayer
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import AVFAudio
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum PlayerSeekSide: Equatable {
    case left
    case right
}

struct LongPressScrubState: Equatable {
    var direction: PlayerSeekSide
    var speed: Float
}

struct MultiTapBubbleState: Equatable {
    var side: PlayerSeekSide
    var totalSeconds: Int
}

@MainActor
final class PlaybackController: NSObject, ObservableObject {
    @Published var anime: Anime
    let player = AVPlayer()
    weak var boundPlayerLayer: AVPlayerLayer?
    #if os(iOS)
    weak var boundHostView: UIView?
    #endif

    var onPiPDidStart: (() -> Void)?
    var onPiPRestoreUI: (() -> Void)?
    var onPlaybackEndedClose: (() -> Void)?

    @Published var episode: Episode
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var error: String?
    @Published var quality: VideoQuality
    @Published var rate: Float = 1.0
    @Published var isOffline = false
    @Published var isResolvingStream = false
    @Published var isStalled = false
    @Published var isPlaying = false
    @Published var isItemReady = false
    @Published var isSeeking = false
    @Published var isAspectFill = false
    @Published var isLandscapeLocked = false
    @Published var controlsVisible = true
    @Published var isScrubbingTimeline = false
    @Published var scrubPreviewTime: Double = 0
    @Published var pendingSeekTarget: Double?

    var displayTime: Double {
        if isScrubbingTimeline { return scrubPreviewTime }
        if let pendingSeekTarget { return pendingSeekTarget }
        return time
    }

    @Published var seekFeedback: String?
    @Published var skipPillPhase: SkipPillPhase = .hidden
    @Published var longPressScrub: LongPressScrubState?
    @Published var multiTapBubble: MultiTapBubbleState?
    @Published var resolvedTimings = ResolvedSkipTimings(
        opening: nil,
        ending: nil,
        openingSource: .none,
        endingSource: .none
    )

    @Published var isPiPSupported = false
    @Published var isPiPPossible = false
    @Published var isPiPActive = false

    private var pipController: AVPictureInPictureController?
    private var pipPossibleObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var endedObserver: NSObjectProtocol?
    private var stalledObserver: NSObjectProtocol?
    private var failedToEndObserver: NSObjectProtocol?
    private var audioInterruptionObserver: NSObjectProtocol?
    private var itemStatusObservation: NSKeyValueObservation?
    private var likelyToKeepUpObservation: NSKeyValueObservation?
    private var rateObservation: NSKeyValueObservation?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var lastSaved = Date.distantPast
    private var generation = UUID()
    private var activeSeekToken: UUID?
    private var feedbackTask: Task<Void, Never>?
    private var autoHideControlsTask: Task<Void, Never>?
    private var longPressStepTask: Task<Void, Never>?
    private(set) var longPressApplyCount: Int = 0
    private var singleTapTask: Task<Void, Never>?
    private var multiTapResetTask: Task<Void, Never>?
    private var stallWatchdogTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var aniSkipTask: Task<Void, Never>?
    private var dubsFetchTask: Task<Void, Never>?
    private var metadataEnrichTask: Task<Void, Never>?

    private var previousObservedTime: Double?
    private var currentTapSide: PlayerSeekSide?
    private var currentTapCount = 0
    private var wasPlayingBeforeLongPress = false
    private var wasPlayingBeforeInterruption = false
    private var recoveryGuard = PlaybackRecoveryGuard(maxAttempts: 3)
    private var bufferingMachine = BufferingRecoveryMachine(maxReloadAttempts: 3)
    private var skipPillMachine = SkipPillStateMachine(countdownDuration: 3.5)
    private var lastObserverWallClock: Date?
    private var sourceOpening: SkipInterval?
    private var sourceEnding: SkipInterval?
    private var aniSkipResult: AniSkipResult?

    private var autoSkippedOpeningEpisodeID: String?
    private var autoTriggeredEndingEpisodeID: String?
    private var remoteCommandTokens: [Any] = []

    init(selection: PlaybackSelection) {
        anime = selection.anime
        episode = selection.episode
        quality = LibraryStore.shared.preferences.quality
        super.init()
        player.allowsExternalPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        player.defaultRate = rate
        isPiPSupported = AVPictureInPictureController.isPictureInPictureSupported()
    }

    var playableEpisodes: [Episode] {
        LibraryStore.shared.resolvedDub(for: anime).sortedEpisodes.filter {
            DownloadManager.shared.localURL(episodeID: $0.id) != nil
                || $0.isStreamable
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
        guard let range = PlaybackIntervalEngine.openingRange(for: episode, duration: duration),
              time >= range.lowerBound, time < range.upperBound else { return nil }
        return range.upperBound
    }

    var endingTrigger: Double? {
        guard let trigger = PlaybackIntervalEngine.endingTriggerTime(for: episode, duration: duration),
              time >= trigger else { return nil }
        return trigger
    }

    // MARK: - Picture in Picture & Persistent Layer Binding

    #if os(iOS)
    func bind(playerLayer: AVPlayerLayer, hostView: UIView) {
        if playerLayer.player !== player {
            playerLayer.player = player
        }
        boundPlayerLayer = playerLayer
        boundHostView = hostView
        attachPictureInPicture(to: playerLayer)
    }
    #else
    func bind(playerLayer: AVPlayerLayer) {
        if playerLayer.player !== player {
            playerLayer.player = player
        }
        boundPlayerLayer = playerLayer
        attachPictureInPicture(to: playerLayer)
    }
    #endif

    func refreshVideoRendering() {
        #if os(iOS)
        DispatchQueue.global(qos: .utility).async {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        #endif
        if let layer = boundPlayerLayer, layer.player !== player {
            layer.player = player
        }
        #if os(iOS)
        boundHostView?.setNeedsLayout()
        boundHostView?.layoutIfNeeded()
        #endif
    }

    func handleEnterBackground() {
        save()
        if !isPlaying && !isPiPActive {
            autoHideControlsTask?.cancel()
            feedbackTask?.cancel()
            stallWatchdogTask?.cancel()
            #if os(iOS)
            DispatchQueue.global(qos: .utility).async {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            #endif
        }
    }

    func attachPictureInPicture(to playerLayer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isPiPSupported = false
            return
        }
        if pipController?.contentSource?.playerLayer === playerLayer { return }

        let contentSource = AVPictureInPictureController.ContentSource(playerLayer: playerLayer)
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        #if os(iOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        pipPossibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
            Task { @MainActor in
                self?.isPiPPossible = ctrl.isPictureInPicturePossible
            }
        }
        pipController = controller
        isPiPSupported = true
        isPiPPossible = controller.isPictureInPicturePossible
    }

    func togglePictureInPicture() {
        guard let pipController else { return }
        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        } else if pipController.isPictureInPicturePossible {
            pipController.startPictureInPicture()
        }
    }

    // MARK: - Playback Lifecycle, Dub Switching, AniSkip & Recovery

    func ensureDubsLoaded() {
        guard anime.availableDubs.count <= 1,
              let shikiID = anime.shikimori?.id,
              dubsFetchTask == nil else { return }
        dubsFetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let kodikDubs = await KodikService.shared.fetchDubTracks(shikimoriID: shikiID)
            guard !Task.isCancelled, !kodikDubs.isEmpty else { return }
            let baseTrack = DubTrack(
                id: "aniliberty-default",
                title: "AniLibria",
                source: "AniLiberty",
                episodes: self.anime.sortedEpisodes
            )
            var updated = self.anime
            updated.dubs = [baseTrack] + kodikDubs
            updated = MetadataMerger.enrich(anime: updated, external: nil)
            self.anime = updated
            LibraryStore.shared.updateAnime(updated)
            self.ensureMetadataEnriched()
        }
    }

    func ensureMetadataEnriched() {
        guard metadataEnrichTask == nil, let malID = anime.effectiveMalID else { return }
        let needsTitles = episode.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
            || anime.availableDubs.contains { dub in dub.episodes.contains { $0.name?.isEmpty ?? true } }
        guard needsTitles else { return }

        let targetEpisodeNumber = Int(episode.ordinal.rounded())
        metadataEnrichTask = Task { @MainActor [weak self] in
            defer { self?.metadataEnrichTask = nil }
            guard let self else { return }
            let external = await EpisodeMetadataService.shared.fetchMetadata(
                malID: malID,
                episodeNumber: targetEpisodeNumber > 0 ? targetEpisodeNumber : nil
            )
            guard !Task.isCancelled else { return }
            let enriched = MetadataMerger.enrich(anime: self.anime, external: external)
            self.anime = enriched
            LibraryStore.shared.updateAnime(enriched)

            // Update active episode's title & duration from enriched dub OR directly from external metadata
            // (handles offline playback launched from Downloads where record.anime.dubs was stripped).
            let currentDub = LibraryStore.shared.resolvedDub(for: enriched)
            if let updatedEp = currentDub.sortedEpisodes.first(where: { $0.id == self.episode.id }) {
                if self.episode.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                    self.episode.name = updatedEp.name
                }
                if self.episode.safeDuration == nil {
                    self.episode.duration = updatedEp.duration
                }
            }
            if let epMeta = external?.episodes[Int(self.episode.ordinal.rounded())] {
                if self.episode.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
                   let title = epMeta.title, !title.isEmpty {
                    self.episode.name = title
                }
                if self.episode.safeDuration == nil, let dur = epMeta.durationSeconds {
                    self.episode.duration = dur
                }
            }
            self.updateNowPlayingInfo()
        }
    }

    func switchDub(_ dub: DubTrack) {
        let currentPos = player.currentTime().seconds
        let currentOrd = episode.ordinal
        save()
        LibraryStore.shared.setPreferredDub(dub.id, for: anime.id)
        let targetEpisodes = dub.sortedEpisodes
        guard !targetEpisodes.isEmpty else { return }

        if let exact = targetEpisodes.first(where: { abs($0.ordinal - currentOrd) < 0.001 }) {
            let resume = (currentPos.isFinite && currentPos > 0) ? currentPos : 0
            selectEpisode(exact, at: resume)
            showFeedback("Озвучка: \(dub.title)")
        } else if let closest = targetEpisodes.min(by: { abs($0.ordinal - currentOrd) < abs($1.ordinal - currentOrd) }) {
            selectEpisode(closest, at: 0)
            showFeedback("\(dub.title) · \(closest.title)")
        }
        scheduleControlsAutoHide()
    }

    func refreshResolvedTimings() {
        let currentDub = LibraryStore.shared.resolvedDub(for: anime)
        let currentDubID = currentDub.id
        let epOverride = LibraryStore.shared.episodeSkipOverride(for: episode.id)
        let dubOverride = LibraryStore.shared.dubSkipOverride(animeID: anime.id, dubID: currentDubID)
        let effectiveDuration = duration > 0 ? duration : Double(episode.safeDuration ?? 0)
        let siblings: [SiblingSkipCandidate] = anime.availableDubs
            .filter { $0.id != currentDubID }
            .compactMap { dub -> SiblingSkipCandidate? in
                guard let match = dub.sortedEpisodes.first(where: { abs($0.ordinal - episode.ordinal) < 0.001 }) else {
                    return nil
                }
                guard match.opening?.validRange != nil || match.ending?.start != nil else { return nil }
                return SiblingSkipCandidate(
                    dubTitle: dub.title,
                    duration: match.safeDuration.map(Double.init),
                    opening: match.opening,
                    ending: match.ending
                )
            }
        let resolved = SkipTimingsResolver.resolve(
            episodeOverride: epOverride,
            dubOverride: dubOverride,
            aniSkip: aniSkipResult,
            sourceOpening: sourceOpening,
            sourceEnding: sourceEnding,
            currentDuration: effectiveDuration,
            siblingCandidates: siblings
        )
        resolvedTimings = resolved
        episode.opening = resolved.opening
        episode.ending = resolved.ending
    }

    func applyManualSkipOverride(_ override: CustomSkipOverride) {
        let currentDubID = LibraryStore.shared.resolvedDub(for: anime).id
        LibraryStore.shared.setEpisodeSkipOverride(override, for: episode.id)
        LibraryStore.shared.setDubSkipOverride(override, animeID: anime.id, dubID: currentDubID)
        autoSkippedOpeningEpisodeID = nil
        autoTriggeredEndingEpisodeID = nil
        skipPillMachine.reset()
        skipPillPhase = .hidden
        refreshResolvedTimings()
        showFeedback("Тайминги сохранены")
    }

    func clearManualSkipOverride() {
        let currentDubID = LibraryStore.shared.resolvedDub(for: anime).id
        LibraryStore.shared.setEpisodeSkipOverride(nil, for: episode.id)
        LibraryStore.shared.setDubSkipOverride(nil, animeID: anime.id, dubID: currentDubID)
        autoSkippedOpeningEpisodeID = nil
        autoTriggeredEndingEpisodeID = nil
        skipPillMachine.reset()
        skipPillPhase = .hidden
        refreshResolvedTimings()
        showFeedback("Тайминги сброшены")
    }

    private func fetchAniSkipForCurrentEpisode(token: UUID) {
        aniSkipTask?.cancel()
        guard let malID = anime.effectiveMalID else { return }
        let epNum = Int(episode.ordinal.rounded())
        guard epNum > 0 else { return }
        let targetDuration = duration > 0 ? duration : Double(episode.safeDuration ?? 0)
        aniSkipTask = Task { @MainActor [weak self] in
            let result = await AniSkipService.shared.fetchSkipTimes(
                malID: malID,
                episodeNumber: epNum,
                episodeDuration: targetDuration
            )
            guard let self, !Task.isCancelled, token == self.generation else { return }
            self.aniSkipResult = result
            self.refreshResolvedTimings()
        }
    }

    func forceReloadStream() {
        let currentPos = player.currentTime().seconds
        let resume = (currentPos.isFinite && currentPos > 0) ? currentPos : time
        recoveryGuard.resetForNewEpisode()
        start(at: resume, isRecovery: true)
    }

    func handleForegroundReturn() {
        refreshVideoRendering()
        if player.currentItem?.status == .failed || isStalled {
            attemptAutomaticRecovery(reason: "Поток прервался в фоне")
        } else if !bufferingMachine.isUserPaused && isPlaying && player.timeControlStatus == .paused {
            player.defaultRate = rate
            player.playImmediately(atRate: rate)
        } else {
            enforcePlaybackRateIfNeeded()
        }
    }

    private func attemptAutomaticRecovery(reason: String) {
        guard !isOffline else {
            error = reason
            return
        }
        let currentPos = player.currentTime().seconds
        let effectiveTime = (currentPos.isFinite && currentPos > 0) ? currentPos : time
        let decision = recoveryGuard.requestRecovery(currentTime: effectiveTime)
        guard decision.shouldRetry else {
            isStalled = false
            isResolvingStream = false
            error = "\(reason). Нажмите «Перезагрузить поток»."
            return
        }

        recoveryTask?.cancel()
        isResolvingStream = true
        isStalled = false
        let token = generation
        recoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled, token == self.generation else { return }
            self.start(at: decision.resumeTime, isRecovery: true)
        }
    }

    func start(at position: Double? = nil, isRecovery: Bool = false) {
        error = nil
        stopLongPressScrub()
        detachObservers()
        stallWatchdogTask?.cancel()
        recoveryTask?.cancel()
        skipPillMachine.reset()
        skipPillPhase = .hidden
        lastObserverWallClock = nil
        isItemReady = false
        isSeeking = false
        isStalled = false
        previousObservedTime = nil
        if !isRecovery {
            recoveryGuard.resetForNewEpisode()
            bufferingMachine.reset()
            sourceOpening = episode.opening
            sourceEnding = episode.ending
        } else {
            bufferingMachine.setUserPaused(false)
        }
        generation = UUID()
        let token = generation

        ensureDubsLoaded()
        ensureMetadataEnriched()
        refreshResolvedTimings()
        if !isRecovery {
            fetchAniSkipForCurrentEpisode(token: token)
        }

        let local = DownloadManager.shared.localURL(episodeID: episode.id)
        isOffline = local != nil
        if let url = local ?? episode.streamURL(quality: quality) {
            isResolvingStream = false
            beginPlayback(url: url, position: position, token: token)
        } else if let kodikRef = episode.kodik {
            isResolvingStream = true
            let preferredQuality = quality
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let resolved = try await KodikService.shared.resolveStream(
                        for: kodikRef,
                        preferredQuality: preferredQuality
                    )
                    guard token == self.generation else { return }
                    self.isResolvingStream = false
                    if self.sourceOpening == nil, let op = resolved.opening {
                        self.sourceOpening = op
                    }
                    if self.sourceEnding == nil, let ed = resolved.ending {
                        self.sourceEnding = ed
                    }
                    self.refreshResolvedTimings()
                    self.beginPlayback(url: resolved.url, position: position, token: token)
                } catch {
                    guard token == self.generation else { return }
                    self.isResolvingStream = false
                    self.error = error.localizedDescription
                }
            }
        } else {
            isResolvingStream = false
            error = "Для этой серии пока нет доступного видео."
        }
    }

    private func beginPlayback(url: URL, position: Double?, token: UUID) {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 15
        item.audioTimePitchAlgorithm = .timeDomain
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ])
        item.add(output)
        videoOutput = output
        player.defaultRate = rate
        player.replaceCurrentItem(with: item)

        let saved = LibraryStore.shared.progressFor(episode)
        let resume = position ?? (saved?.completed == true ? 0 : saved?.seconds ?? 0)
        if resume.isFinite, resume > 0 {
            previousObservedTime = resume
        }

        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                if item.status == .readyToPlay {
                    self.isItemReady = true
                    self.enforcePlaybackRateIfNeeded()
                    let secs = item.duration.seconds
                    if secs.isFinite, secs > 0 {
                        self.duration = secs
                        // Re-evaluate closest-duration OP/ED fallback (sibling dubs + AniSkip) using real item duration.
                        self.fetchAniSkipForCurrentEpisode(token: token)
                        self.refreshResolvedTimings()
                    }
                    self.updateNowPlayingInfo()
                } else if item.status == .failed {
                    self.isItemReady = false
                    let msg = item.error?.localizedDescription ?? "Не удалось открыть видео."
                    self.attemptAutomaticRecovery(reason: msg)
                }
            }
        }

        likelyToKeepUpObservation = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, token == self.generation, item.isPlaybackLikelyToKeepUp else { return }
                if self.bufferingMachine.onLikelyToKeepUp(playerRate: self.player.rate) == .resumeImmediately {
                    self.isStalled = false
                    self.stallWatchdogTask?.cancel()
                    self.player.defaultRate = self.rate
                    self.player.playImmediately(atRate: self.rate)
                }
            }
        }

        rateObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                let playing = player.timeControlStatus == .playing
                if self.isPlaying && !playing && self.longPressScrub == nil {
                    self.save()
                }
                self.isPlaying = playing
                if playing {
                    self.isStalled = false
                    self.stallWatchdogTask?.cancel()
                    self.recoveryGuard.markPlaybackHealthy()
                    self.enforcePlaybackRateIfNeeded()
                    self.scheduleControlsAutoHide()
                } else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate && !self.bufferingMachine.isUserPaused {
                    self.isStalled = true
                    self.startStallWatchdog(token: token)
                    self.autoHideControlsTask?.cancel()
                } else {
                    self.autoHideControlsTask?.cancel()
                }
                self.updateNowPlayingInfo()
            }
        }

        if resume.isFinite, resume > 0 {
            seek(resume)
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 10),
            queue: .main
        ) { [weak self] currentTime in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                let now = Date()
                let tickDelta = self.lastObserverWallClock.map { min(max(now.timeIntervalSince($0), 0), 0.5) } ?? 0.1
                self.lastObserverWallClock = now

                if let itemDuration = self.player.currentItem?.duration.seconds,
                   itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                }
                let seconds = currentTime.seconds
                if seconds.isFinite {
                    self.applyObservedTime(seconds, tickDelta: tickDelta, token: token)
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
                self.handleEpisodeFinished()
            }
        }

        stalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, token == self.generation, !self.bufferingMachine.isUserPaused else { return }
                self.isStalled = true
                self.startStallWatchdog(token: token)
            }
        }

        failedToEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                let err = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                self.attemptAutomaticRecovery(reason: err?.localizedDescription ?? "Ошибка воспроизведения")
            }
        }

        #if os(iOS)
        audioInterruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self, token == self.generation,
                      let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    self.player.pause()
                    self.save()
                case .ended:
                    let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                    if options.contains(.shouldResume) && self.wasPlayingBeforeInterruption {
                        try? AVAudioSession.sharedInstance().setActive(true)
                        self.player.defaultRate = self.rate
                        self.player.playImmediately(atRate: self.rate)
                    }
                @unknown default:
                    break
                }
            }
        }
        #endif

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
        scheduleControlsAutoHide()
    }

    private func startStallWatchdog(token: UUID) {
        guard stallWatchdogTask == nil || stallWatchdogTask?.isCancelled == true else { return }
        stallWatchdogTask = Task { @MainActor [weak self] in
            defer { self?.stallWatchdogTask = nil }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, token == self.generation, self.isStalled else { return }
                let action = self.bufferingMachine.onStallTick(deltaSeconds: 1.0)
                switch action {
                case .none, .resumeImmediately:
                    break
                case .gentleNudge:
                    let current = self.player.currentTime()
                    if current.isValid && current.seconds.isFinite {
                        self.player.seek(to: current, toleranceBefore: .zero, toleranceAfter: .positiveInfinity) { [weak self] _ in
                            Task { @MainActor in
                                guard let self, token == self.generation, !self.bufferingMachine.isUserPaused else { return }
                                self.player.defaultRate = self.rate
                                self.player.playImmediately(atRate: self.rate)
                            }
                        }
                    } else {
                        self.player.defaultRate = self.rate
                        self.player.playImmediately(atRate: self.rate)
                    }
                case .reloadItem(_, let backoff):
                    try? await Task.sleep(for: .seconds(backoff))
                    guard !Task.isCancelled, token == self.generation, !self.bufferingMachine.isUserPaused else { return }
                    let pos = self.player.currentTime().seconds
                    let resumeAt = (pos.isFinite && pos > 0) ? pos : self.time
                    self.start(at: resumeAt, isRecovery: true)
                    return
                case .giveUp:
                    self.isStalled = false
                    self.error = L10n.t("Поток остановился. Нажмите «Перезагрузить».", "Stream stalled. Tap Reload to try again.")
                    return
                }
            }
        }
    }

    func applyObservedTime(_ seconds: Double, tickDelta: Double = 0.1, token: UUID? = nil) {
        guard seconds.isFinite else { return }
        // Ignore stale AVPlayer periodic ticks while a seek is in flight so the scrubber never snaps back.
        if isSeeking || pendingSeekTarget != nil { return }
        let clamped = max(0, seconds)
        if isPlaying && abs(clamped - time) > 0.01 {
            bufferingMachine.onPlaybackAdvanced(deltaSeconds: tickDelta)
        }
        time = clamped
        if !isScrubbingTimeline {
            scrubPreviewTime = clamped
        }
        if longPressScrub == nil && !isScrubbingTimeline {
            evaluateIntervals(currentTime: clamped, tickDelta: tickDelta, token: token ?? generation)
        }
        if !isSeeking && isItemReady {
            previousObservedTime = clamped
        }
    }

    private func evaluateIntervals(currentTime: Double, tickDelta: Double, token: UUID) {
        let prefs = LibraryStore.shared.preferences
        let triggeredKind = skipPillMachine.update(
            time: currentTime,
            previousTime: previousObservedTime,
            duration: duration,
            episode: episode,
            isItemReady: isItemReady,
            isSeeking: isSeeking,
            isPlaying: isPlaying,
            autoSkipIntro: prefs.autoSkipIntro,
            autoSkipOutro: prefs.autoSkipOutro,
            tickDelta: tickDelta
        )

        if skipPillPhase != skipPillMachine.phase {
            withAnimation(.easeInOut(duration: 0.16)) {
                skipPillPhase = skipPillMachine.phase
            }
        }

        if let triggeredKind {
            executeSkip(kind: triggeredKind, token: token)
        }
    }

    func cancelAutoSkipCountdown() {
        ShelfHaptics.impact(.light)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            skipPillMachine.cancelAutoSkip()
            skipPillPhase = skipPillMachine.phase
        }
    }

    func performSkipPillAction() {
        guard let kind = skipPillPhase.kind else { return }
        ShelfHaptics.impact(.medium)
        executeSkip(kind: kind, token: generation)
    }

    private func executeSkip(kind: SkipKind, token: UUID) {
        let target: Double?
        switch kind {
        case .opening:
            target = skipPillPhase.target ?? PlaybackIntervalEngine.openingRange(for: episode, duration: duration)?.upperBound
        case .ending:
            target = skipPillPhase.target ?? episode.ending?.stop
        }

        skipPillMachine.markSkipped(kind)
        withAnimation(.easeOut(duration: 0.18)) {
            skipPillPhase = .hidden
        }

        switch kind {
        case .opening:
            guard let target else { return }
            let currentEpisodeID = episode.id
            seek(target) { [weak self] finished in
                guard let self, finished, token == self.generation, self.episode.id == currentEpisodeID else { return }
                self.autoSkippedOpeningEpisodeID = currentEpisodeID
            }
        case .ending:
            autoTriggeredEndingEpisodeID = episode.id
            if let target, duration > 0, target < duration - 2 {
                seek(target)
            } else if next != nil {
                save(completed: true)
                playNext()
            } else {
                save(completed: true)
                if let onPlaybackEndedClose {
                    onPlaybackEndedClose()
                } else {
                    stop(force: true)
                }
            }
        }
    }

    func handleEpisodeFinished() {
        save(completed: true)
        if LibraryStore.shared.preferences.autoPlayNext, next != nil {
            playNext()
        } else {
            controlsVisible = true
        }
    }

    // MARK: - Controls & Gestures

    func toggleControlsVisibility() {
        withAnimation(.easeInOut(duration: 0.25)) {
            controlsVisible.toggle()
        }
        if controlsVisible && isPlaying {
            scheduleControlsAutoHide()
        } else {
            autoHideControlsTask?.cancel()
        }
    }

    func scheduleControlsAutoHide(delaySeconds: Double = 3.5) {
        autoHideControlsTask?.cancel()
        guard isPlaying, !isScrubbingTimeline else { return }
        autoHideControlsTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard let self, !Task.isCancelled, self.isPlaying, !self.isScrubbingTimeline else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                self.controlsVisible = false
            }
        }
    }

    /// Extends the auto-hide timer when opening an in-player Menu (Speed / Quality / Dub)
    /// so controls do not fade out or dismiss the menu while the user is picking an option.
    func holdControlsForMenuInteraction() {
        if !controlsVisible {
            withAnimation(.easeInOut(duration: 0.25)) {
                controlsVisible = true
            }
        }
        scheduleControlsAutoHide(delaySeconds: 12.0)
    }

    func handleTap(normalizedX: CGFloat) {
        if normalizedX >= 0.36 && normalizedX <= 0.64 {
            resetMultiTap()
            toggleControlsVisibility()
            return
        }

        let side: PlayerSeekSide = normalizedX < 0.36 ? .left : .right
        if currentTapSide == side {
            currentTapCount += 1
        } else {
            currentTapSide = side
            currentTapCount = 1
        }

        singleTapTask?.cancel()
        multiTapResetTask?.cancel()

        if currentTapCount == 1 {
            // Short window to distinguish single tap (toggle controls) from multi-tap seek.
            singleTapTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(240))
                guard let self, !Task.isCancelled else { return }
                self.resetMultiTap()
                self.toggleControlsVisibility()
            }
            return
        }

        // Consecutive taps >= 2: 10s, 15s, 20s, 25s...
        let step = MultiTapSeekEngine.incrementalDelta(forTapCount: currentTapCount)
        let total = MultiTapSeekEngine.totalSeconds(forTapCount: currentTapCount)
        let signedDelta = side == .right ? Double(step) : -Double(step)

        ShelfHaptics.impact(.light)
        seekRelativeSilently(by: signedDelta)
        withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) {
            multiTapBubble = MultiTapBubbleState(side: side, totalSeconds: total)
        }

        multiTapResetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard let self, !Task.isCancelled else { return }
            self.resetMultiTap()
        }
    }

    private func resetMultiTap() {
        singleTapTask?.cancel()
        singleTapTask = nil
        multiTapResetTask?.cancel()
        multiTapResetTask = nil
        currentTapSide = nil
        currentTapCount = 0
        withAnimation(.easeOut(duration: 0.2)) {
            multiTapBubble = nil
        }
    }

    func beginLongPressScrub(normalizedX: CGFloat) {
        let direction: PlayerSeekSide = normalizedX >= 0.5 ? .right : .left
        wasPlayingBeforeLongPress = !bufferingMachine.isUserPaused && (
            player.timeControlStatus == .playing || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        )
        ShelfHaptics.impact(.medium)
        updateLongPressScrub(direction: direction, horizontalDelta: 0)
    }

    func updateLongPressScrub(horizontalDelta dx: CGFloat) {
        guard let current = longPressScrub else { return }
        updateLongPressScrub(direction: current.direction, horizontalDelta: dx)
    }

    private func updateLongPressScrub(direction: PlayerSeekSide, horizontalDelta dx: CGFloat) {
        let speed = LongPressSpeedEngine.speed(forHorizontalDelta: dx)
        if let previous = longPressScrub, previous.direction == direction, previous.speed == speed {
            // Avoid spamming playImmediately / cancelling timed scrub on every unchanged drag frame.
            return
        }
        if longPressScrub != nil && longPressScrub?.speed != speed {
            ShelfHaptics.impact(.light)
        }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            longPressScrub = LongPressScrubState(direction: direction, speed: speed)
        }

        longPressApplyCount += 1
        longPressStepTask?.cancel()
        longPressStepTask = nil

        let mode = LongPressSpeedEngine.scrubMode(
            isForward: direction == .right,
            speed: speed,
            canPlayFastForward: player.currentItem?.canPlayFastForward == true,
            canPlayReverse: player.currentItem?.canPlayReverse == true
        )
        switch mode {
        case .nativeRate(let targetRate):
            if targetRate > 0 {
                player.defaultRate = targetRate
                player.playImmediately(atRate: targetRate)
            } else {
                player.rate = targetRate
            }
        case .timedStep(let tickSeconds):
            // HLS streams rarely support negative rates or >2.0x native forward audio;
            // use smooth timed seek stepping instead of choking AVPlayer.
            player.pause()
            longPressStepTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    self.seekRelativeSilently(by: tickSeconds)
                    try? await Task.sleep(for: .milliseconds(120))
                }
            }
        }
    }

    func stopLongPressScrub() {
        guard longPressScrub != nil else { return }
        longPressStepTask?.cancel()
        longPressStepTask = nil
        withAnimation(.easeOut(duration: 0.18)) {
            longPressScrub = nil
        }
        player.defaultRate = rate
        if wasPlayingBeforeLongPress {
            player.playImmediately(atRate: rate)
        } else {
            player.pause()
        }
        updateNowPlayingInfo()
    }

    func setAspectFill(_ fill: Bool) {
        guard isAspectFill != fill else { return }
        ShelfHaptics.impact(.light)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            isAspectFill = fill
        }
        showFeedback(fill ? "На весь экран" : "По размеру")
    }

    func toggleLandscapeRotation() {
        #if os(iOS)
        isLandscapeLocked.toggle()
        ShelfHaptics.impact(.light)
        let target: UIInterfaceOrientationMask = isLandscapeLocked ? .landscape : .portrait
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { _ in }
        }
        #endif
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
            completed: completed || nearEnd,
            inAnime: anime
        )
        lastSaved = Date()
    }

    func togglePlayPause() {
        if player.timeControlStatus == .playing {
            bufferingMachine.setUserPaused(true)
            isStalled = false
            stallWatchdogTask?.cancel()
            player.pause()
            save()
        } else {
            bufferingMachine.setUserPaused(false)
            player.defaultRate = rate
            player.playImmediately(atRate: rate)
            scheduleControlsAutoHide()
        }
    }

    func skip(by delta: Double) {
        seekRelativeSilently(by: delta)
        let sign = delta >= 0 ? "+" : "−"
        let sec = L10n.t("сек", "s")
        showFeedback("\(sign)\(Int(abs(delta))) \(sec)")
    }

    private func seekRelativeSilently(by delta: Double) {
        let current = player.currentTime().seconds
        let base = current.isFinite ? current : time
        let upper = duration > 0 ? duration : max(0, base + delta)
        let target = min(max(0, base + delta), upper)
        seek(target)
    }

    func adjustVolume(by delta: Float) {
        player.volume = min(max(player.volume + delta, 0), 1)
        showFeedback("Громкость \(Int(player.volume * 100))%")
    }

    func setPlaybackRate(_ newRate: Float) {
        let clamped = LongPressSpeedEngine.clampMenuRate(newRate)
        rate = clamped
        player.defaultRate = clamped
        if !bufferingMachine.isUserPaused && longPressScrub == nil {
            if player.timeControlStatus == .playing {
                player.playImmediately(atRate: clamped)
            } else {
                player.rate = clamped
            }
        }
        updateNowPlayingInfo()
        showFeedback("\(clamped.formatted())×")
        scheduleControlsAutoHide()
    }

    func enforcePlaybackRateIfNeeded() {
        guard longPressScrub == nil else { return }
        player.defaultRate = rate
        if !bufferingMachine.isUserPaused && player.timeControlStatus == .playing && abs(player.rate - rate) > 0.01 {
            player.rate = rate
        }
    }

    func playNext() {
        guard let next else { return }
        selectEpisode(next)
    }

    func playPrevious() {
        guard let previous else { return }
        selectEpisode(previous)
    }

    func selectEpisode(_ target: Episode, at position: Double? = nil) {
        guard target.id != episode.id else { return }
        save()
        episode = target
        time = 0
        duration = 0
        pendingSeekTarget = nil
        activeSeekToken = nil
        autoSkippedOpeningEpisodeID = nil
        autoTriggeredEndingEpisodeID = nil
        start(at: position)
    }

    func changeQuality(_ newQuality: VideoQuality) {
        guard newQuality != quality else { return }
        let position = player.currentTime().seconds
        save()
        quality = newQuality
        start(at: position.isFinite ? position : 0)
        scheduleControlsAutoHide()
    }

    func seek(_ seconds: Double, completion: ((Bool) -> Void)? = nil) {
        guard seconds.isFinite, seconds >= 0 else {
            completion?(false)
            return
        }
        let token = generation
        let seekToken = UUID()
        activeSeekToken = seekToken
        isSeeking = true
        pendingSeekTarget = seconds
        time = seconds
        scrubPreviewTime = seconds
        previousObservedTime = seconds
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            Task { @MainActor in
                guard let self, token == self.generation else {
                    completion?(false)
                    return
                }
                if self.activeSeekToken == seekToken {
                    self.activeSeekToken = nil
                    self.isSeeking = false
                    self.pendingSeekTarget = nil
                }
                if finished {
                    self.previousObservedTime = seconds
                }
                self.enforcePlaybackRateIfNeeded()
                self.updateNowPlayingElapsed()
                completion?(finished)
            }
        }
    }

    func skipActiveInterval() {
        performSkipPillAction()
    }

    func saveBookmark(note: String? = nil) {
        let pos = displayTime
        let dubName = LibraryStore.shared.resolvedDub(for: anime).title
        let saved = LibraryStore.shared.addBookmark(
            anime: anime,
            episode: episode,
            dubName: dubName,
            positionSeconds: pos,
            note: note
        )
        let total = Int(max(0, pos))
        let ts = String(format: "%d:%02d", total / 60, total % 60)
        ShelfHaptics.success()
        showFeedback(L10n.t("Закладка · \(ts)", "Bookmark saved · \(ts)"))

        let currentItem = player.currentItem
        let itemTime = currentItem?.currentTime() ?? CMTime(seconds: pos, preferredTimescale: 600)
        let capturedBuffer: CVPixelBuffer? = {
            guard let videoOutput else { return nil }
            if videoOutput.hasNewPixelBuffer(forItemTime: itemTime) {
                return videoOutput.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
            }
            return videoOutput.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
        }()
        let fallbackAsset = currentItem?.asset
        let bookmarkID = saved.id

        Task.detached(priority: .userInitiated) {
            let jpegData = await Self.encodeBookmarkThumbnail(
                pixelBuffer: capturedBuffer,
                fallbackAsset: fallbackAsset,
                at: itemTime
            )
            guard let jpegData else { return }
            await MainActor.run {
                LibraryStore.shared.updateBookmarkThumbnail(id: bookmarkID, thumbnailData: jpegData)
            }
        }
    }

    private nonisolated static let thumbnailCIContext = CIContext(options: [.useSoftwareRenderer: false])

    private nonisolated static func encodeBookmarkThumbnail(
        pixelBuffer: CVPixelBuffer?,
        fallbackAsset: AVAsset?,
        at time: CMTime
    ) async -> Data? {
        if let pixelBuffer {
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let extent = ciImage.extent
            guard extent.width > 0, extent.height > 0 else { return nil }
            let scale = min(1.0, 320.0 / extent.width)
            let scaled = scale < 1.0
                ? ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                : ciImage
            guard let cgImage = thumbnailCIContext.createCGImage(scaled, from: scaled.extent) else {
                return nil
            }
            return encodeJPEG(cgImage: cgImage, quality: 0.62)
        }

        if let fallbackAsset {
            let generator = AVAssetImageGenerator(asset: fallbackAsset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 180)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
            if let result = try? await generator.image(at: time) {
                return encodeJPEG(cgImage: result.image, quality: 0.62)
            }
        }
        return nil
    }

    private nonisolated static func encodeJPEG(cgImage: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest), data.length > 0 else { return nil }
        return data as Data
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

    func stop(force: Bool = false) {
        save()
        stopLongPressScrub()
        resetMultiTap()
        feedbackTask?.cancel()
        autoHideControlsTask?.cancel()
        stallWatchdogTask?.cancel()
        recoveryTask?.cancel()
        aniSkipTask?.cancel()
        dubsFetchTask?.cancel()
        metadataEnrichTask?.cancel()
        skipPillMachine.reset()
        skipPillPhase = .hidden
        lastObserverWallClock = nil
        isSeeking = false
        pendingSeekTarget = nil
        activeSeekToken = nil
        isResolvingStream = false
        isStalled = false
        isItemReady = false
        generation = UUID()
        if force && isPiPActive {
            pipController?.stopPictureInPicture()
            isPiPActive = false
        }
        if force || !isPiPActive {
            player.pause()
            detachObservers()
            clearRemoteCommands()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            player.replaceCurrentItem(with: nil)
        }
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
        if let stalledObserver {
            NotificationCenter.default.removeObserver(stalledObserver)
            self.stalledObserver = nil
        }
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
            self.failedToEndObserver = nil
        }
        if let audioInterruptionObserver {
            NotificationCenter.default.removeObserver(audioInterruptionObserver)
            self.audioInterruptionObserver = nil
        }
        itemStatusObservation = nil
        likelyToKeepUpObservation = nil
        rateObservation = nil
        videoOutput = nil
    }

    // MARK: - Now Playing & Remote Commands

    private func configureRemoteCommands() {
        clearRemoteCommands()
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        remoteCommandTokens.append(center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.bufferingMachine.setUserPaused(false)
                self.player.defaultRate = self.rate
                self.player.playImmediately(atRate: self.rate)
            }
            return .success
        })

        center.pauseCommand.isEnabled = true
        remoteCommandTokens.append(center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.bufferingMachine.setUserPaused(true)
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

extension PlaybackController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.isPiPActive = true }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.isPiPActive = true
            self.onPiPDidStart?()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.isPiPActive = false
            self.refreshVideoRendering()
            self.enforcePlaybackRateIfNeeded()
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            self.isPiPActive = false
            self.controlsVisible = true
            self.onPiPRestoreUI?()
            self.refreshVideoRendering()
            self.enforcePlaybackRateIfNeeded()
            completionHandler(true)
        }
    }
}

// MARK: - Custom AVPlayerLayer Surfaces (iOS + macOS)

#if os(iOS)
/// Native `AVPlayerLayer`-backed UIView (Apple-recommended pattern for PiP & auto-PiP).
/// Using `layerClass == AVPlayerLayer.self` guarantees the layer is never detached or stuck at zero bounds.
private final class PlayerLayerHostUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }
}

private struct PlayerLayerSurface: UIViewRepresentable {
    let controller: PlaybackController
    let isAspectFill: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> PlayerLayerHostUIView {
        let view = PlayerLayerHostUIView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
        controller.bind(playerLayer: view.playerLayer, hostView: view)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.28
        longPress.allowableMovement = 24
        view.addGestureRecognizer(longPress)

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        view.addGestureRecognizer(pinch)

        return view
    }

    func updateUIView(_ uiView: PlayerLayerHostUIView, context: Context) {
        context.coordinator.controller = controller
        let targetGravity: AVLayerVideoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
        if uiView.playerLayer.videoGravity != targetGravity {
            uiView.playerLayer.videoGravity = targetGravity
        }
        controller.bind(playerLayer: uiView.playerLayer, hostView: uiView)
    }

    @MainActor
    final class Coordinator: NSObject {
        var controller: PlaybackController
        private var longPressStartX: CGFloat = 0

        init(controller: PlaybackController) {
            self.controller = controller
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view, view.bounds.width > 0 else { return }
            let x = gesture.location(in: view).x / view.bounds.width
            controller.handleTap(normalizedX: x)
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view, view.bounds.width > 0 else { return }
            let location = gesture.location(in: view)
            switch gesture.state {
            case .began:
                longPressStartX = location.x
                controller.beginLongPressScrub(normalizedX: location.x / view.bounds.width)
            case .changed:
                controller.updateLongPressScrub(horizontalDelta: location.x - longPressStartX)
            case .ended, .cancelled, .failed:
                controller.stopLongPressScrub()
            default:
                break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .changed || gesture.state == .ended else { return }
            if gesture.scale > 1.12 {
                controller.setAspectFill(true)
            } else if gesture.scale < 0.88 {
                controller.setAspectFill(false)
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
private final class PlayerLayerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

private struct PlayerLayerSurface: NSViewRepresentable {
    let controller: PlaybackController
    let isAspectFill: Bool

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView()
        view.playerLayer.videoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
        controller.bind(playerLayer: view.playerLayer)
        return view
    }

    func updateNSView(_ nsView: PlayerLayerNSView, context: Context) {
        let targetGravity: AVLayerVideoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
        if nsView.playerLayer.videoGravity != targetGravity {
            nsView.playerLayer.videoGravity = targetGravity
        }
        controller.bind(playerLayer: nsView.playerLayer)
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

// MARK: - PlayerView

struct PlayerView: View {
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @ObservedObject var playback: PlaybackController
    let isExpanded: Bool
    let onMinimize: () -> Void
    let onClose: () -> Void

    @State private var showEpisodePicker = false
    @State private var showSkipEditor = false
    @State private var showBookmarkNoteAlert = false
    @State private var bookmarkNoteDraft = ""

    private let rates: [Float] = LongPressSpeedEngine.menuRates

    init(
        playback: PlaybackController,
        isExpanded: Bool = true,
        onMinimize: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.playback = playback
        self.isExpanded = isExpanded
        self.onMinimize = onMinimize
        self.onClose = onClose
    }

    var body: some View {
        let controlsShown = playback.controlsVisible && playback.longPressScrub == nil
        ZStack {
            // Edge-to-edge video surface extending behind Dynamic Island / safe areas.
            // Gestures live on this bottom layer so they never wrap or intercept controls/menus.
            PlayerLayerSurface(controller: playback, isAspectFill: playback.isAspectFill)
                .ignoresSafeArea()
                #if os(macOS)
                .onTapGesture { playback.toggleControlsVisibility() }
                #endif

            // Top & bottom legibility scrim gradients fading smoothly with controls.
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.black.opacity(0.48), Color.black.opacity(0.0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 140)
                Spacer()
                LinearGradient(
                    colors: [Color.black.opacity(0.0), Color.black.opacity(0.56)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 170)
            }
            .ignoresSafeArea()
            .opacity(controlsShown ? 1 : 0)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.25), value: controlsShown)

            // Floating Liquid Glass controls overlay — kept mounted with smooth opacity fade
            // so hiding/showing never pops abruptly and open Menus are never torn down mid-tap.
            VStack {
                topBar
                Spacer()
                centerTransport
                Spacer()
                bottomControls
            }
            .padding(.vertical, 10)
            .opacity(controlsShown ? 1 : 0)
            .allowsHitTesting(controlsShown)
            .animation(.easeInOut(duration: 0.25), value: controlsShown)

            // Multi-tap seek bubbles (left / right), rendered above transport controls with upward offset when controls are visible.
            if let bubble = playback.multiTapBubble {
                HStack {
                    if bubble.side == .left {
                        multiTapBubbleView(bubble)
                            .padding(.leading, 34)
                        Spacer()
                    } else {
                        Spacer()
                        multiTapBubbleView(bubble)
                            .padding(.trailing, 34)
                    }
                }
                .offset(y: playback.controlsVisible ? -88 : 0)
                .zIndex(25)
                .allowsHitTesting(false)
                .animation(.spring(response: 0.24, dampingFraction: 0.85), value: playback.controlsVisible)
                .transition(.scale(scale: 0.88).combined(with: .opacity))
            }

            // Unified non-overlapping top HUD corridor (below topBar, well above center transport).
            // Only one transient banner is displayed at a time so toasts never stack or collide with controls.
            VStack {
                if let scrub = playback.longPressScrub {
                    VStack(spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: scrub.direction == .right ? "forward.fill" : "backward.fill")
                                .foregroundStyle(ShelfStyle.accent)
                            Text("\(scrub.speed.formatted(.number.precision(.fractionLength(0...2))))×")
                                .font(.headline.monospacedDigit().bold())
                        }
                        Text(L10n.t("← медленнее · быстрее →", "← slower · faster →"))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .shelfGlass(.tinted(ShelfStyle.accent), in: Capsule())
                    .transition(.move(edge: .top).combined(with: .opacity))
                } else if let feedback = playback.seekFeedback {
                    Text(feedback)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .shelfGlass(.regular, in: Capsule())
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                } else if playback.isResolvingStream {
                    ProgressView()
                        .tint(.white)
                        .padding(14)
                        .shelfGlass(.regular, in: Circle())
                        .transition(.opacity)
                }
                Spacer()
            }
            .padding(.top, topHudCorridorOffset)
            .zIndex(30)
            .allowsHitTesting(false)
            .animation(.spring(response: 0.24, dampingFraction: 0.85), value: playback.controlsVisible)

            // Native Liquid Glass skip pill with animated left-to-right progress fill & inline cancel (xmark).
            if let kind = playback.skipPillPhase.kind {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        ShelfGlassContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                Button {
                                    playback.performSkipPillAction()
                                } label: {
                                    Label(kind.buttonTitle, systemImage: "forward.end.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 11)
                                        .background {
                                            GeometryReader { geo in
                                                let fillWidth = geo.size.width * CGFloat(playback.skipPillPhase.countdownProgress)
                                                Rectangle()
                                                    .fill(ShelfStyle.accent.opacity(0.72))
                                                    .frame(width: max(0, fillWidth), height: geo.size.height)
                                                    .animation(.linear(duration: 0.1), value: playback.skipPillPhase.countdownProgress)
                                            }
                                            .allowsHitTesting(false)
                                        }
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .shelfGlass(.interactive(nil), in: Capsule())

                                if playback.skipPillPhase.isAutoCountingDown {
                                    Button {
                                        playback.cancelAutoSkipCountdown()
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 40, height: 40)
                                    }
                                    .buttonStyle(.plain)
                                    .shelfGlass(.interactive(nil), in: Circle())
                                    .accessibilityLabel("Отменить автопропуск")
                                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                                }
                            }
                        }
                        .padding(.trailing, 16)
                        .padding(.bottom, playback.controlsVisible ? 132 : 28)
                    }
                }
                .zIndex(28)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            // Subtle buffering spinner with optional reload action in the top HUD corridor (never blocks controls).
            if playback.isStalled && !playback.isResolvingStream && playback.error == nil && playback.seekFeedback == nil && playback.longPressScrub == nil {
                VStack {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Button {
                            playback.forceReloadStream()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(ShelfStyle.accent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.t("Перезагрузить поток", "Reload Stream"))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .shelfGlass(.regular, in: Capsule())
                    .padding(.top, topHudCorridorOffset)
                    Spacer()
                }
                .zIndex(29)
                .transition(.opacity)
            }

            // Error overlay card.
            if let error = playback.error {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title)
                        .foregroundStyle(.orange)
                    Text(error)
                        .multilineTextAlignment(.center)
                    Button("Перезагрузить поток") {
                        playback.forceReloadStream()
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
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        #if os(iOS)
        .statusBarHidden(isExpanded)
        .persistentSystemOverlays(isExpanded ? .hidden : .automatic)
        #endif
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-anishelf-demo-opskip") && playback.time < 1 {
                playback.start(at: 42.5)
            }
            if ProcessInfo.processInfo.arguments.contains("-anishelf-player-picker") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    showEpisodePicker = true
                }
            }
        }
        .sheet(isPresented: $showEpisodePicker) {
            PlayerEpisodePickerSheet(
                anime: playback.anime,
                currentEpisodeID: playback.episode.id,
                onSelectEpisode: { selected in
                    playback.selectEpisode(selected)
                    showEpisodePicker = false
                },
                onSelectDub: { dub in
                    playback.switchDub(dub)
                },
                onDismiss: {
                    showEpisodePicker = false
                }
            )
            .equatable()
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 540)
            #endif
        }
        .sheet(isPresented: $showSkipEditor) {
            SkipTimingsEditorSheet(playback: playback) {
                showSkipEditor = false
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 520)
            #endif
        }
        .alert(L10n.t("Закладка с заметкой", "Bookmark with Note"), isPresented: $showBookmarkNoteAlert) {
            TextField(L10n.t("Например: крутой момент", "e.g. Epic scene"), text: $bookmarkNoteDraft)
            Button(L10n.t("Сохранить", "Save")) {
                playback.saveBookmark(note: bookmarkNoteDraft)
                bookmarkNoteDraft = ""
            }
            Button(L10n.t("Отмена", "Cancel"), role: .cancel) {
                bookmarkNoteDraft = ""
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aniShelfDemoGestures)) { _ in
            Task { @MainActor in
                // 1. Multi-tap seek right: 10s -> 15s -> 20s
                playback.handleTap(normalizedX: 0.85)
                try? await Task.sleep(for: .milliseconds(120))
                playback.handleTap(normalizedX: 0.85)
                try? await Task.sleep(for: .milliseconds(220))
                playback.handleTap(normalizedX: 0.85)
                try? await Task.sleep(for: .milliseconds(220))
                playback.handleTap(normalizedX: 0.85)
                try? await Task.sleep(for: .seconds(1.5))

                // 2. Long-press fast playback + horizontal drag 2.0x -> 2.5x -> 3.0x
                playback.beginLongPressScrub(normalizedX: 0.8)
                try? await Task.sleep(for: .milliseconds(850))
                playback.updateLongPressScrub(horizontalDelta: 50)
                try? await Task.sleep(for: .milliseconds(850))
                playback.updateLongPressScrub(horizontalDelta: 95)
                try? await Task.sleep(for: .milliseconds(900))
                playback.stopLongPressScrub()
                try? await Task.sleep(for: .milliseconds(900))

                // 3. Edge-to-edge fullscreen aspect fill under Dynamic Island
                playback.setAspectFill(true)
            }
        }
        .onChange(of: scenePhase) { _, value in
            if value != .active {
                playback.save()
            } else {
                playback.handleForegroundReturn()
            }
        }
        #if os(iOS)
        .accessibilityAction(.magicTap) {
            ShelfHaptics.impact(.medium)
            playback.togglePlayPause()
        }
        #endif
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
            onMinimize()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "fF")) { _ in
            playback.setAspectFill(!playback.isAspectFill)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "sS")) { _ in
            if playback.skipPillPhase.kind != nil {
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

    private func multiTapBubbleView(_ bubble: MultiTapBubbleState) -> some View {
        let sign = bubble.side == .right ? "+" : "−"
        let icon = bubble.side == .right ? "goforward" : "gobackward"
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(ShelfStyle.accent)
            Text("\(sign)\(bubble.totalSeconds) \(L10n.t("сек", "s"))")
                .font(.headline.monospacedDigit().bold())
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .shelfGlass(.regular, in: Capsule())
    }

    private var isPortraitCompactTopBar: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact && verticalSizeClass == .regular
        #else
        return false
        #endif
    }

    private var topHudCorridorOffset: CGFloat {
        if playback.controlsVisible {
            return isPortraitCompactTopBar ? 136 : 78
        }
        return 20
    }

    private var offlineBadge: some View {
        Label(L10n.t("Офлайн", "Offline"), systemImage: "checkmark.circle.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(ShelfStyle.accent)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var minimizeAndCloseButtons: some View {
        HStack(spacing: 8) {
            Button {
                ShelfHaptics.impact(.light)
                onMinimize()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .shelfGlass(.interactive(nil), in: Circle())
            .accessibilityLabel("Свернуть плеер")

            Button {
                ShelfHaptics.impact(.light)
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .shelfGlass(.interactive(nil), in: Circle())
            .accessibilityLabel("Закрыть плеер")
        }
    }

    private var rightActionControls: some View {
        HStack(spacing: 8) {
            DubSwitcherPill(anime: playback.anime, useGlass: true) { dub in
                playback.switchDub(dub)
            }
            .simultaneousGesture(TapGesture().onEnded {
                playback.holdControlsForMenuInteraction()
            })

            if playback.isPiPSupported {
                Button {
                    ShelfHaptics.impact(.light)
                    playback.togglePictureInPicture()
                } label: {
                    Image(systemName: playback.isPiPActive ? "pip.exit" : "pip.enter")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .disabled(!playback.isPiPPossible && !playback.isPiPActive)
                .shelfGlass(.interactive(nil), in: Circle())
                .accessibilityLabel("Картинка в картинке")
            }

            AirPlayRoutePicker()
                .frame(width: 36, height: 36)
                .shelfGlass(.interactive(nil), in: Circle())
                .accessibilityLabel("AirPlay")
        }
    }

    private var topBar: some View {
        ShelfGlassContainer(spacing: 8) {
            if isPortraitCompactTopBar {
                VStack(alignment: .leading, spacing: 8) {
                    // Row 1: Controls & full dub pill
                    HStack(spacing: 8) {
                        minimizeAndCloseButtons
                        Spacer(minLength: 6)
                        rightActionControls
                    }

                    // Row 2: Full-width readable title, episode name, and single-line offline badge
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(playback.anime.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if playback.isOffline {
                                offlineBadge
                            }
                        }
                        Text(playback.episode.title)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .shelfGlass(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            } else {
                HStack(spacing: 8) {
                    minimizeAndCloseButtons

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(playback.anime.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(playback.episode.title)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        if playback.isOffline {
                            offlineBadge
                        }
                    }
                    .layoutPriority(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .shelfGlass(.regular, in: Capsule())

                    rightActionControls
                }
            }
        }
        .padding(.horizontal, 14)
    }

    private var centerTransport: some View {
        ShelfGlassContainer(spacing: 22) {
            HStack(spacing: 22) {
                Button {
                    ShelfHaptics.impact(.light)
                    playback.skip(by: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.title3.weight(.semibold))
                        .frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .shelfGlass(.interactive(nil), in: Circle())
                .accessibilityLabel("Назад на 10 секунд")

                Button {
                    ShelfHaptics.impact(.medium)
                    playback.togglePlayPause()
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title.weight(.bold))
                        .frame(width: 66, height: 66)
                }
                .buttonStyle(.plain)
                .shelfGlass(.interactive(ShelfStyle.accent), in: Circle())
                .accessibilityLabel(playback.isPlaying ? "Пауза" : "Воспроизвести")

                Button {
                    ShelfHaptics.impact(.light)
                    playback.skip(by: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.title3.weight(.semibold))
                        .frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .shelfGlass(.interactive(nil), in: Circle())
                .accessibilityLabel("Вперёд на 10 секунд")
            }
        }
    }

    private var bottomControls: some View {
        VStack(spacing: 10) {
            // Interactive timeline scrubber inside Liquid Glass capsule.
            HStack(spacing: 10) {
                Text(formatTime(playback.displayTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))

                Slider(
                    value: Binding(
                        get: { playback.displayTime },
                        set: { playback.scrubPreviewTime = $0 }
                    ),
                    in: 0...max(playback.duration, 1),
                    onEditingChanged: { editing in
                        if editing {
                            playback.scrubPreviewTime = playback.displayTime
                            playback.isScrubbingTimeline = true
                            playback.controlsVisible = true
                        } else {
                            let target = playback.scrubPreviewTime
                            playback.seek(target)
                            playback.isScrubbingTimeline = false
                            playback.scheduleControlsAutoHide()
                        }
                    }
                )
                .tint(ShelfStyle.accent)
                .accessibilityLabel("Позиция воспроизведения")
                .background {
                    // Subtle OP (teal) and ED (orange) skip-zone markers constrained to the Slider's height.
                    if playback.duration > 0 {
                        GeometryReader { geo in
                            if let op = playback.resolvedTimings.opening?.validRange {
                                let x = CGFloat(op.start / playback.duration) * geo.size.width
                                let w = max(4, CGFloat((op.stop - op.start) / playback.duration) * geo.size.width)
                                Capsule()
                                    .fill(ShelfStyle.accent.opacity(0.45))
                                    .frame(width: min(w, geo.size.width - x), height: 5)
                                    .offset(x: x, y: (geo.size.height - 5) / 2)
                            }
                            if let ed = playback.resolvedTimings.ending, let edStart = ed.start, edStart < playback.duration {
                                let edStop = min(ed.stop ?? playback.duration, playback.duration)
                                let x = CGFloat(edStart / playback.duration) * geo.size.width
                                let w = max(4, CGFloat(max(0, edStop - edStart) / playback.duration) * geo.size.width)
                                Capsule()
                                    .fill(Color.orange.opacity(0.45))
                                    .frame(width: min(w, geo.size.width - x), height: 5)
                                    .offset(x: x, y: (geo.size.height - 5) / 2)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }

                Text(formatTime(playback.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .shelfGlass(.regular, in: Capsule())

            // Control capsule: speed, quality, aspect fill, rotation, OP/ED, episodes, prev/next.
            ShelfGlassContainer(spacing: 10) {
                HStack(spacing: 12) {
                    Menu {
                        Picker(
                            L10n.t("Скорость", "Speed"),
                            selection: Binding(
                                get: { playback.rate },
                                set: { playback.setPlaybackRate($0) }
                            )
                        ) {
                            ForEach(rates, id: \.self) { rate in
                                Text("\(rate.formatted())×").tag(rate)
                            }
                        }
                    } label: {
                        Text("\(playback.rate.formatted())×")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .simultaneousGesture(TapGesture().onEnded {
                        playback.holdControlsForMenuInteraction()
                    })
                    .accessibilityLabel(L10n.t("Скорость воспроизведения", "Playback speed"))

                    let qualities = playback.episode.availableQualities.isEmpty
                        ? VideoQuality.allCases
                        : playback.episode.availableQualities
                    Menu {
                        Picker(
                            L10n.t("Качество", "Quality"),
                            selection: Binding(
                                get: { playback.quality },
                                set: { playback.changeQuality($0) }
                            )
                        ) {
                            ForEach(qualities) { quality in
                                Text(quality.title).tag(quality)
                            }
                        }
                    } label: {
                        Text(playback.quality.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(playback.isOffline ? Color.white.opacity(0.45) : Color.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .simultaneousGesture(TapGesture().onEnded {
                        playback.holdControlsForMenuInteraction()
                    })
                    .disabled(playback.isOffline)
                    .accessibilityLabel(L10n.t("Качество видео", "Video quality"))

                    Button {
                        playback.setAspectFill(!playback.isAspectFill)
                    } label: {
                        Image(systemName: playback.isAspectFill
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(playback.isAspectFill ? "По размеру экрана" : "Заполнить экран")

                    #if os(iOS)
                    Button {
                        playback.toggleLandscapeRotation()
                    } label: {
                        Image(systemName: "rectangle.portrait.rotate")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Повернуть экран")
                    #endif

                    Spacer(minLength: 4)

                    Button {
                        playback.saveBookmark()
                    } label: {
                        Image(systemName: "bookmark")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            bookmarkNoteDraft = ""
                            showBookmarkNoteAlert = true
                        } label: {
                            Label(L10n.t("Закладка с заметкой", "Bookmark with Note"), systemImage: "bookmark.fill")
                        }
                    }
                    .help(L10n.t("Сохранить закладку", "Save Bookmark"))
                    .accessibilityLabel(L10n.t("Сохранить закладку", "Save Bookmark"))

                    Button {
                        ShelfHaptics.impact(.light)
                        showSkipEditor = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .help("Тайминги OP / ED")
                    .accessibilityLabel("OP/ED")

                    Button {
                        ShelfHaptics.impact(.light)
                        showEpisodePicker = true
                    } label: {
                        Label(L10n.t("Серии", "Episodes"), systemImage: "list.bullet")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Выбор серии")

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
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .shelfGlass(.regular, in: Capsule())
            }
        }
        .padding(.horizontal, 14)
        .tint(ShelfStyle.accent)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

/// Equatable wrapper that isolates EpisodePickerView from high-frequency `playback.time` ticks
/// so menus and download buttons inside the sheet never blink or dismiss while video is playing.
private struct PlayerEpisodePickerSheet: View, Equatable {
    let anime: Anime
    let currentEpisodeID: String
    let onSelectEpisode: (Episode) -> Void
    let onSelectDub: (DubTrack) -> Void
    let onDismiss: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.anime == rhs.anime && lhs.currentEpisodeID == rhs.currentEpisodeID
    }

    var body: some View {
        EpisodePickerView(
            anime: anime,
            currentEpisodeID: currentEpisodeID,
            isSheetMode: true,
            onSelectEpisode: onSelectEpisode,
            onSelectDub: onSelectDub,
            onDismiss: onDismiss
        )
    }
}
