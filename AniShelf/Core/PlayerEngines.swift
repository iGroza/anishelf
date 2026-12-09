import CoreGraphics
import Foundation

enum PlaybackIntervalEngine {
    enum EndingReason: Equatable {
        case endingInterval
        case fallbackTail
    }

    enum IntervalAction: Equatable {
        case none
        case skipOpening(from: Double, to: Double)
        case finishAndAdvance(reason: EndingReason)
    }

    /// Maximum reasonable opening length (5 minutes) to guard against bad metadata.
    static let maxReasonableOpeningDuration: Double = 300

    /// Returns a validated opening interval clamped against the known episode duration.
    static func openingRange(for episode: Episode, duration: Double) -> ClosedRange<Double>? {
        guard duration.isFinite, duration > 0, duration <= 86_400 else {
            return nil
        }
        guard let start = episode.opening?.start,
              let stop = episode.opening?.stop,
              start.isFinite, stop.isFinite,
              start >= 0, stop > start, stop <= 86_400,
              start < duration else {
            return nil
        }
        let clampedStop = min(stop, duration)
        let length = clampedStop - start
        guard length >= 5, length <= maxReasonableOpeningDuration else {
            return nil
        }
        return start...clampedStop
    }

    /// Returns the timestamp when the ending begins (either AniLiberty/Kodik `ending.start`
    /// or a sensible fallback tail when the ending interval is missing/invalid).
    static func endingTriggerTime(
        for episode: Episode,
        duration: Double,
        fallbackTailSeconds: Double = 15
    ) -> Double? {
        guard duration.isFinite, duration > 0, duration <= 86_400 else {
            return nil
        }

        if let start = episode.ending?.start,
           start.isFinite, start >= 0, start < duration, start <= 86_400 {
            let stopIsValid: Bool
            if let stop = episode.ending?.stop {
                stopIsValid = stop.isFinite && stop > start && stop <= duration + 10 && stop <= 86_400
            } else {
                // AniLiberty frequently omits `ending.stop` (null) to mean "until end of episode".
                stopIsValid = true
            }
            if stopIsValid {
                return start
            }
        }

        // Sensible fallback: only trigger on full-length episodes (>= 3 min) in the final N seconds.
        if duration >= 180 && fallbackTailSeconds > 0 && fallbackTailSeconds < duration {
            return duration - fallbackTailSeconds
        }
        return nil
    }

    static func evaluate(
        time: Double,
        previousTime: Double?,
        duration: Double,
        episode: Episode,
        isItemReady: Bool,
        isSeeking: Bool,
        autoSkipIntro: Bool,
        autoSkipOutro: Bool,
        alreadySkippedOpening: Bool,
        alreadyTriggeredEnding: Bool,
        fallbackTailSeconds: Double = 15
    ) -> IntervalAction {
        guard isItemReady, !isSeeking,
              time.isFinite, time >= 0,
              duration.isFinite, duration > 0 else {
            return .none
        }

        if autoSkipIntro,
           !alreadySkippedOpening,
           let range = openingRange(for: episode, duration: duration),
           time >= range.lowerBound,
           time < range.upperBound {
            let start = range.lowerBound
            let enteredNaturally: Bool
            if start <= 1.0 {
                // Opening starts at beginning of episode (0s..1s): only trigger near start,
                // never if user resumed or scrubbed deep into the opening.
                enteredNaturally = time <= 2.0 && (previousTime ?? 0) <= 2.0
            } else if let prev = previousTime {
                // Playback naturally crossed `start` from just before `start`.
                enteredNaturally = prev < start && time >= start && (time - prev) <= 3.0
            } else {
                enteredNaturally = false
            }

            if enteredNaturally {
                return .skipOpening(from: start, to: range.upperBound)
            }
        }

        if autoSkipOutro,
           !alreadyTriggeredEnding,
           let trigger = endingTriggerTime(for: episode, duration: duration, fallbackTailSeconds: fallbackTailSeconds),
           time >= trigger {
            let hasExplicitEnding = episode.ending?.start.map { abs($0 - trigger) < 0.001 } ?? false
            return .finishAndAdvance(reason: hasExplicitEnding ? .endingInterval : .fallbackTail)
        }

        return .none
    }
}

enum MultiTapSeekEngine {
    static func totalSeconds(forTapCount count: Int) -> Int {
        guard count >= 2 else { return 0 }
        return 10 + 5 * (count - 2)
    }

    static func incrementalDelta(forTapCount count: Int) -> Int {
        guard count >= 2 else { return 0 }
        return count == 2 ? 10 : 5
    }
}

enum LongPressScrubMode: Equatable {
    case nativeRate(Float)
    case timedStep(secondsPerTick: Double)
}

enum LongPressSpeedEngine {
    static let steps: [Float] = [1.25, 1.5, 2.0, 2.5, 3.0, 4.0]
    static let defaultStepIndex = 2 // 2.0×
    static let menuRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    static let maxNativeHLSRate: Float = 2.0
    static let stepTickIntervalSeconds: Double = 0.12

