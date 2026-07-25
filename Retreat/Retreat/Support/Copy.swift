import SwiftUI

/// `"1 Website"`, `"14 Websites"` — one place so no surface invents its own
/// pluralization of a canonical term.
func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
    "\(count) \(count == 1 ? singular : plural)"
}

extension Binding {
    /// A `Bool` binding that is true while an optional value is staged and
    /// clears it when set to false — the shape sheets and alerts want.
    func isPresent<Staged>() -> Binding<Bool> where Value == Staged? {
        Binding<Bool>(
            get: { wrappedValue != nil },
            set: { isPresented in
                if !isPresented { wrappedValue = nil }
            }
        )
    }
}
