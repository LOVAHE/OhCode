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
    var levels: [TokenActivityMode: Int]

    var id: Date { date }
  }

  struct Week: Equatable, Identifiable, Sendable {
    var days: [Day]
    var month: String?

    var id: Date { days[0].date }
  }

  let weeks: [Week]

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
    let cumulative = daily.map { week in
      week.map { day in
        running += day
        return running
      }
    }
    let mostDaily = daily.joined().max() ?? 0
    let mostWeekly = weekly.max() ?? 0
    let months = calendar.veryShortStandaloneMonthSymbols
    let starts = dates.map { week in week.firstIndex { calendar.component(.day, from: $0) == 1 } }

    weeks = dates.indices.map { week in
      let days = dates[week].indices.map { day in
        let date = dates[week][day]
        let isAhead = date > today
        return Day(date: date, levels: [
          .daily: Self.level(daily[week][day], of: mostDaily),
          .weekly: isAhead ? 0 : Self.level(weekly[week], of: mostWeekly),
          .cumulative: isAhead ? 0 : Self.level(cumulative[week][day], of: running),
        ])
      }
      let labelled: Date? = if let start = starts[week] {
        dates[week][start]
      } else if week == 0, starts.dropFirst().prefix(2).allSatisfy({ $0 == nil }) {
        dates[0][0]
      } else {
        nil
      }
      return Week(days: days, month: labelled.map { months[calendar.component(.month, from: $0) - 1] })
    }
  }

  static func level(_ value: Int, of most: Int) -> Int {
    guard value > 0, most > 0 else { return 0 }
    return min(levelCount, max(1, Int((Double(value) / Double(most) * Double(levelCount)).rounded(.up))))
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

  static func days(_ count: Int) -> String {
    count == 1 ? "1 day" : "\(count.formatted()) days"
  }

  static func duration(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    guard minutes >= 60 else { return "\(minutes)m" }
    return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
  }
}
