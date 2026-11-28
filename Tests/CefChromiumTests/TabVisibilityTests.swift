import Foundation
import Testing

@testable import CefChromium
@testable import CefKit

/// Every tab of a window Chromium draws has the window's content view as
/// its CEF window handle, so CefKit learns from the tab strip which tab
/// is shown: a background tab is hidden and can be discarded.
@MainActor
struct TabVisibilityTests {
    @Test func aTabTellsItsPageWhetherItIsShown() {
        let strip = CefTabs(profile: .incognito())
        let tab = CefTab(id: CefTab.ID(rawValue: 1), strip: strip)
        let page = CefPage(url: URL(string: "about:blank")!)
        #expect(page.isActiveChromiumTab == nil)

        tab.page = page
        #expect(page.isActiveChromiumTab == false)
        tab.isActive = true
        #expect(page.isActiveChromiumTab == true)
        tab.isActive = false
        #expect(page.isActiveChromiumTab == false)
    }

    @Test func aPageNoLongerInATabForgetsIt() {
        let strip = CefTabs(profile: .incognito())
        let tab = CefTab(id: CefTab.ID(rawValue: 2), strip: strip)
        let first = CefPage(url: URL(string: "about:blank")!)
        let second = CefPage(url: URL(string: "about:blank")!)
        tab.isActive = true
        tab.page = first
        #expect(first.isActiveChromiumTab == true)

        tab.page = second
        #expect(first.isActiveChromiumTab == nil)
        #expect(second.isActiveChromiumTab == true)
        tab.page = nil
        #expect(second.isActiveChromiumTab == nil)
    }
}
