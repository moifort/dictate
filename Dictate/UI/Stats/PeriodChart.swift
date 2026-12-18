import Charts
import SwiftUI

/// What the charts share, after the Health app: columns sized by their unit
/// of time, so the whole period fills the card whatever its width; the value
/// axis on the right with its gridlines; a few dates below; and a lollipop
/// under the pointer for an exact figure.
///
/// No figure above the columns: a month of them never fit the window, which
/// is what used to make the charts scroll sideways.
struct PeriodChart<Marks: ChartContent>: View {
    let series: DictationSeries
    /// The tallest column, to keep the value axis honest when every column is empty.
    let peak: Double
    /// The top of the value axis when the period is empty.
    let floor: Double
    /// A value the axis must reach even when no column does, so that charts
    /// swapped in the same place share one scale.
    var ceiling: Double? = nil
    /// What the lollipop reads for a column; nil reads as no dictation.
    let value: (DictationSeries.Bucket) -> String?
    /// The marks of one column; `dimmed` while the pointer rests on another.
    @ChartContentBuilder let marks: (_ bucket: DictationSeries.Bucket, _ dimmed: Bool) -> Marks

    /// Quantized to the hovered bucket's start date so pointer motion within a
    /// column never invalidates the Swift Chart.
    @State private var selectedBucketID: Date?

    private var hoveredBinding: Binding<Date?> {
        Binding(
            get: { selectedBucketID },
            set: { date in
                let bucketID = date.flatMap(series.bucket(containing:))?.id
                if bucketID != selectedBucketID { selectedBucketID = bucketID }
            }
        )
    }

    var body: some View {
        let selected = selectedBucketID.flatMap { id in series.buckets.first { $0.id == id } }
        let chart = Chart {
            ForEach(series.buckets) { bucket in
                marks(bucket, selected != nil && selected != bucket)
            }
            if let selected {
                RuleMark(x: .value("Date", selected.midpoint))
                    .foregroundStyle(.tertiary)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(
                        position: .top, spacing: 4,
                        overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                    ) {
                        Lollipop(value: value(selected), date: StatsFormat.label(selected, in: series.period))
                    }
            }
        }
        .chartXSelection(value: hoveredBinding)
        .chartXScale(domain: series.start...series.end)
        .chartXAxis {
            AxisMarks(values: axisDates) {
                // A date label hangs to the right of its tick by default, as
                // on a time axis; a label that names a column is centred between two ticks.
                AxisValueLabel(format: series.period.axisFormat, centered: series.period.namesColumns)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) {
                AxisGridLine()
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
            }
        }
        .frame(height: 150)
        // Headroom for the lollipop above the tallest column: the annotation
        // may overflow the plot, and lands in this margin.
        .padding(.top, 40)
        if let ceiling, ceiling > 0 {
            chart.chartYScale(domain: 0...StatsFormat.axisTop(ceiling))
        } else if peak > 0 {
            chart.chartYScale(domain: .automatic(includesZero: true))
        } else {
            chart.chartYScale(domain: 0...floor)
        }
    }

    /// Where the ticks go. A week or a year names every column, so the ticks
    /// bound the columns, the end included, and the label is centred between
    /// two of them; the day, the month and the six months mark a scale, so
    /// the label sits at its tick.
    private var axisDates: [Date] {
        let starts = series.buckets.map(\.date)
        switch series.period {
        case .day: return stride(from: 0, to: starts.count, by: 6).map { starts[$0] }
        case .week, .year: return starts + [series.end]
        case .month: return stride(from: 0, to: starts.count, by: 7).map { starts[$0] }
        case .sixMonths:
            let calendar = Calendar.current
            var dates: [Date] = []
            guard var date = calendar.dateInterval(of: .month, for: series.start)?.end else { return dates }
            while date < series.end {
                dates.append(date)
                guard let next = calendar.date(byAdding: .month, value: 1, to: date), next > date else { break }
                date = next
            }
            return dates
        }
    }
}

/// The figure under the pointer and the column it belongs to, floating above
/// the chart as in the Health app.
private struct Lollipop: View {
    let value: String?
    let date: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value ?? String(localized: "Aucune dictée"))
                .font(.system(.callout, design: .rounded, weight: .semibold))
            Text(date)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
    }
}

/// How the dates read under each period. The seven columns of a week are
/// wide enough for "lun."; the twelve of a year only for an initial.
extension StatsPeriod {
    /// True when every column gets its own label, under its middle.
    fileprivate var namesColumns: Bool {
        switch self {
        case .week, .year: true
        case .day, .month, .sixMonths: false
        }
    }

    fileprivate var axisFormat: Date.FormatStyle {
        switch self {
        case .day: .dateTime.hour()
        case .week: .dateTime.weekday(.abbreviated)
        case .month: .dateTime.day()
        case .sixMonths: .dateTime.month(.abbreviated)
        case .year: .dateTime.month(.narrow)
        }
    }
}
