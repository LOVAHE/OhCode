import PhotosUI
import SwiftUI

/// Pure detent state and 1:1 finger-tracking geometry for the two-detent
/// photo sheet (compact over the keyboard's place, expanded up to the header
/// ceiling).
struct PlusPhotoSheetDetent: Equatable, Sendable {
  enum Settlement: Equatable, Sendable {
    case stay(expanded: Bool, top: CGFloat, initialVelocity: CGFloat)
    case close
  }

  var isExpanded = false
  var compactTop: CGFloat = 0
  var ceiling: CGFloat = 0
  var top: CGFloat = 0
  var drag: CGFloat = 0
  /// Captured at touch-down and kept through settlement so changing detents
  /// cannot switch drag geometry in the release frame.
  var dragOriginExpanded: Bool?

  init(
    isExpanded: Bool = false,
    compactTop: CGFloat = 0,
    ceiling: CGFloat = 0,
    top: CGFloat? = nil,
    drag: CGFloat = 0
  ) {
    self.isExpanded = isExpanded
    self.compactTop = compactTop
    self.ceiling = ceiling
    self.top = top ?? (isExpanded ? ceiling : compactTop)
    self.drag = drag
  }

  mutating func open(compactTop: CGFloat, ceiling: CGFloat) {
    self.isExpanded = false
    self.compactTop = compactTop
    self.ceiling = ceiling
    self.top = compactTop
    self.drag = 0
    self.dragOriginExpanded = nil
  }

  /// Maps raw global vertical finger translation to sheet `drag`, tracking
  /// 1:1 between detents and rubber-banding past the header ceiling (or past
  /// the compact detent when collapsing from expanded).
  mutating func dragChanged(_ translation: CGFloat) -> CGFloat {
    if drag == 0 { dragOriginExpanded = isExpanded }
    let maxUp = max(top - ceiling, 0)
    if translation < 0 {
      let up = -translation
      if up <= maxUp {
        drag = translation
      } else {
        let excess = up - maxUp
        drag = -(maxUp + Self.rubberBand(excess, limit: 28, factor: 0.22))
      }
    } else if isExpanded {
      let maxDown = max(compactTop - top, 0)
      if translation <= maxDown {
        drag = translation
      } else {
        let excess = translation - maxDown
        drag = maxDown + Self.rubberBand(excess, limit: 48, factor: 0.35)
      }
    } else {
      drag = translation
    }
    return drag
  }

  /// Resolves the target detent (or dismissal) when a drag ends, computing
  /// the normalized spring `initialVelocity` so the sheet's top edge continues
  /// at the finger's release velocity without a jump.
  mutating func settle(
    predicted: CGFloat?,
    velocity: CGFloat,
    expandDrag: CGFloat = ComposerMorphTunables.photoExpandDrag.value,
    expandVelocity: CGFloat = ComposerMorphTunables.photoExpandVelocity.value,
    collapseDrag: CGFloat = ComposerMorphTunables.photoCollapseDrag.value
  ) -> Settlement {
    let currentDrag = drag
    let end = predicted ?? currentDrag
    let currentTop = top + currentDrag

    if !isExpanded {
      if currentDrag < -expandDrag || (velocity < -expandVelocity && currentDrag < -12) || (end < -expandDrag && currentDrag < -16) {
        let targetTop = ceiling
        let v0 = Self.normalizedInitialVelocity(velocity: velocity, from: currentTop, to: targetTop)
        isExpanded = true
        top = targetTop
        drag = 0
        return .stay(expanded: true, top: targetTop, initialVelocity: v0)
      }
      if currentDrag > 0, ComposerMorph.closes(translation: currentDrag, predicted: end, velocity: velocity) {
        drag = 0
        return .close
      }
      let targetTop = compactTop
      let v0 = Self.normalizedInitialVelocity(velocity: velocity, from: currentTop, to: targetTop)
      isExpanded = false
      top = targetTop
      drag = 0
      return .stay(expanded: false, top: targetTop, initialVelocity: v0)
    } else {
      if currentDrag > collapseDrag || (velocity > expandVelocity && currentDrag > 12) || (end > collapseDrag && currentDrag > 16) {
        let targetTop = compactTop
        let v0 = Self.normalizedInitialVelocity(velocity: velocity, from: currentTop, to: targetTop)
        isExpanded = false
        top = targetTop
        drag = 0
        return .stay(expanded: false, top: targetTop, initialVelocity: v0)
      }
      let targetTop = ceiling
      let v0 = Self.normalizedInitialVelocity(velocity: velocity, from: currentTop, to: targetTop)
      isExpanded = true
      top = targetTop
      drag = 0
      return .stay(expanded: true, top: targetTop, initialVelocity: v0)
    }
  }

