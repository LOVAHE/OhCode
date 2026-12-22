import SwiftUI

struct TokenActivitySections: View {
  let activity: OMPReport.Activity
  @State private var mode = TokenActivityMode.daily

  var body: some View {
    Section {
      TokenActivityTiles(figures: activity.figures)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
    Section("Token Activity") {
      VStack(spacing: 16) {
        Picker("Show", selection: $mode) {
          ForEach(TokenActivityMode.allCases) { mode in
            Text(mode.rawValue).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("statistics-activity-mode")
        TimelineView(.everyMinute) { context in
          TokenActivityHeatmap(grid: TokenActivityGrid(activity, now: context.date), mode: mode)
        }
      }
      .padding(.vertical, 8)
    }
  }
}

private struct TokenActivityTiles: View {
  let figures: [StatisticsFigure]
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private static let spacing: CGFloat = 12

  var body: some View {
    let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
    VStack(spacing: Self.spacing) {
      ForEach(Array(stride(from: 0, to: figures.count, by: columns)), id: \.self) { row in
        HStack(spacing: Self.spacing) {
          ForEach(figures[row..<min(row + columns, figures.count)]) { figure in
            tile(figure)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func tile(_ figure: StatisticsFigure) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(figure.value)
        .font(.title3.weight(.semibold).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
      Text(figure.title)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 18)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 26, style: .continuous))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(figure.title)
    .accessibilityValue(figure.value)
  }
}

private struct TokenActivityHeatmap: View {
  let grid: TokenActivityGrid
  let mode: TokenActivityMode
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .caption) private var labelHeight: CGFloat = 16

  private static let gap: CGFloat = 3
  private static let strengths = [0.25, 0.5, 0.75, 1]

  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: Self.gap) {
        ForEach(grid.weeks) { week in
          VStack(spacing: Self.gap) {
            ForEach(week.days) { day in
              RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(fill(day.levels[mode] ?? 0))
                .aspectRatio(1, contentMode: .fit)
            }
          }
        }
      }
      HStack(spacing: Self.gap) {
        ForEach(grid.weeks) { week in
          Color.clear
            .frame(height: labelHeight)
            .overlay {
              if let month = week.month {
                Text(month)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .fixedSize()
              }
            }
        }
      }
    }
    .frame(maxWidth: 560)
    .frame(maxWidth: .infinity)
    .animation(Motion.dim.animation(reduceMotion: reduceMotion), value: mode)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Token activity for the last \(TokenActivityGrid.weekCount) weeks")
  }

  private func fill(_ level: Int) -> AnyShapeStyle {
    level == 0
      ? AnyShapeStyle(Color(.tertiarySystemFill))
      : AnyShapeStyle(ThemePalette.accent.opacity(Self.strengths[level - 1]))
  }
}
