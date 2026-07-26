# Retreat app icon

The Retreat icon uses the selected original three-stone cairn artwork. The
source image is kept byte-for-byte so the shipping icon does not drift into a
vector approximation.

## Source

- `retreat-app-icon-master.png` is the exact 1254 × 1254 selected artwork.
- `retreat-app-icon-transparent-master.png` contains the exact same RGB pixels
  with a clean antialiased alpha edge replacing the source's outer black canvas.
- `Scripts/prepare-app-icon.swift` centers the transparent master in an 860 px
  frame on Apple's 1024 px app-icon canvas. This places the artwork's primary
  rounded rectangle at approximately 824 px, matching the optical bounds of
  Apple's macOS production grid, without imposing a new geometric mask.

The inset is intentional. Scaling the artwork edge-to-edge made Retreat appear
larger than neighboring apps in the Dock even though the PNG dimensions were
technically correct. The centered preparation keeps the original cairn and
background untouched while giving the icon the same visual footprint as native
macOS icons. See Apple's [app icon guidance][apple-app-icons].

The app's stateful menu-bar glyph remains separate. It uses a simplified cairn
with the Setup, Idle, Active, and Degraded treatments specified in
`docs/design/menu-bar.md`.

## Regenerating the AppIcon set

Run:

```sh
Scripts/generate-app-icons.sh
```

The script prepares the 1024 px master and derives every macOS icon size
referenced by `AppIcon.appiconset/Contents.json`.

[apple-app-icons]: https://developer.apple.com/design/human-interface-guidelines/app-icons/
