# `OpenCode/System`: OS Integrations, Live Activities & Share Bridges

Specs: [docs/system-integrations.md](../../docs/system-integrations.md), [docs/drawer-and-settings.md](../../docs/drawer-and-settings.md).

## What lives here

- **App Intents, Siri, Shortcuts, Controls & Spotlight (`Intents/`):** `AppShortcuts.swift`, `ControlIntents.swift`, `QuickActions.swift`, `SessionDirectory.swift`, `SystemAction.swift`, `SystemEntities.swift`, `SystemIntegrationClient.swift`, `SystemIntents.swift`, `SystemPromptSender.swift`.
- **Live Activities (`LiveActivity/`):** `DictationActivity.swift`, `DictationLiveActivityClient.swift`.
- **Share Extension handoff (`Share/`):** `ShareComposition.swift`, `ShareConversation.swift`, `ShareHandoff.swift` (models and the `Shares/` queue), `SharedImageEncoder.swift`, `ComposerFileStaging.swift`, `SharedItemLoader.swift`, `ShareInbox.swift`, `ShareSuggestion.swift`. Send to (moving a share from the New Session draft into a session's draft) lives in `Drawer/` (`SendToFeature`, `HomeFeature+SendTo`).
- **Does not belong here:** Extension-only UI controllers/views (`OpenCodeShare/`, `OpenCodeWidgets/`).

## Cross-target compilation rules (`Project.swift`)

Several files in `OpenCode/System/` are compiled directly into app extensions that **do not link TCA (`ComposableArchitecture`) or `Sharing`**:

- **Compiled into `OpenCodeShare`:** `ShareHandoff.swift`, `SharedImageEncoder.swift`, `ComposerFileStaging.swift`, `SharedItemLoader.swift`, `ShareConversation.swift`, `ShareComposition.swift` (alongside `Core/AppGroup.swift` and `Composer/AttachmentFileType.swift`). Keep these `Foundation` / `UIKit` / `ImageIO` / `CryptoKit` only.
- **Compiled into `OpenCodeWidgets` (`OPENCODE_WIDGETS`):** `DictationActivity.swift`, `SystemAction.swift`, `ControlIntents.swift`, `SystemEntities.swift`, `SessionDirectory.swift`. Note that `OpenCodeWidgets` has **no App Group entitlement**; widget entity queries read from the shared Keychain access group via `SessionDirectory.forQueries` (`#if OPENCODE_WIDGETS`).

## Canonical primitives (reuse, don't duplicate)

- **App Group suite & container:** Always reference `AppGroup.identifier` and `AppGroup.containerURL` (`Core/AppGroup.swift`) rather than hardcoding `"group.ai.opencode.mobilecode"`.
- **Opaque session identifiers:** `ShareConversation.serverKey(for:)` hashes `persistenceID` with SHA-256 so raw server URLs and credentials never reach Siri, Spotlight, Share Sheet suggestions, or push payloads.

- **Control copy:** `OpenCodeControlInfo` (`ControlIntents.swift`) is each control's name, symbol and description, for the widget's controls and Settings › Controls & Shortcuts; change it there, not in `OpenCodeControls.swift`.

## Verification

- Unit: `SystemIntegrationTests`, `ShareHandoffTests`, `ShareComposerTests`, `DictationLiveActivityTests`.
- UI: `SystemIntegrationTests`, `ShareComposerUITests`.
