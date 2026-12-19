import ComposableArchitecture
import SwiftUI
import UIKit

/// Pinned or Recents, as a header row or a gap or hairline between
/// sections. Carries `DrawerSectionHeaderTag`'s marker so `DrawerPinDrag`
/// moves it with the rows.
final class DrawerListHeaderCell: UICollectionViewCell {
  private let label = UILabel()
  private let hairline = UIView()
  private let marker = DrawerSectionHeaderTag.MarkerView()
  private var style = DrawerListStyle()
  private var asHeader = true
  private var isHairline = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    marker.isUserInteractionEnabled = false
    marker.accessibilityElementsHidden = true
    contentView.addSubview(marker)
    label.numberOfLines = 1
    contentView.addSubview(label)
    contentView.addSubview(hairline)
    isAccessibilityElement = true
    accessibilityTraits = .header
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (cell: Self, _) in
      cell.applyFont()
    }
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  private var title = ""

  func configure(kind: DrawerSectionHeaderKind, style: DrawerListStyle) {
    self.style = style
    marker.kind = kind
    title = kind == .pinned ? String(localized: "Pinned") : String(localized: "Recents")
    asHeader = style.sectionBreak == .header
    isHairline = style.sectionBreak == .hairline
    label.isHidden = !asHeader
    hairline.isHidden = asHeader || !isHairline
    hairline.backgroundColor = ThemePalette.uiBorder
    label.textColor = style.sectionTone.uiColor
    accessibilityLabel = title
    accessibilityIdentifier = kind == .pinned ? "drawer-section-pinned" : "drawer-section-recents"
    applyFont()
  }

  private func applyFont() {
    var font = DrawerListFonts.heading(style.sectionFont, weight: style.headerWeight, traits: traitCollection)
    if style.headerCase == .smallCaps {
      let settings: [[UIFontDescriptor.FeatureKey: Int]] = [[.type: kLowerCaseType, .selector: kLowerCaseSmallCapsSelector]]
      font = UIFont(descriptor: font.fontDescriptor.addingAttributes([.featureSettings: settings]), size: font.pointSize)
    }
    let text = style.headerCase == .uppercase ? title.uppercased() : title
    var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style.sectionTone.uiColor]
    if style.headerTracking > 0 { attributes[.kern] = style.headerTracking }
    label.attributedText = NSAttributedString(string: text, attributes: attributes)
    setNeedsLayout()
  }

  static func height(style: DrawerListStyle, traits: UITraitCollection) -> CGFloat {
    switch style.sectionBreak {
    case .header:
      let font = DrawerListFonts.heading(style.sectionFont, weight: style.headerWeight, traits: traits)
      return style.sectionAbove + max(max(20, style.sectionHeight), ceil(font.lineHeight)) + style.sectionBelow
    case .gap, .hairline:
      return max(style.sectionGap, 1)
    }
  }

  override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
    let fitted = attributes.copy() as! UICollectionViewLayoutAttributes
    fitted.size.height = Self.height(style: style, traits: traitCollection)
    return fitted
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let bounds = contentView.bounds
    marker.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    let leading = style.rowEdge + style.textInset
    let width = max(0, bounds.width - leading - style.rowEdge)
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    let x = rtl ? style.rowEdge : leading
    if asHeader {
      let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      label.frame = CGRect(x: x, y: bounds.height - style.sectionBelow - ceil(size.height), width: width, height: ceil(size.height))
      label.textAlignment = rtl ? .right : .left
    } else {
      let scale = max(traitCollection.displayScale, 1)
      let y = ((bounds.height - 1 / scale) / 2 * scale).rounded() / scale
      hairline.frame = CGRect(x: x, y: y, width: width, height: 1 / scale)
    }
  }
}

final class DrawerListProjectHeaderCell: UICollectionViewCell, UIContextMenuInteractionDelegate {
  private static let above: CGFloat = 10
  private static let below: CGFloat = 4
  private static let glyphGap: CGFloat = 6

