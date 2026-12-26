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
  @State private var picked: Date?
  @State private var clearsOnLift = false
  @State private var width: CGFloat = 0

  private static let ringOutset: CGFloat = 2.5
  private static let touchOutset: CGFloat = 8

  var body: some View {
    let pickedCell = picked.flatMap { grid.cell(on: $0) }
    let cell = pickedCell ?? grid.today
    let tokens = StatisticsText.activityTokens(grid.tokens(in: cell, mode: mode))
    let title = grid.title(of: cell, mode: mode)
    VStack(spacing: 12) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(tokens)
          .fontWeight(.semibold)
          .monospacedDigit()
        Spacer(minLength: 0)
        Text(title)
          .foregroundStyle(.secondary)
      }
      .font(.subheadline)
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      TokenActivityCells(grid: grid, mode: mode)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay(alignment: .topLeading) {
          if let pickedCell { ring(around: pickedCell) }
        }
        .overlay {
          TokenActivityTouch { phase, point in touch(phase, at: point) }
            .padding(-Self.touchOutset)
        }
    }
    .frame(maxWidth: 560)
    .frame(maxWidth: .infinity)
    .haptic(.selection, trigger: picked)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Token activity for the last \(TokenActivityGrid.weekCount) weeks")
    .accessibilityValue("\(tokens), \(title)")
    .accessibilityAdjustableAction { direction in
      let steps = switch direction {
      case .increment: 1
      case .decrement: -1
      @unknown default: 0
      }
      picked = grid.date(of: grid.cell(steps, from: cell, mode: mode))
    }
    .accessibilityIdentifier("statistics-activity-grid")
  }

  private var pitch: CGFloat {
    (width + TokenActivityCells.gap) / CGFloat(TokenActivityGrid.weekCount)
  }

  private func touch(_ phase: TokenActivityTouch.Phase, at point: CGPoint) {
    guard width > 0 else { return }
    if phase == .lifted || phase == .outside {
      if clearsOnLift || phase == .outside { picked = nil }
      clearsOnLift = false
      return
    }
    let ringed = picked.flatMap { grid.cell(on: $0) }
    let inset = TokenActivityCells.gap / 2 - Self.touchOutset
    if point.y + inset > pitch * 7 + TokenActivityCells.gap, phase == .landed || clearsOnLift {
      clearsOnLift = true
      return
    }
    let next = grid.cell(
      at: CGPoint(x: point.x + inset, y: point.y + inset), pitch: pitch,
      holding: phase == .moved ? ringed : nil, mode: mode
    )
    let isRinged = next.week == ringed?.week && (mode != .daily || next.day == ringed?.day)
    clearsOnLift = isRinged && (phase == .landed || clearsOnLift)
    if !isRinged { picked = grid.date(of: next) }
  }

  private func ring(around cell: TokenActivityGrid.Cell) -> some View {
    let rows: CGFloat = mode == .daily ? 1 : 7
    let growth = 2 * Self.ringOutset - TokenActivityCells.gap
    return RoundedRectangle(cornerRadius: TokenActivityCells.cornerRadius + Self.ringOutset, style: .continuous)
      .strokeBorder(Color(.label), lineWidth: 1.5)
      .frame(width: max(0, pitch + growth), height: max(0, pitch * rows + growth))
      .offset(
        x: CGFloat(cell.week) * pitch - Self.ringOutset,
        y: (mode == .daily ? CGFloat(cell.day) * pitch : 0) - Self.ringOutset
      )
  }
}

private struct TokenActivityCells: View {
  let grid: TokenActivityGrid
  let mode: TokenActivityMode
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .caption) private var labelHeight: CGFloat = 16

  static let gap: CGFloat = 3
  static let cornerRadius: CGFloat = 3
  private static let strengths = [0.25, 0.5, 0.75, 1]

  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: Self.gap) {
        ForEach(grid.weeks) { week in
          VStack(spacing: Self.gap) {
            ForEach(week.days) { day in
              RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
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
    .animation(Motion.dim.animation(reduceMotion: reduceMotion), value: mode)
  }

  private func fill(_ level: Int) -> AnyShapeStyle {
    level == 0
      ? AnyShapeStyle(Color(.tertiarySystemFill))
      : AnyShapeStyle(ThemePalette.accent.opacity(Self.strengths[level - 1]))
  }
}
