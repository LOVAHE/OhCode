# `OpenCodeShare`: Share Extension Target

Spec: [docs/system-integrations.md](../docs/system-integrations.md).

## What lives here

- `ShareViewController.swift` (`UIViewController` entry point hosting `ShareView`, extracting `NSExtensionItem` attachments, saving the share for the app and opening the app on it).
- `ShareView.swift` & `ShareModel.swift` (the sheet's brief progress, Connect to a Server First, and fallback states, and its `@Observable` model).
- `ShareMotion.swift` (the app's motion roles for the sheet, built from `ShareComposition.Roles`, a unit-tested copy of `Motion`'s defaults: the extension can't compile `Motion`, which reads `TuningStore`). Animate through it, never with literal curves.
- `ShareNotifier.swift` (the local notification that opens the app when the sheet can't).
- `Info.plist` & `OpenCodeShare.entitlements`.

## Shared files compiled from `OpenCode/` (`Project.swift`)

`OpenCodeShare` links **no external Swift packages** (no TCA, no `Sharing`). It compiles these shared files from `OpenCode/`:

- `Core/AppGroup.swift` (the App Group container)
- `Composer/AttachmentFileType.swift` (file MIME & UTType classification)
- `System/Share/ShareHandoff.swift` (`ReceivedShare`, `ShareTargets`, the `Shares/` queue)
- `System/Share/SharedImageEncoder.swift` (the shared JPEG downscale and re-encode)
- `System/Share/ComposerFileStaging.swift` (`ComposerStagedFile`, staging and bounded copies)
- `System/Share/SharedItemLoader.swift` (`NSItemProvider` staging: images, files, links, text)
- `System/Share/ShareConversation.swift`, `ShareComposition.swift`

The target sets `OPENCODE_SHARE`; anything these files reach must stay TCA-free.

## Invariants & traps

- **The sheet never sends:** it saves the share to the `Shares/` queue (`.openInComposer`) and opens the app (`ShareConversation.continueURL`), which puts it in the New Session composer (or a Share Sheet suggestion's session) with Send to beside it. It holds no server credentials and makes no network requests.
- **Haptics exception:** Because `OpenCodeShare` does not link `Dependencies` or `HapticsClient`, `ShareView` is the **only** place in the repository permitted to use SwiftUI `.sensoryFeedback`.
- **Never decode a shared image at full size:** the extension has a ~120 MB memory limit. Go through `SharedImageEncoder` (downsamples from the file, or draws an in-memory `UIImage` once at the sent size); never `jpegData` or `pngData` on an original.
- **Keep pure decision logic in `ShareComposition`:** Put testable decisions in `System/Share/ShareComposition.swift` so `OpenCodeTests/ShareComposerTests.swift` can unit-test them directly in the main test target.

## Verification

- Unit: `ShareComposerTests`, `ShareHandoffTests`.
- UI: `ShareComposerUITests`, `ShareExtensionLabTests` (`~/bin/mac-sim-lease -- scripts/test-tier.sh area settings`).
