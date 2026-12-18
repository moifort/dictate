import Foundation

/// The span of the statistics page, as the Health app offers it: today by
/// the hour, a week or a month by the day, six months by the week, a year by
/// the month.
nonisolated enum StatsPeriod: String, CaseIterable, Identifiable, Sendable {
    case day, week, month, sixMonths, year

    var id: String { rawValue }

    /// The width of one column.
    var unit: Calendar.Component {
        switch self {
        case .day: .hour
        case .week, .month: .day
        case .sixMonths: .weekOfYear
        case .year: .month
        }
    }

    /// How many columns, the current one included. The day is the exception:
    /// it runs from midnight to midnight, not 24 hours back from now.
    var count: Int {
        switch self {
        case .day: 24
        case .week: 7
        case .month: 30
        case .sixMonths: 26
        case .year: 12
        }
    }
}

/// The dictations of one period, one column per unit of time, as a Health
/// chart draws them. Timings are medians, never means: one review timeout of
/// eight seconds would otherwise drag a whole column up.
nonisolated struct DictationSeries: Equatable {
    struct Bucket: Identifiable, Equatable {
        /// Start of the column.
        let date: Date
        /// Start of the next column.
        let end: Date
        let words: Int
        let dictations: Int
        /// Seconds of speech recorded.
        let audio: TimeInterval
        /// Median transcription time, in seconds.
        let transcription: TimeInterval
        /// Median cleanup time, insertion included, in seconds.
        let enhancement: TimeInterval
        /// Median wait after releasing `fn`, in seconds.
        let latency: TimeInterval
        /// How many dictations each model cleaned up; the ones without
        /// cleanup are not counted.
        let reviewers: [Reviewer: Int]
        /// Seconds saved against typing the same words.
        let timeSaved: TimeInterval

        var id: Date { date }
        var midpoint: Date { date.addingTimeInterval(end.timeIntervalSince(date) / 2) }
        /// Words per minute of speech; nil without speech.
        var pace: Double? { DictationSeries.pace(words: words, audio: audio) }
        /// The part of the cleaned-up dictations each model took, by count,
        /// so a column's cleanup time can be coloured by model.
        func share(of reviewer: Reviewer) -> Double {
            let total = reviewers.values.reduce(0, +)
            guard total > 0 else { return 0 }
            return Double(reviewers[reviewer] ?? 0) / Double(total)
        }
    }

    let period: StatsPeriod
    /// Oldest first, the current column last, empty columns included.
    let buckets: [Bucket]
    /// First instant covered.
    let start: Date
    /// First instant past the last column.
    let end: Date
    let words: Int
    let dictations: Int
    /// Median wait after releasing `fn` over the period, in seconds; nil
    /// without a dictation.
    let latency: TimeInterval?
    /// Words per minute of speech over the period; nil without speech.
    let pace: Double?
    /// The models that cleaned up at least one dictation over the period,
    /// in the order of the settings.
    let reviewers: [Reviewer]
    /// Seconds saved against typing the same words over the period.
    let timeSaved: TimeInterval

    init(records: [DictationRecord], period: StatsPeriod, now: Date = .now, calendar: Calendar = .current) {
        self.period = period
        let unit = period.unit
        let current = calendar.dateInterval(of: unit, for: now)?.start ?? now
        let start: Date
        let end: Date
        if period == .day {
            start = calendar.startOfDay(for: now)
            end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        } else {
            start = calendar.date(byAdding: unit, value: 1 - period.count, to: current) ?? current
            end = calendar.date(byAdding: unit, value: 1, to: current) ?? current
        }
        self.start = start
        self.end = end

        var grouped: [Date: [DictationRecord]] = [:]
        var totalWords = 0
        var totalDictations = 0
        var totalAudio: TimeInterval = 0
        var totalTimeSaved: TimeInterval = 0
        var latencies: [Double] = []
        var usedReviewers: Set<Reviewer> = []

        for record in records where record.date >= start && record.date < end {
            let bucketStart = calendar.dateInterval(of: unit, for: record.date)?.start ?? record.date
            grouped[bucketStart, default: []].append(record)
            totalWords += record.words
            totalDictations += 1
            totalAudio += record.audio
            totalTimeSaved += record.timeSaved
            latencies.append(record.latency)
            if let reviewer = record.reviewer { usedReviewers.insert(reviewer) }
        }

        var buckets: [Bucket] = []
        buckets.reserveCapacity(period.count)
        var date = start
        while date < end {
            let next =
                calendar.dateInterval(of: unit, for: date)?.end
                ?? calendar.date(byAdding: unit, value: 1, to: date)
                ?? end
            guard next > date else { break }
            buckets.append(Self.bucket(from: date, to: next, grouped[date] ?? []))
            date = next
        }
        self.buckets = buckets

        words = totalWords
        dictations = totalDictations
        latency = DictationStats.median(latencies)
        pace = Self.pace(words: totalWords, audio: totalAudio)
        reviewers = Reviewer.allCases.filter(usedReviewers.contains)
        timeSaved = totalTimeSaved
    }

    /// The column an instant falls in, if any.
    func bucket(containing date: Date) -> Bucket? {
        buckets.first { $0.date <= date && date < $0.end }
    }

    private static func bucket(from start: Date, to end: Date, _ records: [DictationRecord]) -> Bucket {
        guard !records.isEmpty else {
            return Bucket(
                date: start, end: end, words: 0, dictations: 0, audio: 0,
                transcription: 0, enhancement: 0, latency: 0, reviewers: [:], timeSaved: 0
            )
        }
        var words = 0
        var audio: TimeInterval = 0
        var timeSaved: TimeInterval = 0
        var transcriptions: [Double] = []
        var enhancements: [Double] = []
        var latencies: [Double] = []
        transcriptions.reserveCapacity(records.count)
        enhancements.reserveCapacity(records.count)
        latencies.reserveCapacity(records.count)
        var reviewers: [Reviewer: Int] = [:]
        for record in records {
            words += record.words
            audio += record.audio
            timeSaved += record.timeSaved
            transcriptions.append(record.transcription)
            enhancements.append((record.enhancement ?? 0) + record.insertion)
            latencies.append(record.latency)
            if let reviewer = record.reviewer { reviewers[reviewer, default: 0] += 1 }
        }
        return Bucket(
            date: start,
            end: end,
            words: words,
            dictations: records.count,
            audio: audio,
            transcription: DictationStats.median(transcriptions) ?? 0,
            enhancement: DictationStats.median(enhancements) ?? 0,
            latency: DictationStats.median(latencies) ?? 0,
            reviewers: reviewers,
            timeSaved: timeSaved
        )
    }

    static func pace(words: Int, audio: TimeInterval) -> Double? {
        guard audio > 0 else { return nil }
        return Double(words) / (audio / 60)
    }
}