  private let label = UILabel()
  private let glyph = UIImageView()
  private let count = UILabel()
  private let chevron = UIImageView()
  private let marker = DrawerSectionHeaderTag.MarkerView()
  private var style = DrawerListStyle()
  private var header = DrawerProjectHeader(title: "", colorKey: nil)
  private var font = UIFont.preferredFont(forTextStyle: .subheadline)
  private var reducedMotion = false
  private var onToggle: (() -> Void)?
  private var menu: (() -> UIMenu?)?
  private var key = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    marker.isUserInteractionEnabled = false
    marker.accessibilityElementsHidden = true
    contentView.addSubview(marker)
    glyph.image = UIImage(systemName: "folder.fill")
    glyph.contentMode = .center
    glyph.isAccessibilityElement = false
    contentView.addSubview(glyph)
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    contentView.addSubview(label)
    count.numberOfLines = 1
    count.isAccessibilityElement = false
    contentView.addSubview(count)
    chevron.image = UIImage(systemName: "chevron.down")
    chevron.contentMode = .center
    chevron.isAccessibilityElement = false
    contentView.addSubview(chevron)
    isAccessibilityElement = true
    accessibilityTraits = [.header, .button]
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    addInteraction(UIContextMenuInteraction(delegate: self))
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (cell: Self, _) in
      cell.applyFont()
    }
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  func configure(
    key: String,
    header: DrawerProjectHeader,
    style: DrawerListStyle,
    reducedMotion: Bool,
    menu: @escaping () -> UIMenu?,
    toggle: @escaping () -> Void
  ) {
    self.style = style
    self.header = header
    self.reducedMotion = reducedMotion
    self.menu = menu
    self.key = key
    onToggle = toggle
    marker.kind = .project(key)
    accessibilityLabel = header.title
    accessibilityIdentifier = "drawer-section-project-\(key)"
    applyCollapsed()
    applyFont()
  }

  override func accessibilityActivate() -> Bool {
    toggle()
    return true
  }

  @objc private func tapped() {
    toggle()
  }

  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
    guard let menu = menu?() else { return nil }
    return UIContextMenuConfiguration(identifier: key as NSString, previewProvider: nil) { _ in menu }
  }

  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
    menuPreview()
  }

  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
    menuPreview()
  }

  private func menuPreview() -> UITargetedPreview? {
    guard window != nil else { return nil }
    let leading = style.rowEdge
    let frame = CGRect(x: leading, y: 0, width: max(0, bounds.width - leading * 2), height: bounds.height)
    let parameters = UIPreviewParameters()
    parameters.visiblePath = UIBezierPath(roundedRect: frame, cornerRadius: DrawerMetrics.rowCornerRadius)
    return UITargetedPreview(view: self, parameters: parameters)
  }

  private func toggle() {
    guard let onToggle else { return }
    header.collapsed.toggle()
    Motion.layout.animate(reduceMotion: reducedMotion) {
      self.applyCollapsed()
    }
    onToggle()
  }

  private func applyCollapsed() {
    accessibilityValue = header.collapsed ? String(localized: "Collapsed") : String(localized: "Expanded")
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    let angle: CGFloat = header.collapsed ? (rtl ? CGFloat.pi / 2 : -CGFloat.pi / 2) : 0
    let transform = angle == 0 ? CGAffineTransform.identity : CGAffineTransform(rotationAngle: angle)
    if chevron.transform != transform { chevron.transform = transform }
  }

  private func applyFont() {
    font = Self.headingFont(traits: traitCollection)
    let color = header.tint ?? style.sectionTone.uiColor
    glyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: font, scale: .small)
    glyph.tintColor = color
    label.attributedText = NSAttributedString(string: header.title, attributes: [.font: font, .foregroundColor: color])
    let quiet = UIColor.tertiaryLabel
    chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: font, scale: .small)
    chevron.tintColor = quiet
    let shown = header.collapsed && header.hiddenCount > 0
    count.isHidden = !shown
    count.attributedText = shown
      ? NSAttributedString(
        string: header.hiddenCount.formatted(),
        attributes: [.font: DrawerListFonts.monospacedDigits(font), .foregroundColor: quiet]
      )
      : nil
    setNeedsLayout()
  }

  private static func headingFont(traits: UITraitCollection) -> UIFont {
    DrawerListFonts.font(.subheadline, weight: .semibold, traits: traits)
  }

  static func height(traits: UITraitCollection) -> CGFloat {
    above + ceil(headingFont(traits: traits).lineHeight) + below
  }

  override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
    let fitted = attributes.copy() as! UICollectionViewLayoutAttributes
    fitted.size.height = Self.height(traits: traitCollection)
    return fitted
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let bounds = contentView.bounds
    marker.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    let leading = style.rowEdge + style.textInset
    let trailing = style.rowEdge + style.trailingInset
    let width = max(0, bounds.width - leading - trailing)
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    let lineHeight = ceil(font.lineHeight)
    let midY = bounds.height - Self.below - lineHeight / 2
    let icon = glyph.intrinsicContentSize
    let iconWidth = ceil(max(icon.width, 0))
    let iconHeight = ceil(max(icon.height, 0))
    let arrow = chevron.intrinsicContentSize
    let arrowSide = ceil(max(arrow.width, arrow.height, 0))
    let countSize: CGSize = count.isHidden ? .zero : count.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    let countWidth = ceil(countSize.width)
    let countHeight = ceil(countSize.height)
    let trailingWidth = arrowSide + (countWidth > 0 ? countWidth + Self.glyphGap : 0)
    let textWidth = max(0, width - iconWidth - Self.glyphGap - trailingWidth - Self.glyphGap)
    let textHeight = ceil(label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
    let arrowFrame: CGRect
    let countFrame: CGRect
    if rtl {
      let maxX = bounds.width - leading
      glyph.frame = CGRect(x: maxX - iconWidth, y: midY - iconHeight / 2, width: iconWidth, height: iconHeight)
      label.frame = CGRect(x: maxX - iconWidth - Self.glyphGap - textWidth, y: midY - textHeight / 2, width: textWidth, height: textHeight)
      label.textAlignment = .right
      arrowFrame = CGRect(x: trailing, y: midY - arrowSide / 2, width: arrowSide, height: arrowSide)
      countFrame = CGRect(x: trailing + arrowSide + Self.glyphGap, y: midY - countHeight / 2, width: countWidth, height: countHeight)
    } else {
      glyph.frame = CGRect(x: leading, y: midY - iconHeight / 2, width: iconWidth, height: iconHeight)
      label.frame = CGRect(x: leading + iconWidth + Self.glyphGap, y: midY - textHeight / 2, width: textWidth, height: textHeight)
      label.textAlignment = .left
      let maxX = bounds.width - trailing
      arrowFrame = CGRect(x: maxX - arrowSide, y: midY - arrowSide / 2, width: arrowSide, height: arrowSide)
      countFrame = CGRect(x: maxX - arrowSide - Self.glyphGap - countWidth, y: midY - countHeight / 2, width: countWidth, height: countHeight)
    }
    chevron.bounds = CGRect(origin: .zero, size: arrowFrame.size)
    chevron.center = CGPoint(x: arrowFrame.midX, y: arrowFrame.midY)
    count.frame = countFrame
  }
}

