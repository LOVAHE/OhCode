import Charts
import SwiftUI

struct UsageRunwayChart: View {
  enum Size: Equatable {
    case compact
    case detail
  }

  let runway: UsageRunway
  let tone: Color
  let size: Size
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .caption) private var compactHeight: CGFloat = 40
  @ScaledMetric(relativeTo: .caption) private var detailHeight: CGFloat = 150

  private static let warning = DrawerUsageTone.warning.color
  private static let historySeries = "Used so far"
  private static let projectedSeries = "Forecast"
  private static let exhaustedSeries = "Run out"

  var body: some View {
    Group {
      switch size {
      case .compact:
        chart
          .chartXAxis(.hidden)
          .chartYAxis(.hidden)
          .frame(height: compactHeight)
      case .detail:
        chart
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
            AxisMarks(position: .trailing, values: [0, 0.5, 1]) { value in
              AxisGridLine()
                .foregroundStyle(Color.secondary.opacity(gridOpacity))
              AxisValueLabel {
                if let fraction = value.as(Double.self) {
                  Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
              }
            }
          }
          .frame(height: detailHeight)
      }
    }
    .animation(Motion.layout.animation(reduceMotion: reduceMotion), value: runway)
    .accessibilityHidden(true)
  }

  private var chart: some View {
    Chart {
      if let exhaustsAt = runway.exhaustsAt {
        RectangleMark(
          xStart: .value("Time", exhaustsAt),
          xEnd: .value("Time", runway.resetsAt),
          yStart: .value("Left", 0.0),
          yEnd: .value("Left", 1.0)
        )
        .foregroundStyle(Self.warning.opacity(tintOpacity))
      }
      RuleMark(y: .value("Left", 0.0))
        .foregroundStyle(Color.secondary.opacity(baselineOpacity))
        .lineStyle(StrokeStyle(lineWidth: 1))
      RuleMark(x: .value("Now", runway.now))
        .foregroundStyle(Color.secondary.opacity(gridOpacity))
        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
      ForEach(runway.spread, id: \.date) { sample in
        AreaMark(
          x: .value("Time", sample.date),
          yStart: .value("Low", sample.low),
          yEnd: .value("High", sample.high)
        )
        .foregroundStyle(tone.opacity(spreadOpacity))
        .interpolationMethod(.monotone)
      }
      ForEach(runway.history, id: \.date) { sample in
        LineMark(
          x: .value("Time", sample.date),
          y: .value("Left", sample.remaining),
          series: .value("Series", Self.historySeries)
        )
        .foregroundStyle(Color.secondary)
        .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .interpolationMethod(.monotone)
      }
      ForEach(runway.projected, id: \.date) { sample in
        LineMark(
          x: .value("Time", sample.date),
          y: .value("Left", sample.remaining),
          series: .value("Series", Self.projectedSeries)
        )
        .foregroundStyle(tone)
        .lineStyle(projectedStroke)
        .interpolationMethod(.monotone)
      }
      ForEach(runway.exhausted, id: \.date) { sample in
        LineMark(
          x: .value("Time", sample.date),
          y: .value("Left", sample.remaining),
          series: .value("Series", Self.exhaustedSeries)
        )
        .foregroundStyle(Self.warning)
        .lineStyle(projectedStroke)
      }
      PointMark(x: .value("Time", runway.now), y: .value("Left", runway.currentRemaining))
        .foregroundStyle(tone)
        .symbolSize(size == .compact ? 20 : 36)
      if let exhaustsAt = runway.exhaustsAt {
        PointMark(x: .value("Time", exhaustsAt), y: .value("Left", 0.0))
          .foregroundStyle(Self.warning)
          .symbolSize(size == .compact ? 30 : 48)
          .annotation(
            position: .top,
            alignment: .center,
            spacing: 4,
            overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
          ) {
            if size == .detail {
              Text(UsageRunwayText.moment(exhaustsAt, now: runway.now))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Self.warning)
            }
          }
      } else if size == .detail, let last = runway.projected.last {
        PointMark(x: .value("Time", last.date), y: .value("Left", last.remaining))
          .foregroundStyle(tone)
          .symbolSize(36)
          .annotation(
            position: .top,
            alignment: .trailing,
            spacing: 4,
            overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
          ) {
            Text(last.remaining.formatted(.percent.precision(.fractionLength(0))))
              .font(.caption2.weight(.semibold).monospacedDigit())
              .foregroundStyle(.secondary)
          }
      }
    }
    .chartXScale(domain: runway.start...runway.resetsAt)
    .chartYScale(domain: 0...1)
    .chartLegend(.hidden)
  }

  private var projectedStroke: StrokeStyle {
    let width: CGFloat = size == .compact ? 2 : 2.5
    return runway.isRough
      ? StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: [4, 3])
      : StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
  }

  private var xAxisFormat: Date.FormatStyle {
    runway.resetsAt.timeIntervalSince(runway.start) > 36 * 3_600
      ? .dateTime.weekday(.abbreviated)
      : .dateTime.hour()
  }

  private var isHighContrast: Bool { contrast == .increased }
  private var spreadOpacity: Double { isHighContrast ? 0.32 : 0.18 }
  private var tintOpacity: Double { isHighContrast ? 0.2 : 0.1 }
  private var gridOpacity: Double { isHighContrast ? 0.5 : 0.3 }
  private var baselineOpacity: Double { isHighContrast ? 0.8 : 0.5 }
}