    static func clampMenuRate(_ rate: Float) -> Float {
        min(max(rate, 0.5), maxNativeHLSRate)
    }

    static func speed(forHorizontalDelta dx: CGFloat, pixelsPerStep: CGFloat = 45) -> Float {
        guard dx.isFinite, pixelsPerStep > 0 else { return steps[defaultStepIndex] }
        let offset = Int((dx / pixelsPerStep).rounded())
        let index = min(max(defaultStepIndex + offset, 0), steps.count - 1)
        return steps[index]
    }

    /// Chooses whether long-press scrub should use native AVPlayer rate or smooth timed stepping.
    /// On iOS/macOS HLS streams, native audio playback is reliable up to 2.0×; faster forward rates
    /// (> 2.0×) require `canPlayFastForward` and otherwise fall back to smooth timed seeking.
    static func scrubMode(
        isForward: Bool,
        speed: Float,
        canPlayFastForward: Bool,
        canPlayReverse: Bool
    ) -> LongPressScrubMode {
        let clampedSpeed = max(0.5, speed)
        if isForward {
            if clampedSpeed <= maxNativeHLSRate || canPlayFastForward {
                return .nativeRate(clampedSpeed)
            }
            return .timedStep(secondsPerTick: Double(clampedSpeed) * 0.24)
        } else {
            if canPlayReverse {
                return .nativeRate(-clampedSpeed)
            }
            return .timedStep(secondsPerTick: -Double(clampedSpeed) * 0.24)
        }
    }
}

/// Bounded automatic recovery guard for HLS stalls, expiring Kodik URLs, and background interruptions.
struct PlaybackRecoveryGuard: Equatable {
    let maxAttempts: Int
    private(set) var attempts: Int = 0
    private(set) var lastResumeTime: Double = 0

    init(maxAttempts: Int = 3) {
        self.maxAttempts = max(1, maxAttempts)
    }

    mutating func requestRecovery(currentTime: Double) -> (shouldRetry: Bool, resumeTime: Double, attemptNumber: Int) {
        let safeTime = (currentTime.isFinite && currentTime >= 0) ? currentTime : lastResumeTime
        lastResumeTime = safeTime
        guard attempts < maxAttempts else {
            return (false, safeTime, attempts)
        }
        attempts += 1
        return (true, safeTime, attempts)
    }

    mutating func markPlaybackHealthy() {
        attempts = 0
    }

    mutating func resetForNewEpisode() {
        attempts = 0
        lastResumeTime = 0
    }
}

// MARK: - Native Liquid Glass Skip Pill State Machine

enum SkipKind: String, Equatable, Hashable {
    case opening
    case ending

    var buttonTitle: String {
        switch self {
        case .opening: return L10n.t("Пропустить опенинг", "Skip Opening")
        case .ending: return L10n.t("Пропустить эндинг", "Skip Ending")
        }
    }
}

enum SkipPillPhase: Equatable {
    case hidden
    case autoCountdown(kind: SkipKind, target: Double, progress: Double)
    case manualOnly(kind: SkipKind, target: Double)

    var kind: SkipKind? {
        switch self {
        case .hidden: return nil
        case .autoCountdown(let kind, _, _), .manualOnly(let kind, _): return kind
        }
    }

    var target: Double? {
        switch self {
        case .hidden: return nil
        case .autoCountdown(_, let target, _), .manualOnly(_, let target): return target
        }
    }

    var countdownProgress: Double {
        if case .autoCountdown(_, _, let progress) = self { return progress }
        return 0
    }

    var isAutoCountingDown: Bool {
        if case .autoCountdown = self { return true }
        return false
    }
}

struct SkipPillStateMachine {
    let countdownDuration: Double
    private(set) var phase: SkipPillPhase = .hidden
    private var cancelledKinds: Set<SkipKind> = []
    private var completedKinds: Set<SkipKind> = []
    private var countdownElapsed: Double = 0

    init(countdownDuration: Double = 3.5) {
        self.countdownDuration = max(0.5, countdownDuration)
    }

    mutating func reset() {
        phase = .hidden
        cancelledKinds.removeAll()
        completedKinds.removeAll()
        countdownElapsed = 0
    }

    mutating func cancelAutoSkip() {
        guard case .autoCountdown(let kind, let target, _) = phase else { return }
        cancelledKinds.insert(kind)
        countdownElapsed = 0
        phase = .manualOnly(kind: kind, target: target)
    }

    mutating func markSkipped(_ kind: SkipKind) {
        completedKinds.insert(kind)
        countdownElapsed = 0
        phase = .hidden
    }

