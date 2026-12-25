import UIKit

final class TranscriptTimeReveal {
  static var spacing: CGFloat { TranscriptMetrics.contentGutter + 8 }

  var offset: CGFloat = 0
  var reach: CGFloat = 0
  var base: CGFloat = 0
  var texts: [String: String] = [:]
  var release: (link: MotionDisplayLink, spring: SpringSolver)?

  static var font: UIFont {
    let size = UIFont.preferredFont(forTextStyle: .caption1).pointSize
    return .monospacedDigitSystemFont(ofSize: size, weight: .regular)
  }

  static func reach(for texts: some Sequence<String>) -> CGFloat {
    let widest = texts.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max()
    return widest.map { ceil($0) + spacing } ?? 0
  }

  static func midY(content: ClosedRange<CGFloat>, visible: ClosedRange<CGFloat>, height: CGFloat) -> CGFloat {
    let top = max(content.lowerBound, visible.lowerBound)
    let bottom = min(content.upperBound, visible.upperBound)
    let half = min(height, content.upperBound - content.lowerBound) / 2
    return min(max((top + bottom) / 2, content.lowerBound + half), content.upperBound - half)
  }
}

extension TranscriptListViewController {
  func installTimeReveal() {
    let pan = TranscriptTimePan(target: self, action: #selector(timePanned(_:)))
    pan.isActive = { [weak self] in
      guard let self else { return false }
      return hasLaidOutContent && !configuration.entries.isEmpty && !replySelection.hasSelection
    }
    collectionView.addGestureRecognizer(pan)
  }

  @objc func timePanned(_ pan: TranscriptTimePan) {
    switch pan.state {
    case .began:
      pan.takeTouch()
      pan.setTranslation(.zero, in: nil)
      beginTimeReveal()
    case .changed:
      let travel = timeReveal.base - pan.translation(in: nil).x
      showTimes(offset: DrawerTimeReveal.offset(for: travel, reach: timeReveal.reach))
    case .ended, .cancelled, .failed:
      springTimesBack()
    default:
      break
    }
  }

  func beginTimeReveal() {
    timeReveal.release?.link.stop()
    timeReveal.release = nil
    let now = Date()
    timeReveal.texts = [:]
    for case let .message(stableID) in collectionView.indexPathsForVisibleItems.compactMap(dataSource.itemIdentifier(for:)) {
      timeReveal.texts[stableID] = timeText(for: stableID, now: now)
    }
    timeReveal.reach = TranscriptTimeReveal.reach(for: timeReveal.texts.values)
    var base: CGFloat = 0
    while base < 1_000, DrawerTimeReveal.offset(for: base, reach: timeReveal.reach) < timeReveal.offset { base += 1 }
    timeReveal.base = base
  }

  func springTimesBack() {
    timeReveal.release?.link.stop()
    timeReveal.release = nil
    guard timeReveal.offset > 0 else { return endTimeReveal() }
    let start = timeReveal.offset
    let spring = reduceMotion
      ? SpringSolver(.reduced, value: start, target: 0, positionEpsilon: 0.1, velocityEpsilon: 1)
      : SpringSolver(.release, value: start, target: 0, positionEpsilon: 0.1, velocityEpsilon: 1)
    let link = MotionDisplayLink(surface: "transcript-time-reveal") { [weak self] tick in
      guard let self, var release = timeReveal.release else { return .stop }
      let step = release.spring.step(dt: tick.dt)
      timeReveal.release = release
      guard !step.isSettled else {
        endTimeReveal()
        return .stop
      }
      showTimes(offset: max(step.value, 0))
      return .continue
    }
    timeReveal.release = (link, spring)
    link.start()
  }

  func endTimeReveal() {
    timeReveal.release?.link.stop()
    timeReveal.release = nil
    timeReveal.texts = [:]
    showTimes(offset: 0)
  }

  private func showTimes(offset: CGFloat) {
    timeReveal.offset = offset
    for indexPath in collectionView.indexPathsForVisibleItems {
      guard let cell = collectionView.cellForItem(at: indexPath) as? TranscriptHostingCell else { continue }
      showTime(in: cell, item: dataSource.itemIdentifier(for: indexPath))
    }
  }

  func showTime(in cell: TranscriptHostingCell, item: ItemID?) {
    let offset = timeReveal.offset
    guard offset > 0, let item else { return cell.hideTime() }
    guard case let .message(stableID) = item, let row = visit.messageRowsByStableID[stableID] else {
      return cell.slideForTime(offset)
    }
    if timeReveal.texts[stableID] == nil { timeReveal.texts[stableID] = timeText(for: stableID, now: Date()) }
    cell.slideForTime(offset)
    guard let text = timeReveal.texts[stableID] else { return }
    let rowInsets = switch row {
    case let .entry(entry, _, _): entry.rowInsets
    case let .queued(queued, _): queued.rowInsets
    }
    let insets = (visit.userRunsByStableID[stableID] ?? .alone).adjusting(rowInsets)
    let frame = cell.frame
    let shown = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
    let top = frame.minY + insets.top
    let midY = TranscriptTimeReveal.midY(
      content: top...max(top, frame.maxY - insets.bottom),
      visible: shown.minY...max(shown.minY, shown.maxY),
      height: TranscriptTimeReveal.font.lineHeight
    )
    let margin = max(0, (cell.bounds.width - TranscriptMetrics.readableColumnWidth) / 2) + layoutTuning.contentGutter
    cell.showTime(
      text,
      font: TranscriptTimeReveal.font,
      trailing: cell.bounds.width - margin + timeReveal.reach,
      midY: midY - frame.minY,
      opacity: min(offset / (timeReveal.reach * 0.8), 1)
    )
  }

  private func timeText(for stableID: String, now: Date) -> String? {
    let date: Date? = switch visit.messageRowsByStableID[stableID] {
    case let .entry(entry, _, _): TranscriptTimeStamps.date(of: entry, in: configuration.entries, now: now)
    case let .queued(queued, _): TranscriptTimeStamps.date(ofID: queued.id, now: now)
    case nil: nil
    }
    return date.map { TranscriptTimeStamps.text($0, showsDay: false, now: now, calendar: .current, locale: .current) }
  }
}