/// Catch Up above the sections, collapsing on the drawer's shortcut spring
/// (`DrawerShortcutMotion`): height, insets, scale and blur. Hosted SwiftUI (`RollingNumber`,
/// the hold menus); the row reads the motion itself, so the spring never
/// reaches the collection view as anything but a size change.
struct DrawerListShortcutRow: View {
  let motion: DrawerShortcutMotion
  let shortcuts: DrawerListShortcuts
  let style: DrawerListStyle
  let reducedMotion: Bool
  let showsCatchUp: Bool
  let openCatchUp: () -> Void
  let markAllRead: () -> Void

  var body: some View {
    let catchUpProgress = motion.catchUpProgress(fallback: showsCatchUp)
    let count = shortcuts.catchUpCount > 0 ? shortcuts.catchUpCount : max(motion.displayedCatchUpCount, 1)
    let canMarkAllRead = shortcuts.catchUpCount > 0 ? shortcuts.canMarkAllRead : motion.displayedCanMarkAllRead
    // Finished, it stays All Caught Up while it rests and folds away.
    let finished = shortcuts.catchUpFinished || (shortcuts.catchUpCount == 0 && motion.finishStart != nil)
    collapse(
      progress: catchUpProgress,
      wantsOpen: motion.catchUpWantsOpen(fallback: showsCatchUp),
      top: style.shortcutsTop * catchUpProgress,
      bottom: style.shortcutsBelow * catchUpProgress
    ) {
      if finished {
        DrawerCatchUpFinishedLabel(
          start: motion.finishStart,
          fromCount: count,
          reducedMotion: reducedMotion,
          cornerRadius: style.cornerRadius
        )
      } else {
        catchUpButton(count: count, canMarkAllRead: canMarkAllRead)
      }
    }
  }