    /// Evaluates current playback position and advances any active auto-skip countdown.
    /// Returns a `SkipKind` to execute immediately when the countdown completes (`progress >= 1.0`).
    mutating func update(
        time: Double,
        previousTime: Double?,
        duration: Double,
        episode: Episode,
        isItemReady: Bool,
        isSeeking: Bool,
        isPlaying: Bool,
        autoSkipIntro: Bool,
        autoSkipOutro: Bool,
        tickDelta: Double
    ) -> SkipKind? {
        guard isItemReady, !isSeeking,
              time.isFinite, time >= 0,
              duration.isFinite, duration > 0 else {
            return nil
        }

        // Determine active interval containing `time`.
        let active: (kind: SkipKind, start: Double, stop: Double)?
        if let op = PlaybackIntervalEngine.openingRange(for: episode, duration: duration),
           time >= op.lowerBound, time < op.upperBound {
            active = (.opening, op.lowerBound, op.upperBound)
        } else if let edStart = PlaybackIntervalEngine.endingTriggerTime(for: episode, duration: duration) {
            let edStop = min(episode.ending?.stop ?? duration, duration)
            if edStop > edStart && time >= edStart && time < edStop {
                active = (.ending, edStart, edStop)
            } else {
                active = nil
            }
        } else {
            active = nil
        }

        guard let active else {
            if phase != .hidden {
                phase = .hidden
                countdownElapsed = 0
            }
            return nil
        }

        // Continue active countdown for the same interval kind.
        if case .autoCountdown(let currentKind, _, _) = phase, currentKind == active.kind {
            if isPlaying && tickDelta.isFinite && tickDelta > 0 {
                countdownElapsed += tickDelta
            }
            let progress = min(1.0, max(0.0, countdownElapsed / countdownDuration))
            if progress >= 1.0 {
                completedKinds.insert(active.kind)
                countdownElapsed = 0
                phase = .hidden
                return active.kind
            }
            phase = .autoCountdown(kind: active.kind, target: active.stop, progress: progress)
            return nil
        }

        let autoEnabled = (active.kind == .opening) ? autoSkipIntro : autoSkipOutro
        let suppressed = cancelledKinds.contains(active.kind) || completedKinds.contains(active.kind)

        let enteredNaturally: Bool
        if active.kind == .opening && active.start <= 1.0 {
            enteredNaturally = time <= 2.0 && (previousTime ?? 0) <= 2.0
        } else if let prev = previousTime {
            enteredNaturally = prev < active.start && time >= active.start && (time - prev) <= 3.0
        } else {
            enteredNaturally = false
        }

        if autoEnabled && !suppressed && enteredNaturally {
            countdownElapsed = 0
            phase = .autoCountdown(kind: active.kind, target: active.stop, progress: 0)
        } else {
            countdownElapsed = 0
            phase = .manualOnly(kind: active.kind, target: active.stop)
        }
        return nil
    }
}

/// Pure, testable state machine for AVPlayer buffering & stall auto-recovery:
/// distinguishes user-initiated pause from stalls, nudges at ~5.5s, reloads item at ~12s
/// with capped exponential backoff, and resets retries once playback advances > 5s.
struct BufferingRecoveryMachine: Equatable {
    enum Action: Equatable {
        case none
        case resumeImmediately
        case gentleNudge
        case reloadItem(attempt: Int, backoffSeconds: Double)
        case giveUp
    }

    let maxReloadAttempts: Int
    private(set) var isUserPaused: Bool = false
    private(set) var stalledElapsed: Double = 0
    private(set) var didNudge: Bool = false
    private(set) var reloadAttempts: Int = 0
    private(set) var healthyProgressAccumulated: Double = 0

    init(maxReloadAttempts: Int = 3) {
        self.maxReloadAttempts = max(1, maxReloadAttempts)
    }

    mutating func setUserPaused(_ paused: Bool) {
        isUserPaused = paused
        if paused {
            stalledElapsed = 0
            didNudge = false
        }
    }

    mutating func onLikelyToKeepUp(playerRate: Float) -> Action {
        guard !isUserPaused, playerRate == 0 else { return .none }
        stalledElapsed = 0
        didNudge = false
        return .resumeImmediately
    }

    mutating func onStallTick(deltaSeconds: Double) -> Action {
        guard !isUserPaused, deltaSeconds.isFinite, deltaSeconds > 0 else { return .none }
        stalledElapsed += deltaSeconds
        if stalledElapsed >= 12.0 {
            stalledElapsed = 0
            didNudge = false
            if reloadAttempts < maxReloadAttempts {
                reloadAttempts += 1
                let backoff = pow(2.0, Double(reloadAttempts - 1))
                return .reloadItem(attempt: reloadAttempts, backoffSeconds: backoff)
            }
            return .giveUp
        }
        if !didNudge && stalledElapsed >= 5.5 {
            didNudge = true
            return .gentleNudge
        }
        return .none
    }

    mutating func onPlaybackAdvanced(deltaSeconds: Double) {
        guard deltaSeconds.isFinite, deltaSeconds > 0 else { return }
        stalledElapsed = 0
        didNudge = false
        healthyProgressAccumulated += deltaSeconds
        if healthyProgressAccumulated > 5.0 {
            reloadAttempts = 0
            healthyProgressAccumulated = 0
        }
    }

    mutating func reset() {
        isUserPaused = false
        stalledElapsed = 0
        didNudge = false
        reloadAttempts = 0
        healthyProgressAccumulated = 0
    }
}
