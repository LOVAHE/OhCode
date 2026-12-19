import SwiftUI

struct BackgroundWorkSectionHeader: View {
  let title: String
  var trailing: String? = nil

  static let height: CGFloat = 26

  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(title)
      Spacer(minLength: 8)
      if let trailing {
        Text(trailing).monospacedDigit()
      }
    }
    .font(.footnote.weight(.semibold))
    .foregroundStyle(.secondary)
    .padding(.horizontal, 20)
    .padding(.top, 6)
    .padding(.bottom, 2)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}

struct BackgroundWorkRow<Leading: View>: View {
  let title: String
  /// The row's own identifier, on its open button (or its content).
  let identifier: String
  var isCommand = false
  /// A script's first line reads from its start; a command keeps both ends.
  var truncatesTail = false
  var startedAt: Date? = nil
  var isLive = true
  var isDimmed = false
  var isStruck = false
  var wraps = false
  var accessibilityValue = ""
  let accessibilityHint: String
  /// Nil: the row has nowhere to open.
  let onTap: (() -> Void)?
  /// “Stop Script”: VoiceOver adds the row's title.
  var stopLabel = ""
  var stopIdentifier = ""
  var isStopping = false
  /// A separate button at the row's end, so a tap on it never opens the row.
  var onStop: (() -> Void)? = nil
  @ViewBuilder let leading: Leading

  var body: some View {
    HStack(spacing: 0) {
      if let onTap {
        Button(action: onTap) { content }
          .buttonStyle(BackgroundWorkRowStyle(trailingInset: onStop == nil ? 8 : -Self.stopWidth + 8))
          .accessibilityLabel(title)
          .accessibilityHint(accessibilityHint)
          .modifier(StopAction(onStop: isStopping ? nil : onStop))
          .accessibilityIdentifier(identifier)
      } else {
        content
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(title)
          .accessibilityValue(accessibilityValue)
          .modifier(StopAction(onStop: isStopping ? nil : onStop))
          .accessibilityIdentifier(identifier)
      }
      if let onStop {
        Button(action: onStop) {
          Group {
            if isStopping {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "stop.circle")
                .font(.body)
                .foregroundStyle(.secondary)
            }
          }
          .openCodeTapTarget()
        }
        .buttonStyle(.plain)
        .disabled(isStopping)
        .padding(.trailing, 8)
        .accessibilityLabel("\(stopLabel), \(title)")
        .accessibilityValue(isStopping ? "Stopping…" : "")
        .accessibilityIdentifier(stopIdentifier)
      }
    }
  }

  /// The Stop button and its trailing margin.
  static var stopWidth: CGFloat { 44 + 8 }

  static var wrappedInset: CGFloat { 7 }

  private var content: some View {
    HStack(alignment: wraps ? .firstTextBaseline : .center, spacing: 12) {
      leading
        .font(.subheadline)
        // A concrete color: the glyph's Canvas can't resolve hierarchical styles.
        .foregroundStyle(Color.secondary)
        .frame(width: 20)
        .accessibilityHidden(true)
      Text(title)
        .font(isCommand ? TranscriptMetrics.codeFont : wraps ? .subheadline : .body)
        .foregroundStyle(isDimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.foreground))
        .strikethrough(isStruck)
        .lineLimit(wraps ? nil : 1)
        .truncationMode(isCommand && !truncatesTail ? .middle : .tail)
        .fixedSize(horizontal: false, vertical: wraps)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let startedAt {
        ShellElapsedTime(since: startedAt, isPaused: !isLive)
          .font(.subheadline.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      if onTap != nil {
        Image(systemName: "chevron.right")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
    }
    .padding(.leading, 20)
    .padding(.trailing, onStop == nil ? 20 : 4)
    .padding(.vertical, wraps ? Self.wrappedInset : 0)
    .frame(minHeight: wraps ? nil : 48)
    .contentShape(.rect)
  }
}

/// A pressed row lifts a soft highlight inset from the panel's edges.
/// `trailingInset`: negative reaches under the row's Stop to the same inset.
private struct BackgroundWorkRowStyle: ButtonStyle {
  var trailingInset: CGFloat = 8

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .fill(Color.primary.opacity(configuration.isPressed ? 0.08 : 0))
          .padding(.leading, 8)
          .padding(.trailing, trailingInset)
      }
  }
}

/// VoiceOver's Stop on a row, beside its own button.
private struct StopAction: ViewModifier {
  let onStop: (() -> Void)?

  func body(content: Content) -> some View {
    if let onStop {
      content.accessibilityAction(named: "Stop", onStop)
    } else {
      content
    }
  }
}
