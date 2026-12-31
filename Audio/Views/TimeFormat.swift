import Foundation

nonisolated enum TimeFormat {
    /// Formats a whole number of seconds as "4:05", or "1:02:03" past an hour.
    private static func formatWholeSeconds(_ whole: Int) -> String {
        let clamped = max(0, whole)
        let pattern: Duration.TimeFormatStyle.Pattern = clamped >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(clamped).formatted(.time(pattern: pattern))
    }

    /// Fixed track duration rounded to the nearest second (matching Finder / Apple Music).
    static func duration(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite ? max(0, Int(seconds.rounded())) : 0
        return formatWholeSeconds(whole)
    }

    /// Live playback elapsed position floored to whole seconds.
    static func elapsed(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        return formatWholeSeconds(whole)
    }

    /// Remaining playback time derived from the rounded total minus floored elapsed seconds,
    /// formatted with a true minus sign (e.g. "−2:45"), preventing premature "−0:00".
    static func remaining(elapsed: TimeInterval, duration: TimeInterval) -> String {
        let totalWhole = duration.isFinite ? max(0, Int(duration.rounded())) : 0
        let elapsedWhole = elapsed.isFinite ? max(0, min(Int(elapsed.rounded(.down)), totalWhole)) : 0
        return "\u{2212}" + formatWholeSeconds(totalWhole - elapsedWhole)
    }

    /// Human-readable playlist summary duration: "34 min", "2 hr 14 min", "< 1 min".
    static func summaryDuration(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int((seconds / 60).rounded()))
        if totalMinutes == 0 {
            return "< 1 min"
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 {
            return "\(minutes) min"
        }
        if minutes == 0 {
            return "\(hours) hr"
        }
        return "\(hours) hr \(minutes) min"
    }

    static func trackCount(_ count: Int) -> String {
        switch count {
        case 0: "0 tracks"
        case 1: "1 track"
        default: "\(count) tracks"
        }
    }
}
