import AppKit
import SwiftUI
import Testing

@testable import Retreat

/// The rule the onboarding sheet's fixed size implies: **no state of any step may
/// render a control the sheet cannot show** (issue #55, defect 6).
///
/// The sheet is 580×560 and the approvals step overflowed it as soon as a recovery
/// panel appeared under the two rows — the footer was drawn half off the bottom
/// edge, and nothing scrolled, so the deep link and the caption beside it were
/// simply unreachable.
///
/// **What this suite can and cannot see.** It drives ``OnboardingStepLayout``, the
/// container every step's body and footer now go through, with content far taller
/// than the sheet, and asks AppKit where the footer actually ended up. That is a
/// real layout pass, not a declaration. What it does *not* do is exercise the
/// composed scene graph — a sheet presented off a window, at every step, at every
/// accessibility text size — because nothing in this project does, and pretending
/// otherwise is how a clipped footer shipped. The four steps being *inside* this
/// container is checked by reading them; walking the sheet is case 15 on the
/// manual checklist in `docs/design/onboarding.md`.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
struct OnboardingSheetLayoutTests {
    /// The height the footers in these cases are given, so the assertions have a
    /// number to be about.
    let footerHeight: CGFloat = 22

    /// Lays a view out at the sheet's exact size, inside a window, the way the
    /// sheet does.
    func layOut(_ view: some View) -> NSWindow {
        let content = CGRect(
            x: 0,
            y: 0,
            width: OnboardingSheet.width,
            height: OnboardingSheet.height
        )
        let window = NSWindow(
            contentRect: content,
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = content
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return window
    }

    /// The defect, at the level a layout pass can see it: a body three sheets
    /// tall must not take the footer's room with it. The old fixed stack put the
    /// footer wherever the content ended, which for the approvals step with a
    /// recovery panel was past the bottom edge.
    @Test("A step taller than the sheet still leaves the footer its room inside the sheet")
    func aTallStepKeepsItsFooterOnScreen() throws {
        let layout = OnboardingStepLayout {
            // Three sheets tall: whatever the real steps grow to, this is past
            // it.
            Color.clear.frame(height: OnboardingSheet.height * 3)
        } footer: {
            Color.clear.frame(height: footerHeight)
        }

        let window = layOut(layout)
        let host = try #require(window.contentView)
        let scrollView = try #require(host.firstDescendant(of: NSScrollView.self))

        // The scrolling body is inside the sheet…
        #expect(host.bounds.contains(scrollView.frame))
        // …and it stopped short of the bottom by at least the footer's height,
        // so what is pinned down there is inside the sheet too.
        #expect(host.bounds.height - scrollView.frame.height >= footerHeight)
    }

    /// The counterpart, so the case above cannot pass by accident: the room comes
    /// from the footer being there, and a step with nothing to pin gets the whole
    /// sheet for its body.
    @Test("A step with nothing to pin gives its body the whole sheet")
    func aFooterlessStepUsesTheWholeSheet() throws {
        let layout = OnboardingStepLayout {
            Color.clear.frame(height: OnboardingSheet.height * 3)
        }

        let window = layOut(layout)
        let host = try #require(window.contentView)
        let scrollView = try #require(host.firstDescendant(of: NSScrollView.self))

        #expect(abs(scrollView.frame.height - host.bounds.height) < 0.5)
    }

    /// The other half of "fits or scrolls": the body that could not fit is
    /// reachable, rather than clipped. A scroll view with content taller than
    /// itself has somewhere to scroll to; the fixed stack it replaced did not.
    @Test("A step taller than the sheet scrolls rather than being cut off")
    func aTallStepScrolls() async throws {
        let layout = OnboardingStepLayout {
            Color.clear.frame(height: OnboardingSheet.height * 3)
        } footer: {
            Color.clear.frame(height: 22)
        }

        let window = layOut(layout)
        let host = try #require(window.contentView)
        let scrollView = try #require(host.firstDescendant(of: NSScrollView.self))

        #expect(scrollView.documentView != nil)
        #expect(
            try #require(scrollView.documentView).bounds.height
                > scrollView.contentView.bounds.height
        )
    }

    /// A step that fits must not scroll: rubber-banding on a step with nothing
    /// hidden suggests something is.
    @Test("A step that fits has nothing to scroll")
    func aShortStepDoesNotScroll() throws {
        let layout = OnboardingStepLayout {
            Color.clear.frame(height: 40)
        } footer: {
            Color.clear.frame(height: 22)
        }

        let window = layOut(layout)
        let host = try #require(window.contentView)
        let scrollView = try #require(host.firstDescendant(of: NSScrollView.self))
        let document = try #require(scrollView.documentView)

        #expect(document.bounds.height <= scrollView.contentView.bounds.height + 0.5)
    }

    /// The sheet's size is stated in one place, so the rule above has one number
    /// to be true about.
    @Test("The sheet's size lives in one place")
    func theSheetsSizeIsStatedOnce() {
        #expect(OnboardingSheet.width == 580)
        #expect(OnboardingSheet.height == 560)
    }
}

extension NSView {
    /// The first descendant of a kind, breadth-first. Only used to look inside a
    /// SwiftUI layout in a test.
    func firstDescendant<V: NSView>(of kind: V.Type) -> V? {
        var queue: [NSView] = subviews
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if let match = next as? V { return match }
            queue.append(contentsOf: next.subviews)
        }
        return nil
    }
}
