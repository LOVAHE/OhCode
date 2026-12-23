import ComposableArchitecture
import CoreGraphics
import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

@MainActor
struct DrawerSpacingTests {
  /// What the drawer ships: D-66's Sidebar Grey spacing.
  @Test func defaultsAreWhatShipped() {
    let shipped: [(Tunable<CGFloat>, CGFloat)] = [
      (DrawerTunables.rowHeight, 44), (DrawerTunables.rowGap, 0), (DrawerTunables.rowEdge, 10),
      (DrawerTunables.textInset, 10), (DrawerTunables.trailingInset, 12), (DrawerTunables.rowCornerRadius, 10),
      (DrawerTunables.sectionAbove, 18), (DrawerTunables.sectionHeight, 34), (DrawerTunables.sectionBelow, 4),
      (DrawerTunables.shortcutsTop, 4), (DrawerTunables.shortcutsBelow, 0),
      (DrawerTunables.headerBottom, 4), (DrawerTunables.searchGap, 12),
      (DrawerTunables.footerHeight, 50), (DrawerTunables.footerPadding, 18),
      (DrawerTunables.topGap, 4), (DrawerTunables.bottomGap, 12),
      (DrawerTunables.fade, 19), (DrawerTunables.blurRadius, 2.5),
      (DrawerTunables.washStop, 0.84), (DrawerTunables.controlsReach, 0.5),
      (DrawerTunables.bottomFade, 14), (DrawerTunables.bottomBlurRadius, 2.5),
      (DrawerTunables.bottomWashStop, 0.65),
    ]
    for (tunable, value) in shipped {
      #expect(tunable.defaultValue == value)
      #expect(tunable.value == value)
    }
    #expect(DrawerTunables.washOpacity.defaultValue == 0.7)
    #expect(DrawerTunables.bottomWashOpacity.defaultValue == 0.75)
    #expect(DrawerTunables.blurCurve.defaultValue == .smoothstep)
    #expect(DrawerTunables.bottomBlurCurve.defaultValue == .smoothstep)
    #expect(DrawerTunables.bottomEdge.defaultValue == .soft)
    #expect(DrawerTunables.bottomMode.defaultValue == .system)
    #expect(DrawerTunables.rowFont.defaultValue == .body)
    // D-66 Sidebar Grey: headline secondary headers and a title-size title,
    // with D-51's medium unread and waiting rows, read rows at 86% and a
    // 15 pt Catch Up count.
    #expect(DrawerTunables.sectionFont.defaultValue == .headline)
    #expect(DrawerTunables.sectionTone.defaultValue == .secondary)
    #expect(DrawerTunables.unreadWeight.defaultValue == .medium)
    #expect(DrawerTunables.readOpacity.defaultValue == 0.86)
    #expect(DrawerTunables.countFont.defaultValue == .subheadline)
    #expect(DrawerTunables.titleFont.defaultValue == .title)
    #expect(DrawerTextStyle.headline.heading == .headline)
    #expect(DrawerTextStyle.title2.font == .title2)
    #expect(DrawerTextStyle.body.font == .body)

    // Off, the metrics are those values, the one leading edge among them.
    #expect(DrawerMetrics.rowEdge == 10)
    #expect(DrawerMetrics.textInset == 10)
    #expect(DrawerMetrics.trailingInset == 12)
    #expect(DrawerMetrics.leadingEdge == 20)
    #expect(DrawerMetrics.rowCornerRadius == 10)
    #expect(DrawerMetrics.rowHeight == 44)
  }

  @Test func drawerRowsReadSelectedThenActiveThenReadThenMuted() {
    #expect(DrawerRowEmphasis(selected: true, muted: false, indicator: .unread) == .selected)
    #expect(DrawerRowEmphasis(selected: false, muted: true, indicator: .attention) == .muted)
    #expect(DrawerRowEmphasis(selected: false, muted: false, indicator: .unread) == .active)
    #expect(DrawerRowEmphasis(selected: false, muted: false, indicator: .attention) == .active)
    #expect(DrawerRowEmphasis(selected: false, muted: false, indicator: .running) == .active)
    #expect(DrawerRowEmphasis(selected: false, muted: false, indicator: .none) == .read)
    #expect(DrawerRowEmphasis.selected.weight == .semibold)
    #expect(DrawerRowEmphasis.active.weight == .medium)
    #expect(DrawerRowEmphasis.read.weight == .regular)
    #expect(DrawerRowEmphasis.read.opacity(increasedContrast: false) == 0.86)
    // Increase Contrast keeps read rows at full strength.
    #expect(DrawerRowEmphasis.read.opacity(increasedContrast: true) == 1)
    #expect(DrawerRowEmphasis.active.opacity(increasedContrast: false) == 1)
  }

