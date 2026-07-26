# Retreat brand mark

The Retreat mark is a three-stone cairn: calm enough to feel native to macOS,
but balanced deliberately enough to express a Commitment that holds.

## Sources

- `retreat-app-icon.svg` is the editable 1024 × 1024 vector artwork.
- `retreat-cairn-template.svg` is the single-colour derivative for small,
  template-rendered contexts.
- `Scripts/render-app-icon.swift` mirrors the vector geometry in Core Graphics
  so the shipping PNGs can be regenerated with only macOS system tools.

The app icon uses forest `#173A2E`, warm ivory `#FFF9E9`, and quiet sage
highlights. It contains exactly three stones, keeps generous negative space,
and avoids text or enforcement clichés such as locks and shields.

The template cairn is available in the asset catalog as `RetreatCairn`, but it
does not replace the app's stateful menu-bar glyph. The menu-bar glyph continues
to use one enclosure with distinct Setup, Idle, Active, and Degraded fills, as
specified in `docs/design/menu-bar.md`.

## Regenerating the AppIcon set

Run:

```sh
Scripts/generate-app-icons.sh
```

The script renders the 1024 px master and derives every macOS icon size
referenced by `AppIcon.appiconset/Contents.json`.
