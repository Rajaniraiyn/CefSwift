import AppKit
import Foundation
import Testing

@testable import CefKit

/// Titles and icons a page reports apply together, once per update, and
/// before its loading state changes.
@MainActor @Suite struct DisplayUpdateTests {
    @Test func titlesWaitForTheNextUpdateAndTheLastOneWins() {
        let first = CefPage(url: URL(string: "about:blank")!)
        let second = CefPage(url: URL(string: "about:blank")!)
        first.applyTitle("one")
        first.applyTitle("two")
        second.applyTitle("other")
        #expect(first.title == "" && second.title == "")
        CefDisplayUpdates.shared.flush()
        #expect(first.title == "two")
        #expect(second.title == "other")
    }

    @Test func aTitleChangedBackIsNoChange() {
        let page = CefPage(url: URL(string: "about:blank")!)
        page.applyTitle("a")
        CefDisplayUpdates.shared.flush()
        nonisolated(unsafe) var changes = 0
        withObservationTracking { _ = page.title } onChange: { changes += 1 }
        page.applyTitle("b")
        page.applyTitle("a")
        CefDisplayUpdates.shared.flush()
        #expect(page.title == "a")
        #expect(changes == 0)
    }

    @Test func aLoadingChangeAppliesThePendingTitleFirst() {
        let page = CefPage(url: URL(string: "about:blank")!)
        page.applyTitle("loaded")
        page.applyLoadingState(isLoading: false, canGoBack: false, canGoForward: false)
        #expect(page.title == "loaded")
    }

    @Test func anIconArrivesWithTheUpdate() {
        let page = CefPage(url: URL(string: "about:blank")!)
        let image = NSImage(size: CGSize(width: 16, height: 16))
        page.takeFavicon(image)
        #expect(page.favicon == nil)
        CefDisplayUpdates.shared.flush()
        #expect(page.favicon === image)
    }

    @Test func updatesComeAtMostOncePerFrame() async {
        let page = CefPage(url: URL(string: "about:blank")!)
        page.applyTitle("first")
        // The first change after a quiet frame applies on the next pass.
        await waitForMainQueue(seconds: 0.1)
        #expect(page.title == "first")
        page.applyTitle("second")
        #expect(page.title == "first")
        await waitForMainQueue(seconds: 0.1)
        #expect(page.title == "second")
    }

    private func waitForMainQueue(seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}
