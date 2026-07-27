import SwiftUI

/// Retreat's one brand hue — the cairn's forest green (#2E523F, the app
/// icon's ground).
///
/// Used only as the quiet wash behind the active header and the tint of its
/// chips, always over the window's own background so it stays a wash rather
/// than a colour block. Everything else in the app is semantic or standard:
/// status colours carry states, and this carries the brand.
enum RetreatBrand {
    static let forest = Color(red: 46 / 255, green: 82 / 255, blue: 63 / 255)
}
