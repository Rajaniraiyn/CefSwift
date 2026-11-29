import CefSwiftUI
import SwiftUI

/// `click(at:)`, `typeText(_:)`, `press(_:modifiers:)` and `scroll(at:by:)`
/// send CEF's portable input events straight to web content: the same
/// calls drive a windowed page, as here, a Chrome-style one or an
/// offscreen one, with no AppKit events and no DevTools session. The
/// page's own listeners see ordinary trusted events (`isTrusted`).
struct InputEventsDemo: Demo {
    let title = "Input Events"
    let summary = "Filling in a form from Swift with clicks, typed text and key presses, as automation and agents drive a page."
    let symbol = "keyboard"
    let category = DemoCategory.page

    func makeView() -> some View { InputEventsView() }
}

extension SamplePage {
    static let inputForm = SamplePage("input-form.html", title: "Input Events", body: """
        <h1>Sign up</h1>
        <p><input id="name" placeholder="Name" style="position:absolute; left:36px; top:90px; width:260px; height:30px"></p>
        <p><input id="email" placeholder="Email" style="position:absolute; left:36px; top:140px; width:260px; height:30px"></p>
        <p class="muted" id="log" style="position:absolute; left:36px; top:190px">Events appear here.</p>
        <script>
        const log = document.getElementById('log');
        for (const type of ['mousedown', 'keydown', 'submit'])
          addEventListener(type, e => { log.textContent = `${type}${e.key ? ' ' + e.key : ''}, trusted: ${e.isTrusted}`; }, true);
        addEventListener('keydown', e => {
          if (e.key === 'Enter') log.textContent = `Submitted: ${document.getElementById('name').value} <${document.getElementById('email').value}>`;
        });
        </script>
        """)
}

private struct InputEventsView: View {
    @ViewState private var page = CefPage(url: SamplePage.inputForm.url)

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Fill In the Form") { fill() }
                Button("Clear") { page.reload() }
            }
            .padding(10)
            Divider()
            CefWebView(page)
        }
        .readyWhenLoaded(page)
        .onDisappear { page.close(force: true) }
    }

    private func fill() {
        page.hostViewDidBecomeKey()
        page.click(at: CGPoint(x: 120, y: 105))
        page.typeText("Ada Lovelace")
        page.click(at: CGPoint(x: 120, y: 155))
        page.typeText("ada@example.com")
        page.press(.enter)
    }
}
