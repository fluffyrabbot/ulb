# Universal Like Button

A floating reaction button for macOS. Drag an image, a file, a link or text onto it,
drop on a reaction, and the content is saved to a personal history filed by reaction.

## Use

- Drag content over the button; it expands into one cell per reaction. Drop on a cell.
- Click a reaction to save the clipboard under it. Control-Option-Command-L saves the
  clipboard under the first reaction.
- Drag the button itself to move it. The menu bar item opens the history.

## Build, run, test

The Xcode project is generated from `project.yml` and is not committed.

```bash
xcodegen generate
```

```bash
xcodebuild -project UniversalLikeButton.xcodeproj -scheme UniversalLikeButton -derivedDataPath build -quiet build
```

```bash
open "build/Build/Products/Debug/Universal Like Button.app"
```

```bash
swift test
```

`-StoreDirectory <path>` as a launch argument replaces the default store location,
`~/Library/Application Support/io.github.fluffyrabbot.universal-like-button`.
`swift Scripts/list_panel_windows.swift` reports whether the panel is on screen.

## Layout

| Path | Contents |
|---|---|
| `Sources/LikeButtonCore` | Reaction, item, provenance, capture classification and the store. No AppKit; shared with the future iOS app. |
| `Sources/LikeButtonMacOS` | Pasteboard reading, the floating panel, the drop view, history, menu bar item and hotkey. |
| `Application` | The application target's entry point; it only starts `LikeButtonMacOS`. |

## Decisions

- **Gesture:** content is dragged onto the button. This needs no privacy permission.
  Dragging the button onto content is a later tier that asks for Accessibility and
  Screen Recording.
- **Distribution:** direct download, Developer ID signed and notarized, outside the
  Mac App Store sandbox, so the later tier can read other applications' interface
  elements. Builds are signed ad hoc until then.
- **Store:** one directory per item (`items/<id>/item.json` plus the payload file under `payload/`),
  assembled under `incoming/` and moved into place in one step. Extensions and other
  processes can add items without sharing a database.
- **Promised files:** when a drag carries both a promised file and image bytes, the
  promised file is stored, since it is the source's original.
- **Move-only drags are refused**, so a source never deletes its original after a drop.
