import Foundation
import NetworkExtension

// The system extension's entry point. `startSystemExtensionMode()` hands
// control to NetworkExtension, which instantiates the provider class named
// under `NEProviderClasses` in Info.plist — `FilterDataProvider` — and drives
// it from there.
//
// Nothing else belongs here: the extension has no user interface, no state of
// its own, and no authority over any Commitment (ADR 0013).
autoreleasepool {
    NEProvider.startSystemExtensionMode()
}

dispatchMain()
