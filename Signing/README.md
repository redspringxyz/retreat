# Signing assets

Two Developer ID provisioning profiles belong in this directory. They are
**gitignored** (`Signing/*.provisionprofile`) and must be re-downloaded from the
Apple Developer portal on a fresh machine:

| File | App ID | Carries |
|---|---|---|
| `Retreat_App_Developer_ID.provisionprofile` | `com.redspring.Retreat` | `com.apple.developer.system-extension.install`, and `com.apple.developer.networking.networkextension` including `content-filter-provider-systemextension` — the container app is signed with that value too (issue #60) |
| `Retreat_Filter_Developer_ID.provisionprofile` | `com.redspring.Retreat.filter` | `com.apple.developer.networking.networkextension` = `content-filter-provider-systemextension` |

`Scripts/release.sh` embeds the first at `Retreat.app/Contents/embedded.provisionprofile`
and the second inside the system extension, then re-signs inside-out. It refuses
to build anything when either file is missing, and names the file it wanted.

The Network Extension capability is already enabled on both App IDs. No Apple
approval is required for `content-filter-provider` — the request form covers
`NEHotspotHelper`-class APIs only.

Nothing else belongs here. The Developer ID *certificate* lives in the login
keychain, the notarization credentials live in a `notarytool` keychain profile,
and the Sparkle update-signing private key lives in the keychain too — see
`docs/distribution.md` § Key custody.
