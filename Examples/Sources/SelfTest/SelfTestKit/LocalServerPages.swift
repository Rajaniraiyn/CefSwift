import CoreGraphics
import Foundation

// The pages LocalServer serves for checks in other modules.

/// The pages of the context-menu checks, which `LocalServer` serves under
/// `/menu/`: on http, as Chrome's QR code and sharing items want.
enum MenuPages {
    package static func content(for path: String) -> (type: String, body: Data)? {
        switch path {
        case "page.html":
            return ("text/html", Data("""
                <title>menu</title>
                <style>body { margin: 0; font: 16px sans-serif } body > * { position: absolute }</style>
                <p id=text style="left: 10px; top: 0">Plain words to select</p>
                <a id=link href="target.html" style="left: 10px; top: 50px">A link</a>
                <img id=image src="icon.png" width=40 height=40 style="left: 10px; top: 90px">
                <a id=imagelink href="target.html" style="left: 70px; top: 90px"><img src="icon.png" width=40 height=40></a>
                <input id=field value="hello world" style="left: 10px; top: 150px; width: 200px">
                <textarea id=misspelt spellcheck=true style="left: 10px; top: 190px; width: 200px; height: 40px"></textarea>
                <video id=video src="tone.wav" controls style="left: 250px; top: 10px; width: 160px; height: 90px"></video>
                <audio id=audio src="tone.wav" controls style="left: 250px; top: 120px"></audio>
                <canvas id=canvas width=60 height=40 style="left: 250px; top: 180px; background: #ccc"></canvas>
                <iframe id=frame src="frame.html" style="left: 450px; top: 10px; width: 150px; height: 100px"></iframe>
                """.utf8))
        case "frame.html": return ("text/html", Data("<title>frame</title><p>frame</p>".utf8))
        case "target.html": return ("text/html", Data("<title>target</title><p>target</p>".utf8))
        case "icon.png": return ("image/png", EdgePages.iconPNG)
        case "tone.wav": return ("audio/wav", EdgePages.toneWAV)
        case "doc.pdf": return ("application/pdf", pdf)
        default: return nil
        }
    }

    /// A one-page PDF.
    package static let pdf: Data = {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return Data() }
        context.beginPDFPage(nil)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 20, y: 20, width: 100, height: 60))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }()
}

/// The passkey checks' page, at `/passkeys…`.
enum PasskeyChecks {
    /// The test page. Each call reports its outcome instead of throwing.
    package static let page = """
        <!doctype html><title>passkeys</title>
        <script>
          // The document's first script: it calls before anything else runs.
          if (location.search.includes('early')) {
            window.__early = navigator.credentials.get({ publicKey: {
              challenge: new Uint8Array(16), rpId: 'localhost', timeout: 3000 } }).then(() => 'ok', e => e.name);
          }
        </script>
        <button id=go style="position:fixed;left:0;top:0;width:300px;height:200px">Sign in</button>
        <script>
          const b64 = buffer => btoa(String.fromCharCode(...new Uint8Array(buffer)))
            .replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
          const report = promise => promise.then(
            c => ({ ok: true, id: c.id, user: c.response.userHandle ? b64(c.response.userHandle) : null }),
            e => ({ ok: false, error: e.name, message: e.message }));
          function register() {
            return report(navigator.credentials.create({ publicKey: {
              challenge: new Uint8Array(32), rp: { name: 'SelfTest', id: 'localhost' },
              user: { id: new Uint8Array([1, 2, 3, 4]), name: 'ada@example.com', displayName: 'Ada' },
              pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
              authenticatorSelection: { residentKey: 'required', userVerification: 'preferred' },
              timeout: 15000 } }));
          }
          function signIn(extra) {
            return report(navigator.credentials.get({ publicKey: Object.assign({
              challenge: new Uint8Array(32), rpId: 'localhost', userVerification: 'preferred', timeout: 15000 }, extra) }));
          }
          document.getElementById('go').onclick = () => { window.__clicked = signIn(); };
        </script>
        """
}

/// The pages of the profile policy checks, at `/policy/…` on the local server.
enum ProfilePolicyPages {
    package static func content(for name: String) -> (String, Data, [(String, String)])? {
        switch name {
        case "page", "popup":
            return ("text/html", Data("<title>policy</title><p>policy</p>".utf8), [])
        case "allowed", "blocked":
            return ("text/plain", Data("ok".utf8), [])
        case "image.png":
            // One opaque pixel.
            let png = Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")
            return ("image/png", png ?? Data(), [])
        case "set-cookie":
            return ("text/plain", Data("set".utf8), [("Set-Cookie", "policyCookie=yes; Path=/")])
        case "sw-page":
            // The worker fetches a blocked address and reports how it went.
            return ("text/html", Data("""
                <title>sw</title>
                <script>
                navigator.serviceWorker.addEventListener('message', e => { window.__worker = e.data; });
                navigator.serviceWorker.register('/policy/sw.js').then(() => navigator.serviceWorker.ready)
                  .then(r => r.active.postMessage('go'), e => { window.__worker = 'register failed: ' + e; });
                </script>
                """.utf8), [])
        case "sw.js":
            return ("text/javascript", Data("""
                self.addEventListener('install', () => self.skipWaiting());
                self.addEventListener('activate', e => e.waitUntil(clients.claim()));
                self.addEventListener('message', e => {
                  fetch('/policy/blocked').then(r => 'status ' + r.status, () => 'blocked')
                    .then(result => e.source.postMessage(result));
                });
                """.utf8), [])
        default:
            return nil
        }
    }
}

/// The surface inventory's pages, at `/surfaces` and `/french`.
extension SelfTest {
    /// A page with something to click for each surface a page opens.
    nonisolated static let surfaceInventoryPage = """
        <!doctype html><html lang="en"><title>surfaces</title>
        <style>body{font:16px system-ui} input,select,button,video{display:block;margin:6px}</style>
        <p>Surfaces: a page on http, which counts as secure on 127.0.0.1. <a id=link href=/page title="A tooltip">A link</a></p>
        <input id=file type=file><input id=color type=color><input id=date type=date>
        <select id=select><option>One</option><option>Two</option></select>
        <form id=login action=/page method=post><input id=user name=username autocomplete=username>
        <input id=pass name=password type=password autocomplete=current-password><button id=submit>Sign in</button></form>
        <form id=address action=/page method=post><input name=name autocomplete=name><input name=street autocomplete=street-address>
        <input name=city autocomplete=address-level2><input name=zip autocomplete=postal-code><input name=email autocomplete=email></form>
        <canvas id=canvas width=160 height=90></canvas><video id=video width=160 height=90 muted autoplay></video>
        <a id=download1 href=/one.txt download>one</a><a id=download2 href=/two.txt download>two</a>
        <a id=external href="cefswift-selftest-unhandled:hello">external</a>
        <script>
        const c = document.getElementById('canvas'), g = c.getContext('2d');
        setInterval(() => { g.fillStyle = '#' + Math.floor(Math.random() * 0xffffff).toString(16).padStart(6, '0'); g.fillRect(0, 0, 160, 90) }, 200);
        document.getElementById('video').srcObject = c.captureStream(5);
        </script>
        """

    /// The French page translate offers to translate.
    nonisolated static let surfaceInventoryFrenchPage = """
        <!doctype html><html lang="fr"><title>bonjour</title><p>Bonjour tout le monde. Ceci est une page écrite en français,
        avec assez de texte pour que la détection de la langue la reconnaisse comme telle. Le chat dort sur le canapé
        pendant que la pluie tombe doucement sur les toits de la ville.</p></html>
        """
}
