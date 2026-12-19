# `OpenCode/Settings`: Settings, Connection Scope, Pairing & Onboarding

Specs: [docs/drawer-and-settings.md](../../docs/drawer-and-settings.md), [docs/experiments.md](../../docs/experiments.md).

## What lives here

- **Settings & server management:** `SettingsView.swift`, `SettingsRows.swift` (`SettingsRow`, `SettingsIcon`, and `SettingsMenuRow` for every choice in a Settings list), `ModelVisibilitySettings.swift` (Settings › Models, Hide Unused Models), `SettingsPresentation.swift`, `SettingsServers.swift`, `PairingScanner.swift`, `Experimental/` (`ExperimentalFeature`), `ExperimentalFeatures.swift` (groups, the dependency and `@Shared` keys).
- **Controls & Shortcuts (both builds):** `ControlsAndShortcutsView.swift` (the page and its root row), `ControlsAndShortcutsFeature.swift` (the sample Live Activity and Notification Settings). `PlaygroundsSettingsView.swift` holds Developer › Playgrounds.
- **About (App Store build):** `AboutView.swift` (Settings › About in place of Developer when `APP_STORE` is set; `AppLinks` holds the privacy policy and support links).
- **Connection card & health:** `ConnectionCard.swift`, `ConnectionHealth.swift`, `ConnectionMonitor.swift`, `ConnectionScope.swift`, `ConnectionScopeShaders.metal`.
- **Onboarding (`Onboarding/`):** the first run's Resonance onboarding (`ResonanceFeature.swift` its beats and choices, `ResonanceModel.swift` what shows and the field's scene, `ResonanceTunables.swift` palette, geometry and Tunables, `ResonanceView.swift` and its `+Scan`, `+Status`, `+Sheets` pages, `ResonanceParts.swift`, `ResonanceField.swift` and `ResonanceShaders.metal` the Metal field, `ResonanceCamera.swift` the camera client and feed; the flow itself is `App/AppFeature+Resonance.swift`); `OnboardingPlaygroundFeature.swift`, `OnboardingPlaygroundView.swift`, `OnboardingPlaygroundControls.swift`, `OnboardingCamera.swift`, `SignalField.swift`, `SignalFieldShaders.metal`.
- **Appearance:** `AppearanceSettingsView.swift` (themes, `Core/Theme/`).
- **Does not belong here:** Keychain/AppGroup primitives (`Core/`), server HTTP client (`Server/`), or Diagnostics timeline views (`Diagnostics/`).

## Canonical primitives (reuse, don't duplicate)

- **Shared Metal device:** `ConnectionScope` uses `DotScopeMetalShared` (`Session/AgentActivity/AgentActivityGlyph.swift`) for `MTKView` setup.

## Invariants & traps

- **Experimental features off by default:** Every unfinished or experimental feature is a case of `ExperimentalFeature` (`Experimental/ExperimentalFeature.swift`), defaulting to `false` (`docs/experiments.md`).
- **Pairing scanner simulator support:** `PairingScanner.swift` uses `AVFoundation` (not `DataScannerViewController`) so `isCameraAvailable` is honest on Simulator and falls back cleanly to pasting a pairing link (`{"code","urls"}` JSON or single `https` URL).
- **Typography:** Onboarding brand marks in `Onboarding/` are the only place in the app permitted to use `BerkeleyMono`; everything else uses SF.

## Verification

- Unit: `HapticsAuditTests` (Resonance haptics and beats), `ControlsAndShortcutsTests`, `ConnectionHealthTests`, `ConnectionErrorReportTests`, `OnboardingPlaygroundFeatureTests`.
- UI: `~/bin/mac-sim-lease -- scripts/test-tier.sh area settings`.