  private func catchUpButton(count: Int, canMarkAllRead: Bool) -> some View {
    Button(action: openCatchUp) {
      DrawerShortcutLabel(title: "Catch Up", systemImage: "rectangle.stack") {
        RollingNumber(
          count,
          font: .textStyle(DrawerTunables.countFont.value.uiTextStyle, monospacedDigits: true),
          alignment: .trailing
        )
        .foregroundStyle(.secondary)
      }
      .background(Color(.systemBackground), in: .rect(cornerRadius: style.cornerRadius))
      .contentShape(.contextMenuPreview, .rect(cornerRadius: style.cornerRadius))
    }
    .buttonStyle(.plain)
    .modifier(RecentRowMenu(enabled: canMarkAllRead) {
      Button("Mark All as Read", systemImage: "envelope.open", action: markAllRead)
    })
    .accessibilityLabel("Catch Up")
    .accessibilityActions {
      if canMarkAllRead { Button("Mark All as Read", action: markAllRead) }
    }
    .accessibilityValue(count == 1 ? "1 session" : "\(count) sessions")
    .accessibilityHint("Swipe through unread and waiting sessions")
    .accessibilityIdentifier("drawer-catch-up")
  }

  private func collapse<Content: View>(
    progress: CGFloat,
    wantsOpen: Bool,
    top: CGFloat,
    bottom: CGFloat,
    @ViewBuilder content: () -> Content
  ) -> some View {
    let clamped = min(max(progress, 0), 1)
    let minScale = DrawerTunables.shortcutScale.value
    let scale = reducedMotion ? 1 : (minScale + (1 - minScale) * clamped)
    let blur = reducedMotion ? 0 : DrawerTunables.shortcutBlur.value
    return content()
      .scaleEffect(scale, anchor: .top)
      .modifier(MotionBlurReveal(progress: clamped, maxBlur: blur, rise: 0))
      .frame(height: clamped >= 0.999 ? nil : max(0, style.rowHeight * clamped), alignment: .top)
      .allowsHitTesting(wantsOpen)
      .padding(.top, top)
      .padding(.bottom, bottom)
      .padding(.horizontal, style.rowEdge)
  }
}

/// No sessions, or no results for a search, on the text edge.
struct DrawerListEmptyRow: View {
  let search: String
  let style: DrawerListStyle

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if search.isEmpty {
        Text("No Sessions")
          .font(.headline)
        Text("Start one with New Session.")
          .foregroundStyle(.secondary)
      } else {
        Text("No Results for “\(search)”")
          .font(.headline)
        Text("Check the spelling or try a new search.")
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, 12)
    .accessibilityElement(children: .combine)
    .padding(.leading, style.rowEdge + style.textInset)
    .padding(.trailing, style.rowEdge)
    .accessibilityIdentifier("drawer-empty")
  }
}

/// Under the last row: a spinner while the next page is read, or the read
/// that failed with Try Again.
struct DrawerListFooterRow: View {
  let footer: DrawerListFooter
  let style: DrawerListStyle
  let retry: () -> Void

  var body: some View {
    Group {
      switch footer {
      case .loading:
        ProgressView()
          .frame(maxWidth: .infinity)
          .accessibilityLabel("Loading more sessions")
          .accessibilityIdentifier("drawer-load-more")
      case .failed:
        HStack(spacing: 8) {
          Text("Couldn’t load more sessions")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
          Button("Try Again", action: retry)
            .font(.footnote.weight(.semibold))
            .frame(minHeight: 44)
            .accessibilityIdentifier("drawer-load-more-retry")
        }
        .padding(.leading, style.rowEdge + style.textInset)
        .padding(.trailing, style.rowEdge + style.textInset)
      }
    }
    .frame(minHeight: style.rowHeight)
  }
}

/// A deletion that failed, above the sections.
struct DrawerListDeletionErrorRow: View {
  let message: String
  let style: DrawerListStyle

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle")
        .accessibilityHidden(true)
      Text(message)
    }
    .padding(.leading, style.textInset)
    .font(.footnote)
    .foregroundStyle(.red)
    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    .padding(.horizontal, style.rowEdge)
    .accessibilityIdentifier("drawer-deletion-error")
  }
}

/// After the last row: the Archived page, where archived sessions are
/// searched, opened and brought back.
struct DrawerListArchivedRow: View {
  let style: DrawerListStyle
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      DrawerShortcutLabel(title: "Archived", systemImage: "archivebox") {
        Image(systemName: "chevron.forward")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
      .foregroundStyle(.secondary)
    }
    .buttonStyle(.plain)
    .padding(.horizontal, style.rowEdge)
    .padding(.vertical, 8)
    .accessibilityLabel("Archived")
    .accessibilityHint("Shows archived sessions")
    .accessibilityIdentifier("drawer-archived")
  }
}
