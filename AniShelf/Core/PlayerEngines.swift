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

enum LongPressSpeedEngine {
    static let steps: [Float] = [1.25, 1.5, 2.0, 2.5, 3.0, 4.0]
    static let defaultStepIndex = 2 // 2.0×

    static func speed(forHorizontalDelta dx: CGFloat, pixelsPerStep: CGFloat = 45) -> Float {
        guard dx.isFinite, pixelsPerStep > 0 else { return steps[defaultStepIndex] }
        let offset = Int((dx / pixelsPerStep).rounded())
        let index = min(max(defaultStepIndex + offset, 0), steps.count - 1)
        return steps[index]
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
