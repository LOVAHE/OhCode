import Charts
import SwiftUI

struct StatisticsChart: View {
  let timeline: StatisticsTimeline
  let measure: StatisticsMeasure
  let range: OMPReportRange
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .caption) private var height: CGFloat = 180

  var body: some View {
    Chart(timeline.bars) { bar in
      RectangleMark(
        xStart: .value("Time", bar.start.addingTimeInterval(bar.inset)),
        xEnd: .value("Time", bar.end.addingTimeInterval(-bar.inset)),
        yStart: .value(measure.title, 0.0),
        yEnd: .value(measure.title, measure.value(bar))
      )
      .foregroundStyle(ThemePalette.accent)
      .cornerRadius(2)
      .accessibilityLabel(barLabel(bar))
      .accessibilityValue(measure.text(bar))
    }
    .chartXScale(domain: timeline.domain)
    .chartLegend(.hidden)
    .chartXAxis {
      AxisMarks(values: .automatic(desiredCount: 4)) { _ in
        AxisGridLine()
          .foregroundStyle(Color.secondary.opacity(gridOpacity))
        AxisValueLabel(format: xAxisFormat)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
    .chartYAxis {
      AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
        AxisGridLine()
          .foregroundStyle(Color.secondary.opacity(gridOpacity))
        AxisValueLabel {
          if let amount = value.as(Double.self) {
            Text(measure.axisText(amount))
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
      }
    }
    .frame(height: height)
    .animation(Motion.layout.animation(reduceMotion: reduceMotion), value: measure)
    .animation(Motion.layout.animation(reduceMotion: reduceMotion), value: timeline)
  }

  private var xAxisFormat: Date.FormatStyle {
    switch range {
    case .today, .day: .dateTime.hour()
    case .week: .dateTime.weekday(.abbreviated)
    case .month, .quarter: .dateTime.month(.abbreviated).day()
    case .all: isLong ? .dateTime.month(.abbreviated).year() : .dateTime.month(.abbreviated).day()
    }
  }

  private var isLong: Bool {
    timeline.domain.upperBound.timeIntervalSince(timeline.domain.lowerBound) > 300 * 86_400
  }

  private func barLabel(_ bar: StatisticsTimeline.Bar) -> String {
    range.isHourly
      ? bar.start.formatted(date: .omitted, time: .shortened)
      : bar.start.formatted(date: .abbreviated, time: .omitted)
  }

  private var gridOpacity: Double { contrast == .increased ? 0.5 : 0.3 }
}
