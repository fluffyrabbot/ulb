# Contributing to Universal Like Button

Contributions are welcome. Because this repository mixes `MIT` and `GPL-3.0-only` components, contributor licensing depends on which paths your change touches.

## No CLA for MIT-Licensed Directories

No Contributor License Agreement (CLA) is required for contributions limited to the `MIT`-licensed components (`LICENSE-MIT` and `BrowserExtension/LICENSE`):

- `BrowserExtension/`
- `Sources/LikeButtonCore/`
- `Sources/LikeButtonHost/`
- `Sources/LikeButtonHostCommand/`
- `Sources/LikeButtonApplicationInterface/`
- `Sources/LikeButtonScriptGenerator/`
- `Sources/LikeButtonScriptGeneratorCommand/`
- `Sources/SafeFetch/`
- `Sources/CLinuxFileSystem/`
- `Sources/CWindowsSystem/`
- `Sources/CWindowsHost/`
- `Scripts/`
- `Package.swift`, `project.yml`, `package.json`
- `docs/`
- `Tests/`, `BrowserExtensionTests/`, `PageTests/`, `TestSupport/`

By submitting a contribution to these directories, you agree to license your contribution under the `MIT` license.

## Scoped CLA for `Sources/LikeButtonMacOS/**`, `Sources/LikeButtonShare/**`, `Application/**`, and `iOS/**`

`Sources/LikeButtonMacOS/`, `Sources/LikeButtonShare/`, `Application/`, and `iOS/` are licensed under `GPL-3.0-only` ([LICENSE](LICENSE)). Official Universal Like Button distributions (`LikeButtonPro` and Setapp builds) link the native app shells against proprietary licensing/recall modules and therefore require a lightweight, scoped CLA **only** when a contribution touches `Sources/LikeButtonMacOS/**`, `Sources/LikeButtonShare/**`, `Application/**`, or `iOS/**`.

If your change can be split between `MIT` paths and `GPL-3.0-only` application paths, keeping those changes in separate commits or pull requests ensures `MIT` contributions require no CLA.

### Scoped CLA Terms

By submitting a contribution that modifies `Sources/LikeButtonMacOS/**`, `Sources/LikeButtonShare/**`, `Application/**`, or `iOS/**`, you confirm that:

1. You retain copyright in your contribution and license it under `GPL-3.0-only`.
2. You are legally entitled to grant this license (and, where applicable, have obtained any necessary employer or school clearance).
3. You grant **Memory Sync Hub LLC** a perpetual, worldwide, non-exclusive, royalty-free, irrevocable license to use, modify, and distribute your contribution in official Universal Like Button (`LikeButtonPro` / Setapp) builds alongside `GPL-3.0-only`.

For pull requests touching `Sources/LikeButtonMacOS/**`, `Sources/LikeButtonShare/**`, `Application/**`, or `iOS/**`, include the line below in the pull request description:

> I accept the Universal Like Button Scoped CLA in `CONTRIBUTING.md` for changes to `Sources/LikeButtonMacOS/**`, `Sources/LikeButtonShare/**`, `Application/**`, and `iOS/**`.

## Trademarks

Do not use the "Universal Like Button" name, the bundle identifier `com.memorysynchub.universal-like-button`, or the official app icon for unofficial redistributed builds. See the trademark notice in [README.md](README.md#license-and-trademarks).

## Security

Please report security issues privately according to [SECURITY.md](SECURITY.md) rather than opening a public issue.

## Verification

Contributors building on macOS without an Apple Development certificate can pass `APPLE_SIGNING_IDENTITY=-` to `xcodebuild` for an ad-hoc local build (note that macOS folder permissions only persist across rebuilds with a stable certificate). Before submitting changes, run the relevant suites documented in [README.md](README.md#build-verify-and-package):

```bash
swift test
npm --workspace=BrowserExtensionTests test
npm --workspace=PageTests test
sh Scripts/verify-macos.sh
```
