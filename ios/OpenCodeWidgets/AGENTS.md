# `OpenCodeWidgets`: Control Center & Live Activities Extension

Specs: [docs/system-integrations.md](../docs/system-integrations.md).

## What lives here

- `OpenCodeWidgetsBundle.swift` (`@main` `WidgetBundle` registering Live Activities and Control Center controls).
- `OpenCodeControls.swift` (Control Center controls for opening a session or starting a new session).
- `DictationLiveActivity.swift` (Dynamic Island & Lock Screen presentation for active dictation).
- `Assets.xcassets/`, `Info.plist`, & `OpenCodeWidgets.entitlements`.

## Shared files compiled from `OpenCode/` (`Project.swift`)

`OpenCodeWidgets` compiles with `-DOPENCODE_WIDGETS` (`SWIFT_ACTIVE_COMPILATION_CONDITIONS`) and shares:

- `System/LiveActivity/DictationActivity.swift`
- `System/Intents/SystemAction.swift`, `ControlIntents.swift`, `SystemEntities.swift`, `SessionDirectory.swift`

## Invariants & traps

- **No App Group in `OpenCodeWidgets`:** The widget extension does not carry the App Group entitlement. Control Center entity queries (`SessionDirectory.forQueries`) read the session directory from the controls Keychain access group (`$(AppIdentifierPrefix)ai.opencode.mobilecode.controls`), gated under `#if OPENCODE_WIDGETS`.
- **No TCA imports in shared widget files:** Files compiled into `OpenCodeWidgets` must not import `ComposableArchitecture` or `Sharing`.

## Verification

- Unit: `DictationLiveActivityTests`, `SystemIntegrationTests`.