  @Test func topAndBottomBackdropsCoverToTheScreenEdgesWithoutHardSteps() {
    func alpha(_ color: Color) -> Double { Double(UIColor(color).cgColor.alpha) }

    for curve in [DrawerEdgeCurve.smoothstep, .linear] {
      let topStops = DrawerHeaderBackdrop.stops(
        background: .black, safeStop: 62.0 / 141.0,
        washStop: 122.0 * DrawerTunables.washStop.defaultValue / 141.0,
        washOpacity: DrawerTunables.washOpacity.defaultValue,
        curve: curve
      )
      #expect(topStops.first?.location == 0)
      #expect(topStops.last?.location == 1)
      #expect(topStops.map(\.location) == topStops.map(\.location).sorted())
      let topAlphas = topStops.map { alpha($0.color) }
      #expect(abs((topAlphas.first ?? 0) - 1) < 1e-6, "Solid through the status bar")
      #expect(abs(topAlphas.last ?? 1) < 1e-6, "Fades completely to 0 at the bottom of the top band")
      for index in 1..<topAlphas.count {
        let step = topAlphas[index - 1] - topAlphas[index]
        #expect(step >= -1e-6, "Monotonically non-increasing")
        #expect(step <= 0.35, "Bounded step across top stops (step=\(step))")
      }

      for reach in [DrawerTunables.controlsReach.defaultValue, 0.35] {
        let bar = 96 - 50 * reach
        let height = bar + DrawerTunables.bottomFade.defaultValue
        let safeStop = min(34.0 / height, 0.5)
        let washStop = min(max(bar * DrawerTunables.bottomWashStop.defaultValue / height, safeStop), 1)
        let bottomStops = DrawerFooterBackdrop.stops(
          background: .black, safeStop: safeStop, washStop: washStop,
          washOpacity: DrawerTunables.bottomWashOpacity.defaultValue, curve: curve
        )
        #expect(bottomStops.first?.location == 0)
        #expect(bottomStops.last?.location == 1)
        #expect(bottomStops.map(\.location) == bottomStops.map(\.location).sorted())
        let bottomAlphas = bottomStops.map { alpha($0.color) }
        #expect(abs(bottomAlphas.first ?? 1) < 1e-6, "Starts at 0 where the bottom edge begins")
        #expect(abs((bottomAlphas.last ?? 0) - 1) < 1e-6, "Reaches solid 1.0 through the bottom safe area")
        for index in 1..<bottomAlphas.count {
          let step = bottomAlphas[index] - bottomAlphas[index - 1]
          #expect(step >= -1e-6, "Monotonically non-decreasing")
          #expect(step <= 0.16, "No hard step between stops (step=\(step))")
        }
      }

      let topBlur = DrawerEdgeBlur.strengths(fadeStart: 122.0 / 141.0, curve: curve, edge: .top)
      #expect(topBlur.count == 33)
      #expect(topBlur.first == 1)
      #expect(abs(topBlur.last ?? 1) < 1e-6)
      for index in 1..<topBlur.count {
        #expect(topBlur[index - 1] >= topBlur[index] - 1e-6)
      }

      let bottomBlur = DrawerEdgeBlur.strengths(fadeStart: 0.65, curve: curve, edge: .bottom)
      #expect(bottomBlur.count == 33)
      #expect(abs(bottomBlur.first ?? 1) < 1e-6)
      #expect(bottomBlur.last == 1)
      for index in 1..<bottomBlur.count {
        #expect(bottomBlur[index] >= bottomBlur[index - 1] - 1e-6)
      }
    }
  }
}