  mutating func toggle() -> Settlement {
    isExpanded.toggle()
    top = isExpanded ? ceiling : compactTop
    drag = 0
    return .stay(expanded: isExpanded, top: top, initialVelocity: 0)
  }

  /// UIKit's rubber band (`MotionRubberBand`), never more than `limit`.
  static func rubberBand(_ excess: CGFloat, limit: CGFloat, factor: CGFloat) -> CGFloat {
    guard excess > 0, limit > 0, factor > 0 else { return 0 }
    return MotionRubberBand(dimension: limit, coefficient: factor).stretch(excess)
  }

  static func normalizedInitialVelocity(velocity: CGFloat, from currentTop: CGFloat, to targetTop: CGFloat) -> CGFloat {
    let remaining = targetTop - currentTop
    guard abs(remaining) > 1 else { return 0 }
    let normalized = velocity / remaining
    guard normalized > 0 else { return 0 }
    return min(normalized, 18)
  }
}

/// The photo sheet's content: the grabber's band, then a plain stand-in
/// for Apple's photo picker that reports where it is. The picker itself
/// (`PlusPhotoPickerLayer`) runs out of process, so the app never reads the
/// library and never asks for access, and it takes no touch while anything
/// draws over it or changes how it looks (an opacity, a blur, a mask, a
/// clip, a transform). So it isn't in the sheet's glass: it's drawn over
/// the whole session at the stand-in's frame, unclipped, only once the
/// sheet has settled open, and goes the moment the sheet starts to fold or
/// the camera takes over. Its selection is continuous: each photo tapped
/// reaches the composer at once (`InlinePhotoSelection`), and tapping it
/// again takes its attachment back out. Back, the camera and All Photos /
/// Add sit along the sheet's foot (`PlusPhotoSheetFoot`), below it. The
/// content is laid out once where the sheet rests and revealed by the
/// sheet's glass (`ComposerMorphSurface`), so nothing reflows as it grows.
struct PlusPhotoSheetContent: View {
  let camera: PlusCameraPresentation
  var isExpanded = false
  var onPickerFrame: (CGRect) -> Void = { _ in }
  var onDrag: (CGFloat) -> Void = { _ in }
  var onDragEnded: (_ predictedTranslation: CGFloat, _ velocity: CGFloat) -> Void = { _, _ in }
  var onDragCancelled: () -> Void = {}
  var onToggleExpand: () -> Void = {}
  let onDismiss: () -> Void

  @GestureState private var isDraggingGrabber = false
  @State private var grabberDragEnded = false

  static let grabberHeight: CGFloat = 32

