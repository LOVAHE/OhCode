import Foundation

nonisolated enum TokenActivityMode: String, CaseIterable, Identifiable, Sendable {
  case daily = "Daily"
  case weekly = "Weekly"
  case cumulative = "Cumulative"

  var id: String { rawValue }
}

nonisolated struct TokenActivityGrid: Equatable, Sendable {
  static let weekCount = 26
  static let levelCount = 4

  struct Day: Equatable, Identifiable, Sendable {
    var date: Date
    var tokens: Int
    var levels: [TokenActivityMode: Int]

    var id: Date { date }
  }

  struct Week: Equatable, Identifiable, Sendable {
    var days: [Day]
    var month: String?
    var tokens: Int
    var runningTokens: Int

    var id: Date { days[0].date }
  }

  struct Cell: Equatable, Sendable {
    var week: Int
    var day: Int
  }

  let weeks: [Week]
  let today: Cell

  init(_ activity: OMPReport.Activity, now: Date, calendar: Calendar = .current) {
    let tokens = Dictionary(activity.days.map { ($0.day, $0.tokens) }, uniquingKeysWith: +)
    func key(_ date: Date) -> String {
      let parts = calendar.dateComponents([.year, .month, .day], from: date)
      return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
    let today = calendar.startOfDay(for: now)
    let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
    let dates = (0..<Self.weekCount).map { week in
      (0..<7).map { day in
        calendar.date(byAdding: .day, value: (week - Self.weekCount + 1) * 7 + day, to: thisWeek) ?? thisWeek
      }
    }
    let first = key(dates[0][0])
    let daily = dates.map { $0.map { tokens[key($0)] ?? 0 } }
    let weekly = daily.map { $0.reduce(0, +) }
    var running = activity.days.filter { $0.day < first }.reduce(0) { $0 + $1.tokens }
    let cumulative = weekly.map { week in
      running += week
      return running
    }
    let mostDaily = daily.joined().max() ?? 0
    let mostWeekly = weekly.max() ?? 0
    let months = calendar.veryShortStandaloneMonthSymbols
    let starts = dates.map { week in week.firstIndex { calendar.component(.day, from: $0) == 1 } }

    weeks = dates.indices.map { week in
      let days = dates[week].indices.map { day in
        Day(date: dates[week][day], tokens: daily[week][day], levels: [
          .daily: Self.step(daily[week][day], of: mostDaily, steps: Self.levelCount),
          .weekly: Self.barLevel(weekly[week], of: mostWeekly, row: day),
          .cumulative: Self.barLevel(cumulative[week], of: running, row: day),
        ])
      }
      let labelled: Date? = if let start = starts[week] {
        dates[week][start]
      } else if week == 0, starts.dropFirst().prefix(2).allSatisfy({ $0 == nil }) {
        dates[0][0]
      } else {
        nil
      }
      return Week(
        days: days,
        month: labelled.map { months[calendar.component(.month, from: $0) - 1] },
        tokens: weekly[week],
        runningTokens: cumulative[week]
      )
    }
    self.today = Cell(week: Self.weekCount - 1, day: dates[Self.weekCount - 1].lastIndex { $0 <= today } ?? 0)
  }

  func cell(on date: Date) -> Cell? {
    for week in weeks.indices {
      if let day = weeks[week].days.firstIndex(where: { $0.date == date }) { return Cell(week: week, day: day) }
    }
    return nil
  }

  func date(of cell: Cell) -> Date { weeks[cell.week].days[cell.day].date }

  func cell(at point: CGPoint, pitch: CGFloat, holding held: Cell?, mode: TokenActivityMode) -> Cell {
    let week = Self.index(at: point.x / pitch, count: weeks.count, holding: held?.week)
    guard mode == .daily else { return Cell(week: week, day: 0) }
    let day = Self.index(at: point.y / pitch, count: 7, holding: held?.day)
    return Cell(week: week, day: week == today.week ? min(day, today.day) : day)
  }

  func cell(_ steps: Int, from cell: Cell, mode: TokenActivityMode) -> Cell {
    guard mode == .daily else {
      return Cell(week: min(max(cell.week + steps, 0), today.week), day: 0)
    }
    let position = min(max(cell.week * 7 + cell.day + steps, 0), today.week * 7 + today.day)
    return Cell(week: position / 7, day: position % 7)
  }

  func tokens(in cell: Cell, mode: TokenActivityMode) -> Int {
    switch mode {
    case .daily: weeks[cell.week].days[cell.day].tokens
    case .weekly: weeks[cell.week].tokens
    case .cumulative: weeks[cell.week].runningTokens
    }
  }

  func title(of cell: Cell, mode: TokenActivityMode) -> String {
    func text(_ day: Int) -> String {
      weeks[cell.week].days[day].date.formatted(.dateTime.month(.abbreviated).day())
    }
    switch mode {
    case .daily: return cell == today ? "Today" : text(cell.day)
    case .weekly: return cell.week == today.week ? "This Week" : "Week of \(text(0))"
    case .cumulative: return cell.week == today.week ? "Through Today" : "Through \(text(6))"
    }
  }

  private static func index(at position: CGFloat, count: Int, holding held: Int?) -> Int {
    let slack: CGFloat = 0.35
    if let held, position > CGFloat(held) - slack, position < CGFloat(held + 1) + slack { return held }
    return Int(min(max(position.rounded(.down), 0), CGFloat(count - 1)))
  }

  private static func barLevel(_ value: Int, of most: Int, row: Int) -> Int {
    guard 7 - row <= step(value, of: most, steps: 7) else { return 0 }
    return step(value, of: most, steps: levelCount)
  }

  private static func step(_ value: Int, of most: Int, steps: Int) -> Int {
    guard value > 0, most > 0 else { return 0 }
    return min(steps, max(1, Int((Double(value) / Double(most) * Double(steps)).rounded(.up))))
  }
}

nonisolated extension OMPReport.Activity {
  var figures: [StatisticsFigure] {
    [
      StatisticsFigure(title: "Lifetime Tokens", value: StatisticsText.compactTokens(lifetimeTokens)),
      StatisticsFigure(title: "Peak Tokens", value: StatisticsText.compactTokens(peakTokens)),
      StatisticsFigure(title: "Current Streak", value: StatisticsText.days(currentStreak)),
      StatisticsFigure(title: "Longest Streak", value: StatisticsText.days(longestStreak)),
      StatisticsFigure(title: "Longest Task", value: StatisticsText.duration(longestTaskMs / 1_000)),
    ]
  }
}

nonisolated extension StatisticsText {
  static func compactTokens(_ count: Int) -> String {
    count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
  }

  static func activityTokens(_ count: Int) -> String {
    count == 1 ? "1 token" : "\(compactTokens(count)) tokens"
  }

  static func days(_ count: Int) -> String {
    count == 1 ? "1 day" : "\(count.formatted()) days"
  }

  static func duration(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    guard minutes >= 60 else { return "\(minutes)m" }
    return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
  }
}
