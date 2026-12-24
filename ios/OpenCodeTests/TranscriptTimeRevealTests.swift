import Foundation
import Testing
import UIKit
@testable import OpenCode

@Suite struct TranscriptTimeRevealTests {
  private let now = Date(timeIntervalSince1970: 1_798_000_000)

  private func id(_ date: Date) -> String {
    let value = (UInt64(date.timeIntervalSince1970 * 1000) &* 0x1000 &+ 1) & 0xFFFF_FFFF_FFFF
    return "msg_" + String(format: "%012llx", value) + "StampsFixture1"
  }

  private func user(_ id: String) -> TranscriptEntry {
    .userGroup(id: id, items: [.userText(id: id, text: "Question")], startsTurn: true)
  }

  private func reply(_ id: String) -> TranscriptEntry {
    .single(.assistantMarkdown(id: "\(id)-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Answer")))
  }

  @Test func onlyAFreshLeftwardDragBegins() {
    func decide(_ dx: CGFloat, _ dy: CGFloat, claimed: Bool = false, heldFor: TimeInterval = 0.1) -> BackSwipeRules.Decision {
      TranscriptTimePan.decision(dx: dx, dy: dy, claimed: claimed, heldFor: heldFor, holdBegan: false)
    }
    #expect(decide(-4, 0) == .wait)
    #expect(decide(-12, 3) == .begin)
    #expect(decide(12, 3) == .fail)
    #expect(decide(-6, 12) == .fail)
    #expect(decide(-12, 3, claimed: true) == .fail)
    #expect(decide(-12, 3, heldFor: 0.6) == .fail)
  }

  @MainActor @Test func aTouchOnACodeBlockNeverBegins() {
    let list = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
    let row = UIView(frame: CGRect(x: 0, y: 100, width: 400, height: 300))
    let code = UIScrollView(frame: CGRect(x: 0, y: 100, width: 400, height: 80))
    let text = UITextView(frame: CGRect(x: 0, y: 220, width: 400, height: 40))
    code.contentSize = CGSize(width: 400, height: 80)
    row.addSubview(code)
    row.addSubview(text)
    list.addSubview(row)
    #expect(TranscriptTimePan.startsOnBand(CGPoint(x: 200, y: 240), in: list))
    #expect(TranscriptTimePan.startsOnBand(CGPoint(x: 380, y: 190), in: list))
    #expect(!TranscriptTimePan.startsOnBand(CGPoint(x: 200, y: 150), in: list))
    #expect(!TranscriptTimePan.startsOnBand(CGPoint(x: 200, y: 340), in: list))
    #expect(!TranscriptTimePan.startsOnBand(CGPoint(x: 200, y: 500), in: list))
  }

  @Test func rowsTakeTheirOwnTimeAndAPromptWithoutOneTakesItsReplys() {
    let sent = now.addingTimeInterval(-600)
    let answered = now.addingTimeInterval(-500)
    let local = "msg_E621E1F8C36C495A93FC0C247A3E6E5F"
    let stamp = TranscriptEntry.single(.info(id: TranscriptTimeStamps.prefix + id(sent), text: "2:10 PM"))
    let entries = [stamp, user(id(sent)), reply(id(answered)), user(local), reply(id(now.addingTimeInterval(-60))), user(local + "2")]
    let dates = entries.map { TranscriptTimeStamps.date(of: $0, in: entries, now: now) }
    let seconds = dates.map { $0.map { Int(now.timeIntervalSince($0).rounded()) } }
    #expect(seconds == [nil, 600, 500, 60, 60, nil])
  }

  @MainActor @Test func theTimeStaysWithinTheVisiblePartOfItsRow() {
    #expect(TranscriptTimeReveal.midY(content: 100...140, visible: 0...800, height: 16) == 120)
    #expect(TranscriptTimeReveal.midY(content: -2_000...400, visible: 0...800, height: 16) == 200)
    #expect(TranscriptTimeReveal.midY(content: -40 ... -10, visible: 0...800, height: 16) == -18)
  }

  @MainActor @Test func revealingShowsTheTimeAndReuseClearsIt() throws {
    let cell = TranscriptHostingCell(frame: CGRect(x: 0, y: 0, width: 400, height: 60))
    cell.slideForTime(70)
    cell.showTime("2:10 PM", font: TranscriptTimeReveal.font, trailing: 454, midY: 30, opacity: 1)
    let label = try #require(cell.subviews.compactMap { $0 as? UILabel }.first)
    #expect(abs(label.frame.maxX - 454) < 0.01)
    #expect(cell.layer.sublayerTransform.m41 == -70)
    cell.prepareForReuse()
    #expect(cell.layer.sublayerTransform.m41 == 0)
    #expect(!cell.subviews.contains { $0 is UILabel })
  }
}
