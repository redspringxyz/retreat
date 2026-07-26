# Signing assets

Three Developer ID provisioning profiles belong in this directory. They are
**gitignored** (`Signing/*.provisionprofile`) and must be re-downloaded from the
Apple Developer portal on a fresh machine:

| File | App ID | Carries |
|---|---|---|
| `Retreat_App_Developer_ID.provisionprofile` | `com.redspring.Retreat` | `com.apple.developer.system-extension.install`, and `com.apple.developer.networking.networkextension` including `content-filter-provider-systemextension` — the container app is signed with that value too (issue #60) |
| `Retreat_Filter_Developer_ID.provisionprofile` | `com.redspring.Retreat.filter` | `com.apple.developer.networking.networkextension` = `content-filter-provider-systemextension` |
| `Retreat_Daemon_Developer_ID.provisionprofile` | `com.redspring.Retreat.daemon` | `com.apple.developer.networking.networkextension` = `content-filter-provider-systemextension` |

`Scripts/release.sh` embeds the first at `Retreat.app/Contents/embedded.provisionprofile`,
the second inside the system extension and the third inside the daemon's wrapper
bundle at `Contents/Library/Helpers/RetreatDaemon.app/Contents/`, then re-signs
inside-out. It refuses to build anything when any of them is missing, and names
the file it wanted.

The Network Extension capability is already enabled on the app and filter App
IDs. No Apple approval is required for `content-filter-provider` — the request
form covers `NEHotspotHelper`-class APIs only.

**The daemon's App ID and profile are the newest of the three, and may still need
creating.** The daemon carries the same restricted entitlement because it arms
and disarms the filter configuration through `NEFilterManager` (ADR 0014), and a
restricted entitlement is authorized by a profile or not at all — which is why
the daemon ships inside a bundle that can embed one (issue #82). Create the App
ID for `com.redspring.Retreat.daemon` with the Network Extensions capability,
mint a Developer ID profile for it, and save it here. See `docs/distribution.md`
§ "The daemon's restricted entitlement".

Nothing else belongs here. The Developer ID *certificate* lives in the login
keychain, the notarization credentials live in a `notarytool` keychain profile,
and the Sparkle update-signing private key lives in the keychain too — see
`docs/distribution.md` § Key custody.
