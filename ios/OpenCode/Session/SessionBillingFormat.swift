import SwiftUI

enum SessionBillingFormat {
  static let advisorSymbol = "eye"

  static func amount(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
  }

  static func spoken(_ value: Double) -> String {
    "\(value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))) dollars"
  }

  static func forkBaseline(_ billing: OMPBilling) -> Double {
    guard let fork = billing.forkBaseline else { return 0 }
    return fork.own + fork.subagents
  }

  static func advisorCost(_ billing: OMPBilling) -> Double {
    billing.advisor?.cost ?? 0
  }

  static func summary(_ billing: OMPBilling) -> String {
    var text = "$" + amount(billing.own)
    if billing.subagents > 0 { text += " (+" + amount(billing.subagents) + ")" }
    let baseline = forkBaseline(billing)
    if baseline > 0 { text += " [$" + amount(baseline) + "]" }
    return text
  }

  static func text(_ billing: OMPBilling) -> Text {
    let advisor = advisorCost(billing)
    guard advisor > 0 else { return Text(verbatim: summary(billing)) }
    return Text.concatenated([
      Text(verbatim: summary(billing) + " + "),
      Text(Image(systemName: advisorSymbol)),
      Text(verbatim: " $" + amount(advisor)),
    ])
  }

  static func accessibilityValue(_ billing: OMPBilling) -> String {
    var parts = [spoken(billing.own)]
    if billing.subagents > 0 { parts.append("subagents " + spoken(billing.subagents)) }
    let baseline = forkBaseline(billing)
    if baseline > 0 { parts.append("before fork " + spoken(baseline)) }
    let advisor = advisorCost(billing)
    if advisor > 0 { parts.append("advisor " + spoken(advisor)) }
    return parts.joined(separator: ", ")
  }
}