  var body: some View {
    #if DEBUG
    let _ = PhotoReturnTrace.bodyChanges(Self.self)
    #endif
    let inset = PlusMenuTunables.gridInset.value
    VStack(spacing: 0) {
      grabber
      Color(.systemBackground)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
          onPickerFrame(frame)
        }
        .accessibilityHidden(true)
        .padding(.horizontal, inset)
        .padding(.bottom, PlusPhotoSheetFoot.height + PlusPhotoSheetFoot.inset * 2)
    }
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
      camera.viewport = frame
    }
    .onChange(of: isDraggingGrabber) { _, dragging in
      if dragging {
        grabberDragEnded = false
      } else if !grabberDragEnded {
        onDragCancelled()
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityAction(.escape, onDismiss)
  }

  private var grabber: some View {
    Capsule()
      .fill(.tertiary)
      .frame(width: 36, height: 5)
      .padding(.top, 7)
      .frame(maxWidth: .infinity, minHeight: Self.grabberHeight, alignment: .top)
      .contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
          .updating($isDraggingGrabber) { _, dragging, _ in dragging = true }
          .onChanged { value in onDrag(value.translation.height) }
          .onEnded { value in
            grabberDragEnded = true
            onDragEnded(value.predictedEndTranslation.height, value.velocity.height)
          }
      )
      .onTapGesture { onToggleExpand() }
      .accessibilityElement()
      .accessibilityLabel("Sheet Grabber")
      .accessibilityValue(isExpanded ? "Full" : "Half")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { onToggleExpand() }
      .accessibilityIdentifier("plus-photo-grabber")
  }
}

struct PlusPhotoPickerLayer: View {
  @Bindable var selection: InlinePhotoSelection
  let morph: ComposerMorph
  let camera: PlusCameraPresentation
  let frame: CGRect
  var allowsVideos = true
  var generation = 0
  let onDismiss: () -> Void

  private var isLive: Bool {
    morph.isSettled && morph.isOpen && !morph.foldPending && !camera.expanded
      && frame.width > 0 && frame.height > 0
  }

  var body: some View {
    GeometryReader { proxy in
      if isLive {
        let origin = proxy.frame(in: .global).origin
        PhotosPicker(
          selection: $selection.items,
          maxSelectionCount: AttachmentPickerButton.maxPhotoSelection,
          selectionBehavior: .continuousAndOrdered,
          matching: allowsVideos ? .any(of: [.images, .videos]) : .images,
          photoLibrary: .shared()
        ) {
          Label("Photos", systemImage: "photo.on.rectangle")
        }
        .photosPickerStyle(.inline)
        .photosPickerAccessoryVisibility(.hidden, edges: .all)
        .photosPickerDisabledCapabilities(.selectionActions)
        .ignoresSafeArea()
        .frame(width: frame.width, height: frame.height)
        .position(x: frame.midX - origin.x, y: frame.midY - origin.y)
        .id(generation)
        .transition(.identity)
        .accessibilityIdentifier("plus-photo-grid")
        .accessibilityAction(.escape, onDismiss)
      }
    }
    .ignoresSafeArea()
  }
}

/// The single `AttachmentMenuRows` instance shared by the `+` menu and the
/// photo sheet morph (`ComposerMorphSurface`). Interactive while in `.menu`,
/// then dissolving out inside the same Liquid Glass surface as the photo grid
/// arrives, and dissolving back in on `‹` Back.
struct PlusMenuRowsHost: View, Equatable {
  let items: [AttachmentMenuItem]
  let buttonCenterX: CGFloat
  let highlighted: AttachmentMenuItem?
  let isInteractive: Bool
  var isDragging = false
  let entranceProgress: CGFloat
  var menuWidth: CGFloat? = nil
  let onChoose: (AttachmentMenuItem) -> Void
  let onPaste: ([NSItemProvider]) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var pasteControlReady = false

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.items == rhs.items
      && lhs.buttonCenterX == rhs.buttonCenterX
      && lhs.highlighted == rhs.highlighted
      && lhs.isInteractive == rhs.isInteractive
      && lhs.isDragging == rhs.isDragging
      && lhs.entranceProgress == rhs.entranceProgress
      && lhs.menuWidth == rhs.menuWidth
  }

  var body: some View {
    let hasPaste = items.contains(.paste)
    AttachmentMenuRows(
      items: items,
      buttonCenterX: buttonCenterX,
      highlighted: isInteractive ? highlighted : nil,
      pasteControlReady: hasPaste && pasteControlReady && isInteractive,
      staggeredEntrance: true,
      entranceProgress: entranceProgress,
      entranceBlur: reduceMotion ? 0 : PlusMenuTunables.menuBlur.value,
      entranceScale: reduceMotion ? 1 : PlusMenuTunables.menuScale.value,
      largeMenu: true, menuWidth: menuWidth,
      onChoose: { item in
        guard isInteractive, !isDragging else { return }
        onChoose(item)
      },
      onPaste: onPaste
    )
    .task(id: hasPaste && isInteractive) {
      guard hasPaste, isInteractive else {
        if pasteControlReady { pasteControlReady = false }
        return
      }
      // motion-allow: sleep-visual-timer -- the system paste control is enabled once the menu's entrance has settled
      try? await Task.sleep(for: .seconds(ComposerMorph.wallSeconds(Motion.panelOpen.curve().duration)))
      guard !Task.isCancelled, isInteractive else { return }
      pasteControlReady = true
    }
  }
}

