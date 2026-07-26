# Retreat app icon

The Retreat icon uses the selected original three-stone cairn artwork. The
source image is kept byte-for-byte so the shipping icon does not drift into a
vector approximation.

## Source

- `retreat-app-icon-master.png` is the exact 1254 × 1254 selected artwork.
- `retreat-app-icon-transparent-master.png` contains the exact same RGB pixels
  with a clean antialiased alpha edge replacing the source's outer black canvas.
- `Scripts/prepare-app-icon.swift` scales the transparent master to the 1024 px
  macOS master without imposing a new geometric mask.

The app's stateful menu-bar glyph remains separate. It continues to use one
enclosure with distinct Setup, Idle, Active, and Degraded fills, as specified
in `docs/design/menu-bar.md`.

## Regenerating the AppIcon set

Run:

```sh
Scripts/generate-app-icons.sh
```

The script prepares the 1024 px master and derives every macOS icon size
referenced by `AppIcon.appiconset/Contents.json`.
