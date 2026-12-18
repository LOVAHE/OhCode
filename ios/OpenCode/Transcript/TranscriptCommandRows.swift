import SwiftUI

nonisolated enum TranscriptCommandOutput {
  static let suffix = "-command"
  static let foldedLines = 6
  static let foldedCharacters = 600

  static func isOutput(id: String) -> Bool { id.hasSuffix(suffix) }

  static func displayText(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```"), trimmed.count >= 6,
          let firstNewline = trimmed.firstIndex(of: "\n") else { return trimmed }
    let closing = trimmed.index(trimmed.endIndex, offsetBy: -3)
    guard firstNewline < closing else { return trimmed }
    let body = trimmed[trimmed.index(after: firstNewline)..<closing]
    guard !body.contains("```") else { return trimmed }
    return String(body).trimmingCharacters(in: .newlines)
  }

  static func folds(_ text: String) -> Bool {
    var lines = 1
    for byte in text.utf8 where byte == 0x0A {
      lines += 1
      if lines > foldedLines + 2 { return true }
    }
    return text.utf8.count > foldedCharacters
  }
}

struct TranscriptCommandLine: View {
  let text: String
  let itemID: String
  var onCopy: (String) -> Void = { _ in }

  var body: some View {
    TrailingFractionLayout(fraction: TranscriptMetrics.maximumUserBubbleFraction) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: "chevron.right")
          .font(TranscriptMetrics.toolFont.weight(.semibold))
          .foregroundStyle(ThemePalette.secondaryText)
          .accessibilityHidden(true)
        Text(verbatim: text)
          .font(TranscriptMetrics.toolFont)
          .foregroundStyle(ThemePalette.text)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, TranscriptMetrics.compact)
      .background { SendLandingProbe(itemID: itemID).accessibilityHidden(true) }
      .contentShape(.rect)
      .contextMenu {
        Button("Copy", systemImage: "square.on.square") { onCopy(text) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Command")
    .accessibilityValue(text)
    .accessibilityActions {
      Button("Copy") { onCopy(text) }
    }
    .accessibilityIdentifier("transcript-command")
  }
}

struct TranscriptCommandOutputCard: View {
  let text: String
  let isExpanded: Bool
  let toggle: () -> Void
  let copy: (String) -> Void

  var body: some View {
    let folds = TranscriptCommandOutput.folds(text)
    let card = VStack(alignment: .leading, spacing: TranscriptMetrics.clustered) {
      Text(verbatim: text)
        .font(TranscriptMetrics.toolFont)
        .foregroundStyle(ThemePalette.text)
        .lineSpacing(2)
        .lineLimit(folds && !isExpanded ? TranscriptCommandOutput.foldedLines : nil)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
      if folds {
        HStack(spacing: 4) {
          Text(isExpanded ? "Show Less" : "Show More")
          Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
            .imageScale(.small)
            .accessibilityHidden(true)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(ThemePalette.secondaryText)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: TranscriptMetrics.cardCornerRadius))
    .contentShape(.rect(cornerRadius: TranscriptMetrics.cardCornerRadius))
    .contextMenu {
      Button("Copy", systemImage: "square.on.square") { copy(text) }
    }

    Group {
      if folds {
        Button(action: toggle) { card }
          .buttonStyle(.plain)
          .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
          .accessibilityHint(isExpanded ? "Shows less of the output" : "Shows the full output")
      } else {
        card
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityActions {
      Button("Copy") { copy(text) }
    }
    .accessibilityIdentifier("transcript-command-output")
  }
}
