import CoreGraphics
import Foundation

enum PlaybackIntervalEngine {
    enum EndingReason: Equatable {
        case endingInterval
        case fallbackTail
    }

    enum IntervalAction: Equatable {
        case none
        case skipOpening(to: Double)
        case finishAndAdvance(reason: EndingReason)
    }

    /// Returns a validated opening interval clamped against the episode duration (if known).
    static func openingRange(for episode: Episode, duration: Double) -> ClosedRange<Double>? {
        guard let start = episode.opening?.start,
              let stop = episode.opening?.stop,
              start.isFinite, stop.isFinite,
              start >= 0, stop > start, stop <= 86_400 else {
            return nil
        }
        if duration.isFinite && duration > 0 {
            guard start < duration else { return nil }
            let clampedStop = min(stop, duration)
            guard clampedStop > start else { return nil }
            return start...clampedStop
        }
        return start...stop
    }

    /// Returns the timestamp when the ending begins (either AniLiberty `ending.start`
    /// or a sensible fallback tail when the ending interval is missing/invalid).
    static func endingTriggerTime(
        for episode: Episode,
        duration: Double,
        fallbackTailSeconds: Double = 15
    ) -> Double? {
        let hasKnownDuration = duration.isFinite && duration > 0 && duration <= 86_400

        if let start = episode.ending?.start,
           start.isFinite, start >= 0, start <= 86_400 {
            let stopIsValid: Bool
            if let stop = episode.ending?.stop {
                stopIsValid = stop.isFinite && stop > start && stop <= 86_400
                    && (!hasKnownDuration || stop <= duration + 10)
            } else {
                // AniLiberty frequently omits `ending.stop` (null) to mean "until end of episode".
                stopIsValid = true
            }
            if stopIsValid && (!hasKnownDuration || start < duration) {
                return start
            }
        }

        // Sensible fallback: only trigger on full-length episodes (>= 3 min) in the final N seconds.
        if hasKnownDuration && duration >= 180 && fallbackTailSeconds > 0 && fallbackTailSeconds < duration {
            return duration - fallbackTailSeconds
        }
        return nil
    }

    static func evaluate(
        time: Double,
        duration: Double,
        episode: Episode,
        autoSkipIntro: Bool,
        autoSkipOutro: Bool,
        alreadySkippedOpening: Bool,
        alreadyTriggeredEnding: Bool,
        fallbackTailSeconds: Double = 15
    ) -> IntervalAction {
        guard time.isFinite, time >= 0 else { return .none }

        if autoSkipIntro,
           !alreadySkippedOpening,
           let range = openingRange(for: episode, duration: duration),
           time >= range.lowerBound,
           time < range.upperBound {
            return .skipOpening(to: range.upperBound)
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