/// Back and the camera on the leading edge and the trailing All Photos /
/// Add N Photos pill along the photo sheet's foot, below the picker. With
/// nothing picked, All Photos opens Apple's full picker (albums and search);
/// picking photos morphs that same pill into Add N Photos, which puts the
/// sheet away (the photos are already in the composer). The camera's
/// viewfinder grows out of its button (`PlusCameraSurface`). Drawn over the
/// sheet, not inside its content (`ComposerMorphSurface.foot`).
struct PlusPhotoSheetFoot: View {
  let selection: InlinePhotoSelection
  let camera: PlusCameraPresentation
  var isExpanded = false
  let onBack: () -> Void
  var onCamera: () -> Void = {}
  var onAllPhotos: () -> Void = {}
  let onAdd: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let height: CGFloat = 44
  /// Clear of the sheet's rounded foot.
  static let inset: CGFloat = 16

  var body: some View {
    let count = selection.items.count
    GlassEffectContainer(spacing: 12) {
      HStack(spacing: 12) {
        Button(action: onBack) {
          Image(systemName: "chevron.left")
            .font(.body.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.primary)
            .openCodeGlassCircle(Self.height)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back")
        .accessibilityHint("Returns to attachment options")
        .accessibilityShowsLargeContentViewer {
          Label("Back", systemImage: "chevron.left")
        }
        .accessibilityIdentifier("plus-photo-back")
        .photoPillTrace("back")

        cameraButton

        Spacer(minLength: 0)

        PlusPhotoPillControl(count: count, onAllPhotos: onAllPhotos, onAdd: onAdd)
      }
      // One layout spring for the row and the pill's own width
      // (`PlusPhotoPillUIKit`), so the two never drift apart.
      .animation(Motion.layout.animation(reduceMotion: reduceMotion), value: count)
      .animation(Motion.layout.animation(reduceMotion: reduceMotion), value: isExpanded)
    }
    .padding(.horizontal, Self.inset + 2)
    .padding(.bottom, Self.inset)
  }

  private var cameraButton: some View {
    Button(action: onCamera) {
      Image(systemName: "camera")
        .font(.body.weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(.primary)
        .openCodeGlassCircle(Self.height)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Camera")
    .accessibilityShowsLargeContentViewer {
      Label("Camera", systemImage: "camera")
    }
    .accessibilityIdentifier("plus-photo-camera")
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
      camera.tile = frame
    }
    .onAppear { camera.mounted = true }
    .onDisappear { camera.mounted = false }
  }
}

/// “▶ 0:50” in a video's corner on the composer's thumbnails. Dark backdrop
/// so it reads on light and dark frames; decorative (the thumbnail's label
/// says it's a video).
struct VideoDurationBadge: View {
  let duration: String

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: "play.fill")
        .font(.system(size: 8, weight: .bold))
      Text(duration)
        .font(.caption2.weight(.semibold).monospacedDigit())
    }
    .foregroundStyle(.white)
    .padding(.horizontal, 6)
    .padding(.vertical, 3)
    .background(
      .black.opacity(PlusMenuTunables.videoBadgeOpacity.value),
      in: .rect(cornerRadius: PlusMenuTunables.videoBadgeRadius.value, style: .continuous)
    )
    .padding(PlusMenuTunables.videoBadgeInset.value)
    .accessibilityHidden(true)
  }
}
