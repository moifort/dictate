import Foundation

/// The highlights of the statistics page: the last week against the four
/// before it, as the Fitness app compares weeks.
///
/// Timings are medians, never means: one review timeout of eight seconds
/// would otherwise drag a whole week's figure up.
nonisolated struct DictationStats {
    static let recentDays = 7
    static let baselineDays = 28
    /// Below this relative change a trend reads as steady.
    static let steadyThreshold = 0.05

    struct Trend: Equatable {
        enum Direction: Equatable { case up, down, steady }

        /// Over the last seven days; nil without a dictation in them.
        let recent: Double?
        /// Over the four weeks before; nil without a dictation in them.
        let baseline: Double?

        /// Relative change from the baseline; nil without both figures.
        var change: Double? {
            guard let recent, let baseline, baseline > 0 else { return nil }
            return (recent - baseline) / baseline
        }

        var direction: Direction? {
            guard let change else { return nil }
            if abs(change) < DictationStats.steadyThreshold { return .steady }
            return change > 0 ? .up : .down
        }
    }

    /// Average words on the days something was dictated: a weekend off is
    /// not a slower week.
    let wordsPerDay: Trend
    let dictationsPerDay: Trend
    /// Median wait after releasing `fn`, in seconds.
    let latency: Trend
    /// Words per minute of speech.
    let pace: Trend
    /// True before the first dictation ever.
    let isEmpty: Bool
    /// Seconds saved against typing, since the first dictation.
    let timeSaved: TimeInterval

    private struct WindowSummary {
        var words = 0
        var dictations = 0
        var audio: TimeInterval = 0
        var latencies: [Double] = []
        var days: Set<Date> = []

        mutating func add(_ record: DictationRecord, calendar: Calendar) {
            words += record.words
            dictations += 1
            audio += record.audio
            latencies.append(record.latency)
            days.insert(calendar.startOfDay(for: record.date))
        }

        var wordsPerDay: Double? { days.isEmpty ? nil : Double(words) / Double(days.count) }
        var dictationsPerDay: Double? { days.isEmpty ? nil : Double(dictations) / Double(days.count) }
        var latency: Double? { DictationStats.median(latencies) }
        var pace: Double? { DictationSeries.pace(words: words, audio: audio) }
    }

    init(records: [DictationRecord], now: Date = .now, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        isEmpty = records.isEmpty
        let recentLower = calendar.date(byAdding: .day, value: -(Self.recentDays - 1), to: today) ?? today
        let recentUpper = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let baselineLower = calendar.date(byAdding: .day, value: -(Self.recentDays + Self.baselineDays - 1), to: today) ?? today

        var totalTimeSaved: TimeInterval = 0
        var recent = WindowSummary()
        var baseline = WindowSummary()

        for record in records {
            totalTimeSaved += record.timeSaved
            let date = record.date
            if date >= recentLower && date < recentUpper {
                recent.add(record, calendar: calendar)
            } else if date >= baselineLower && date < recentLower {
                baseline.add(record, calendar: calendar)
            }
        }

        timeSaved = totalTimeSaved
        wordsPerDay = Trend(recent: recent.wordsPerDay, baseline: baseline.wordsPerDay)
        dictationsPerDay = Trend(recent: recent.dictationsPerDay, baseline: baseline.dictationsPerDay)
        latency = Trend(recent: recent.latency, baseline: baseline.latency)
        pace = Trend(recent: recent.pace, baseline: baseline.pace)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
