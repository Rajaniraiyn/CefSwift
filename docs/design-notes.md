# Design notes

Measurements behind choices CefSwift has made, and mechanisms it measured
and does not use. The [guide](guide.md) describes what CefSwift does; this
page records why. Figures come from the machine and method described in
the guide's [Footprint and launch time](guide.md#footprint-and-launch-time)
section unless a note says otherwise: an Apple M3 MacBook with 16 GB of
memory, macOS 27.2.1, CEF 156.0.28, 2026-11-12.

## Loading the framework at launch

`swift package cef bundle` links the framework into the app executable and
the helpers, so dyld loads it at launch, instead of CefKit loading it with
`dlopen`
([architecture](architecture.md#loading-the-framework-at-launch)). With
`dlopen`, each process holds about 12 MB of the framework's data as private
memory instead of clean, shared memory. The same apps before and after
that change and the presets' process settings (`measure-footprint.py`,
median of five runs); linking at launch accounts for most of the
difference:

| App | Processes | Memory | Launch |
|---|---|---|---|
| `CefWebView` with `.embedded` (the Minimal example), before | 6 | 185 MB | 276 ms |
| The same, after | 5 | 88 MB | 306 ms |
| Browser example, one tab (`.chrome` with its own name and scheme), before | 8 | 371 MB | 559 ms |
| The same, after | 7 | 166 MB | 551 ms |

Launch times vary by about 30 ms from run to run, so neither change
measurably changes them.

## Service hosts: Mojo handlers, not the WebUI apps

`CefBookmarks`, `CefHistory`, `CefAutocomplete` and discarding call the
Mojo handlers of Chromium's internal pages from hidden hosts. An earlier
design opened each page's WebUI app in its host instead. Those hosts cost
38 to 83 MB each, and their first call took as long as with the handlers.
The Browser example, measured with `measure-services.py page` (median of
three) on a build without the passkey and Chromium-panel code:

| Browser example | Handlers: processes | Memory | WebUI apps: processes | Memory |
|---|---|---|---|---|
| At launch | 6 | 143 MB | 8 | 264 MB |
| After typing in the address field, bookmarking the page and opening the menu bar | 9 | 217 MB | 10 | 305 MB |
| 40 s later, once the hosts have closed | 6 | 157 MB | 10 | 290 MB |

## Service calls, measured

`SelfTest -benchmark services` calls each service on warm hosts and puts
them under load; the numbers below are from 2026-11-14, before and after
the changes described under
[Calls](architecture.md#internal-page-services), on AC power with other
apps open (three runs after; where they differ by more than noise, the
range). Main-thread time and allocations
are the app's main thread, which is also Chromium's UI thread, so they
include Chromium's own work there: an autocomplete query's 2 250
allocations are nearly all its controller's.

| Call (warm host) | Before: p50 / p95 | After: p50 / p95 | Main-thread allocations, before → after |
|---|---|---|---|
| Evaluating `1` in a host (the floor) | 0.13 / 0.16 ms | 0.13 / 0.16 ms | 33 → 33 |
| An empty service call | 0.27 / 0.32 ms | 0.31 / 0.37 ms | 90 → 82 |
| Autocomplete, complete result | 2.8 / 4.9 ms | 2.6–3.3 / 4.5–7.2 ms | 2 365 → 2 249 |
| Autocomplete, first result (streamed) | – | 1.8 / 3.2 ms | |
| History search, 20 entries | 1.07 / 2.53 ms | 0.78 / 1.91 ms | 956 → 883 |
| Favicon | 5.6 / 9.5 ms | 0.50 / 0.67 ms | 356 → 123 |
| 50 favicons, one call | – | 5.5 ms (0.11 ms each) | |
| Bookmark tree (40 nodes), host | 0.72 / 1.22 ms | 0.53 / 0.68 ms | 201 → 100 |
| Bookmark add and remove (two calls) | 1.10 / 1.73 ms | 1.16 / 1.66 ms | 210 → 186 a call |
| A change through the API → `changes` | 3.9 / 35.6 ms | 2.7 / 11.5 ms | |
| 5 000 history entries (synthetic, history host) | 152 / 172 ms; main thread 52 ms | 31 / 39 ms; main thread 3.4 ms | 205 000 → 20 100 |
| Bookmark tree of 10 000, host | 511 / 3 512 ms; main thread 122 ms | 182 / 321 ms; main thread 31 ms | 331 000 → 20 200 |
| Bookmark tree of 10 000, `Bookmarks` file | 36 ms, on the main thread | 0.10 ms until Chromium saves again; then 27 ms, off the main thread | 90 200 → 126 |

Where the large results' time went, per call:

| 5 000 history entries | Before | After |
|---|---|---|
| Building the records and encoding them in the renderer | 1.6 ms building; encoding is the next row's | 19 ms, both |
| Value → wire through the V8 C API (`V8Wire`), and IPC | 98 ms | 8 ms (the `ArrayBuffer` copied once) |
| Decoding in Swift | 45 ms (wire → `CefJSON` → JSON text → `JSONDecoder`), main thread | 6.8 ms, wire → records, off the main thread |

The encoder first wrote every string with `TextEncoder.encodeInto`;
copying short ASCII strings, most keys and values, unit by unit instead
took the renderer's time from 48 to 19 ms for the 5 000 entries and from
254 to 134 ms for the 10 000 bookmarks.

Under load:

| Load | Before | After |
|---|---|---|
| 200 queries 20 ms apart, each cancelling the one before | cancelled queries resumed about 5 ms after their cancel; main thread busy 20% | 0.10–0.25 ms (p50, under 0.4 ms p95); 10–20% |
| The same through `results(following:)` | – | a first result for each text 1.7–4.4 ms after it (p50), complete for the last text 117–154 ms after it; nothing from superseded texts |
| 1 000 concurrent calls across the hosts | 730 ms; favicons p50 484 ms | 194–209 ms; favicons 202 ms |
| 10 000 bookmark adds, 32 in flight | 5.1 s; 9 550 change events delivered | 2.9 s; about 600 |
| 10 000 calls, then the host's JavaScript heap | 36.2 → 37.7 MB | 22.6 → 13.3 MB |
| Pending operations and the census after each load | 0, clean | 0, clean |

A page busy in another browser changes none of these: it has a renderer of
its own.

What changed: functions compiled once per host document and invoked by
handle (messages for an autocomplete query went from 2.4 KB of script to
90 bytes, and the host's heap no longer holds a compiled script per call);
results wire-encoded in the host by JavaScript and decoded in place, off
the main actor from 64 KB; favicons as RGBA pixels instead of a canvas
re-encoded to PNG, base64 and decoded again, and many in one call;
cancellation that completes the waiter synchronously and aborts the call
in the host; progress and events one in flight, newest wins; the
`Bookmarks` file parsed off the main actor and cached until Chromium saves
it again.

Measured and left alone:

- An empty call costs 0.17 ms more than the evaluation floor: the
  deadline's operation task and timer (two main-actor turns) and the
  runtime's bookkeeping. A second deadline mechanism for calls on a live
  host would save part of it, under 10% of any real call.
- Invoking by handle saved less than expected on its own (0.26 → 0.21 ms
  of IPC and compilation on the empty call): V8 compiles a function body
  lazily, so a large `setup` cost little per call. It stays for the
  smaller messages and the steady heap.
- Arguments stay a JSON literal in the one-line script: 40 to 150 bytes,
  encoded in 5 to 30 µs.
- A long-lived channel per module (a Mojo pipe of the host's own, or a
  persistent wire stream) would still reach the browser process through
  CEF process messages, one created per send; CEF has no other channel
  from a renderer, so there is nothing to keep open.
- `chrome.bookmarks.getTree()` and the encoding take 130 ms for 10 000
  bookmarks, most of it Chromium's extension bindings building the tree
  as JavaScript objects. `children(of:)` reads one folder at a time, and
  the `Bookmarks` file serves trees while the host is closed.
- Chromium's autocomplete runs on its UI thread, the app's main thread.
  Debouncing would spare it work, but how long to wait is an app's call;
  the latest-wins API stops every superseded query instead.

### Routes below the WebUI pages

- **Symbols.** The framework exports 2 548 symbols: the 242 functions of
  CEF's C API, V8's debugging helpers, Rust and Crubit thunks, and app-mode
  entry points. Nothing of `HistoryService`, `BookmarkModel`,
  `FaviconService`, `TopSites` or `AutocompleteController` is exported, so
  there is nothing to reach with `dlsym`; the Objective-C runtime has
  Chromium's AppKit views, not its stores.
- **CEF's C API.** `cef_request_context_t` and the preference manager
  cover preferences and content settings. `get_navigation_entries` visits
  one page's back-forward list, not the profile's history.
  `download_image` could fetch `chrome://favicon2` icons from a service
  host's page without the canvas, but each image is its own renderer
  round trip (Chromium's image downloader runs in the renderer) with no
  batching, and the generic icon would have to be recognized in Swift.
  With the floor of a round trip at 0.13 ms against 0.50 ms for one icon
  and 0.11 ms each for a list now, it would not be clearly better.
- **Files.** `Bookmarks` is JSON Chromium replaces atomically, so reading
  it is sound and stays the fast path. History and favicons are SQLite
  databases Chromium holds with exclusive locking; a copy of one is
  consistent only between Chromium's transactions, which nothing outside
  Chromium can tell, so a read-only snapshot is not sound either.

### Settings services, measured

The settings services added on 2026-11-29 (`captureDevices`,
`protocolHandlers`, `autofill`, `chromiumSettings`, `CefTabLifecycle`), on
warm hosts: p50 / p95 of 20 calls, three runs of
`SELFTEST_TIMINGS=1 SELFTEST_ONLY=chromiumSettings` (CEF 158.0.6, M2,
macOS 27.2.1, AC power, other builds running). The settings host's first
call, which starts it, is in
[the guide's table](guide.md#zoom-levels-search-engines-browsing-data-and-passwords).

| Call | p50 | p95 |
|---|---|---|
| `captureDevices.list(.camera)` (two cameras) | 0.45–0.88 ms | 0.60–0.99 ms |
| `captureDevices.list(.microphone)` | 0.38–0.82 ms | 0.41–0.91 ms |
| `protocolHandlers.list()` | 0.51–1.13 ms | 0.66–1.30 ms |
| `autofill.addresses()` | 0.32–0.69 ms | 0.40–0.82 ms |
| `autofill.paymentCards()` | 0.34–0.69 ms | 0.43–0.83 ms |
| `chromiumSettings.fonts()` (196 families) | 46.8–47.4 ms | 48.4–52.9 ms |
| `chromiumSettings.languages()` (183) | 5.3 ms | 5.9–6.0 ms |
| `CefTabLifecycle.tabs()` (`chrome://discards`' host) | 0.93–1.43 ms | 2.35–2.81 ms |

`fonts()` is Chromium enumerating the installed fonts on every call
(`fetchFontsData`); nothing in the host caches them, and a browser's font
menu asks once. The first `captureDevices.list(_:)` of a host answers
after Chromium has enumerated the devices: the handler first reports
empty lists, then the devices, and the call waits up to a second for the
second report when the first is empty.

## Portable input events, measured

CEF's API version 15800 sends input to web content directly
(`send_mouse_event`, `send_keyboard_event`, `send_wheel_event`,
`send_gesture_event`). Measured on 2026-11-29 (CEF 158.0.6, M2, macOS
27.2.1, three runs of `SELFTEST_TIMINGS=1 SELFTEST_ONLY=input`), from
sending the first event in Swift to the page's event, on the wall clock
both processes share:

| Page | 6 key presses (17 events) → last `input` event | A wheel event → first `scroll` event |
|---|---|---|
| Windowed | 1.0–1.7 ms | 2.1–22.8 ms |
| Chrome style | 1.0–1.3 ms | 9.9–23.7 ms |
| Offscreen | 1.0–1.3 ms | 7.4–18.2 ms |

Key events are delivered without waiting for a frame; a scroll waits for
the compositor's next frame, which is most of the spread. Events sent
before a page has drawn its first frames are dropped: the first SelfTest
run, which clicked right after the load finished, saw the click lost in
windowed and offscreen pages and kept in a Chrome-style one, so the
checks wait for two animation frames first. A wheel's scroll animates on
the compositor and can outlive a page's own `scrollTo`: on CI's virtual
Mac it moved the page down again after `scrollY` read 0, and a tap sent
then landed beside its target, so the tap check waits for `scrollend` and
ten frames at the top.

## Extensions: Chromium's own, through `chrome://extensions`

Measured with SelfTest's survey (`SELFTEST_ONLY=extensions
SELFTEST_EXTENSIONS_DUMP=1`, `=2` for Chrome's windows, `=3` for a
`CefWindow` with Chrome's toolbar, `SELFTEST_EXTENSIONS_STORE=<id>` for the
store) on CEF 156.0.28.

- **CEF's C API has none.** `cef_extension_t` and the extension handler went
  with the Alloy runtime's extension system; CEF 156's headers keep only
  `cef_browser_t::get_identifier` ("also used as the tabId for extension
  APIs", which in Chrome style it is not: tab ids are Chromium's session
  ids), the `IDC_*EXTENSIONS*` commands and `CEF_TASK_TYPE_EXTENSION`.
  Chrome style runs Chrome's whole extension system, so the route is the
  one Chrome's own `chrome://extensions` uses: `chrome.developerPrivate`
  and `chrome.management`, which Chromium grants that host. Nothing is
  read from pages, and nothing is injected into extensions.
- **Rejected:** the DevTools `Extensions` domain (`loadUnpacked`,
  `uninstall`, `triggerAction`) answers "Method not allowed": it needs
  `--remote-debugging-pipe` and `--enable-unsafe-extension-debugging`,
  which an app should not ship. Policies (`ExtensionInstallForcelist`,
  `ExtensionSettings`) set as recommended values (`defaults write`, what an
  app can write) show in `chrome://policy` as errors: Chromium accepts
  them only as mandatory, from an administrator. `"was_installed_by_default"`
  in an external extension's file does not keep Chromium from installing
  it disabled. `fetch` of `chrome://extension-icon` from the host is
  refused by its CSP; `developerPrivate` gives icons as `data:` URLs anyway.
- **What runs where.** Content scripts, `declarativeNetRequest` and
  `webRequest` apply in every page of the profile, Alloy-style views
  included; extension pages, popups and Chrome's extension UI need Chrome
  style. CEF makes each `CefWindow` its own Chromium `Browser` of type
  `popup` with one tab (`chrome.windows.getAll()` → `"popup"`), so
  `tabs.group`/`tabs.move` refuse its tabs ("Tabs can only be moved to and
  from normal windows") and `chrome.action.openPopup()` answers "Browser
  window has no toolbar", with or without Chrome's toolbar view; Chrome's
  extensions menu opens in such a window but its actions' popups do not.
  `openChromeWindow` windows are `normal`: there tabs, groups and popups
  are Chrome's. `tabs.create` and `windows.create` from a `CefWindow`'s
  extension page, and `runtime.openOptionsPage()`, open a Chrome window,
  which reaches `onChromeTab`.
- **Per-tab action state** (badge text and colour, title, icon an extension
  sets) lives in the browser process for Chromium's toolbar; no WebUI, Mojo
  interface or C API reads it, and asking the extension
  (`chrome.action.getBadgeText`) would mean running code in the extension's
  service worker through DevTools. `CefExtension.Action` is therefore the
  manifest's declared action.
- **The Web Store** works: its page has `chrome.webstorePrivate`, Add to
  Chrome shows Chromium's `ExtensionInstallDialogView` (a top-level widget
  window, not a child of the `CefWindow`), and accepting it installs. The
  banner "Switch to Chrome to install extensions" follows the brand in
  `navigator.userAgentData` (`Chromium`); no user-agent change is needed,
  so none is made.
- **Installing by identifier.** The external extensions directory is the
  one route that installs from the store without the user: Chromium
  downloads from `external_update_url` at start-up (about a minute in
  SelfTest), and installs an `external_crx` with no download. Both arrive
  disabled until accepted; enabling them once is the app's acceptance.
  An `--load-extension` directory loads in CEF 156 (Chrome's branded builds
  refuse the switch since Chrome 137), with no developer-mode warning in
  SelfTest's windows, in every profile.
- **Incognito.** Opening `chrome://extensions` in a `CefProfile.incognito()`
  ends the browser process, as `chrome://history` does, so the service
  host is the default profile's. An extension allowed in incognito did not
  run its content script in CEF's in-memory profile.
- **Uninstalling** confirms through Chromium's own bubble, whatever
  `showConfirmDialog` says, and wants a user activation; the library gives
  the host page one and accepts the bubble (see architecture.md). Not
  verified: that Chromium uninstalls an external extension whose file
  CefKit removed.

## Tab discarding: the capability, not a policy

CefKit discards a page only when asked (`CefPage.discard()`) and
restores it when it is shown or used. An earlier design also had a
runtime-wide `discardPolicy` with a timer, memory-pressure handling and a
per-browser exemption; how long a tab may stay hidden, what counts as
memory pressure and which tabs are exempt are product decisions, so they
moved to the Browser example (`Features/TabDiscarding`), built from
`lifecycle`, `lifecycleChangedAt`, `discard()` and Dispatch's memory
pressure source.

### Audio and form input for Alloy pages

Chromium's tab rules on `chrome://discards` were taken to cover only
Chrome-style tabs, so the first version read a `CefWebView` page's
main frame by script (`<audio>`/`<video>` playing, `<input>`/`<textarea>`
edited). That missed other frames, Web Audio and `contenteditable`, and
read the page; it was removed, and for a while Alloy pages reported
neither blocker. Page scraping is a last resort, so the native routes
were tried first, each against the official CEF 156.0.28 (Chromium
156.0.8078.88) with SelfTest probes:

- **Performance-manager graph: used, for both facts.** Chromium's
  performance manager (`components/performance_manager`) has a `PageNode`
  for every `WebContents`, and the probe found CEF's Alloy-style ones
  among them (`PageNodeImpl` type `kTab`). A page node carries what
  `DiscardEligibilityPolicy` decides with: `IsAudible()` (from
  `WebContentsObserver::OnAudioStateChanged`, the `AudioStreamMonitor`),
  the time it last changed, and `HadFormInteraction()` and
  `HadUserEdits()`, aggregated over frames from what Blink reports through
  `DocumentCoordinationUnit`. `chrome://discards` exposes the graph as
  `discards.mojom.GraphDump` (`DiscardsGraphDumpImpl`):
  `SubscribeToChanges(GraphChangeStream)` streams `FrameCreated`,
  `PageCreated`, the `…Changed` events and `NodeDeleted`, each with JSON
  from the node data describers (`PageNodeImplDescriber`,
  `FrameNodeImplDescriber`), and `RequestNodeDescriptions(ids)` describes
  nodes as they are now. A `FrameNodeImpl` description has `frame_token`,
  the second half of CEF's frame identifier, whose first half is the
  render process id in hexadecimal (`"6-7BDA0EC0…"` and
  `"7BDA0EC0…"`), so a page's document is found exactly from its main
  frame. In the probe an audio element, Web Audio and a page muted with
  `set_audio_muted` were all `is_audible: true` (muting the page does not
  make the page silent, as in Chrome); a playing `<video muted>`, and a page
  whose `play()` was refused for want of a gesture, `false`; a page paused
  a second earlier `false`, with `audible_change_time: "0 hr, 0 min, 1 sec"`;
  a text field typed into with `Input.insertText` had both
  `had_form_interaction` and `had_user_edits`. A description request took
  0.3 to 2 ms in the host's renderer. `CefPageGraph` reads it.
- **`chrome://discards` tab list: works, not used.** `GetTabDiscardsInfo`
  lists Alloy pages too, contrary to what the first version assumed, with
  "Tab is playing audio", "Tab has recently played audio", "Tab has form
  interactions" and "The user has edited the tab's content" where they
  apply. Its entries carry only address, title and a per-call `id`, so two
  views on one page could not be told apart; the graph's frame token tells
  them apart, so the tab list stays for Chrome-style tabs, where its `id`
  is what `DiscardById` takes.
- **`chrome://media-internals`, `chrome://process-internals`: not
  suitable,** and not probed further once the graph worked. Media
  internals reports players and audio streams per render frame through
  WebUI messages (`chrome.send`) rather than Mojo, identifies them only by
  process and frame routing ids, and has nothing on forms. Process internals
  (`process_internals.mojom`) describes frame trees and site isolation;
  the probe could not import its bindings from `strings.m.js` and it was
  not pursued, since it has neither fact.
- **CEF C API and AppKit: no signal.** `cef_browser_host_t` has
  `set_audio_muted`/`is_audio_muted` (the mute switch, not whether sound
  plays); `cef_display_handler_t::on_media_access_change` is capture,
  which `.capturingMedia` already uses; `cef_audio_handler_t` reports
  streams only by taking the audio output over, which a check must not
  do. Nothing in `cef_frame_t`, `cef_browser_t` or the context menu
  parameters reports form state. Chromium's `NSView` does not use
  `NSUndoManager` for web editing (`undoManager.canUndo` stayed `false`
  after typing) and leaves `NSWindow.isDocumentEdited` unset. The
  offscreen accessibility tree has field values but not whether the user
  changed them, and nothing on audio; reading it would be reading the
  page.
- **DevTools Protocol: partial.** `Media.playerPropertiesChanged` reports
  media element players (codec, tracks, frame URL) when `Media.enable`
  precedes playback, but no audible state, nothing for Web Audio (the
  `WebAudio` domain gives a context's state, not its output) and it needs
  a session from page load on. No domain reports form interaction
  without reading the DOM.
- **`CefRenderer`: no route.** CEF's renderer API reaches V8 contexts
  and process messages, not Blink's media or editing state; what it could
  learn it would learn by running in the page, the scraping this avoids.
- **Script scan: not needed.** It stays the last resort should a CEF
  update remove `GraphDump`; until then such a change reports `.unknown`.

The graph is Chromium-private: its JSON is unversioned, and
`chrome://discards` could drop the interface. A missing node or field,
or an unreadable time, is `.unknown(reason)`, never a page safe to
discard, and SelfTest's `discard blockers (view)` checks (a quiet page
reports nothing, an audible one exactly `.playingAudio`) fail on the
first CEF update that changes it. The cost is the `chrome://discards`
host's renderer, shared with tab discarding, while checks are made, the
graph's change stream into it meanwhile, and about a millisecond per
check (0.2 to 1.5 s for the first, which starts the host); the host closes after
the usual idle timeout.

### `beforeunload` stays with the DevTools Protocol

The page graph describes `has_nonempty_beforeunload`, on each frame
node's `document` and on the page node, which looked like a way to drop
the DevTools Protocol from `discardBlockers()`. A SelfTest probe against
CEF 156.0.28 read it for both runtime styles (`CefWebView` and
`CefWindow`) through every case that matters: a listener added after
load and removed again, `window.onbeforeunload` set and cleared, two
listeners with one removed, a listener in a same-site `iframe` and in a
cross-site one (out of process), at load and added after it. The field
was `false` every time, on every frame and on the page, while the
DevTools Protocol saw each listener. Chromium's source fits:
`FrameNodeImpl::SetHasNonEmptyBeforeUnload` is only the receiving end of
`DocumentCoordinationUnit`, and Blink's `DocumentResourceCoordinator`
has the sender, but `LocalDOMWindow`, `LocalFrame` and `Document` do not
call it; `LocalDOMWindow` reports `beforeunload` listeners only as a
sudden-termination disabler to its `RenderFrameHost`, which neither the
graph nor CEF's API exposes.
The CEF C API has nothing either (`try_close_browser` runs the handlers
rather than reporting them), nor has AppKit.

So the blocker stays with the DevTools Protocol, for both styles. The
probe found the old check incomplete: it asked only the main frame's
window, and Chromium runs `beforeunload` in every frame, so a listener
in an `iframe` went unseen. `getEventListeners` reports only listeners of
the context its object belongs to (`InspectorDOMDebuggerAgent`), so a
subframe's window has to be obtained in that frame's main world: from
`Page.getFrameTree`, `DOM.getFrameOwner`, `DOM.describeNode` (the owner's
`contentDocument`), `DOM.resolveNode` and `Runtime.callFunctionOn`
(`defaultView`). The DevTools frame id is the frame's DevTools token,
not CEF's frame token, so CEF's frame list cannot be used for this. A
cross-site frame is not in the main session's frame tree:
`Target.getTargets` lists it as an `iframe` target with a `parentId`,
and `Target.attachToTarget` with `flatten` gives a session in which the
same steps work. CEF delivers that session's messages to
`on_dev_tools_message` but not to its typed callbacks (a reply never
arrived until `CefDevTools` parsed them there), so `CefDevTools` takes
messages with a top-level `sessionId` there, and drops their events so
that listeners never mistake them for the page's own. A check took
2 to 14 ms measured, subframes included; it enables no domain.

The page node's `PageLiveStateDecorator` data was also read, for
blockers Alloy pages do not report. It has `IsConnectedToUSBDevice`,
`…BluetoothDevice`, `…HidDevice`, `…SerialPort`, `IsCapturingVideo`,
`…Audio`, `…Window`, `…Display`, `IsBeingMirrored`, `IsAutoDiscardable`,
`IsPinnedTab` and `IsDevToolsOpen` (`true` in the probe, whose DevTools
check had attached a session). None was added:
capture is `.capturingMedia` already, from `on_media_access_change`, for
both styles; mirroring is casting, which CEF does not have; pinning and
auto-discardability are Chrome tab-strip state an Alloy page does not
have, and its exemptions are the app's policy; and the device flags
could not be checked without a device and a chooser the user answers, so
they are not known to be exact for Alloy pages. Picture in picture is
not in the graph's descriptions at all.

## Passkeys: a module on an attachment, not a CefKit option

App-answered passkeys used to be `CefPage.Configuration.passkeys`, with
passkey members on `CefPageDelegate` and a passkey case in CefKit's
popup handling. They do not need CefKit's internals beyond a DevTools
session that is in place before the first document, so they moved to the
optional `CefPasskeys` module, built on `CefPageAttachment`. What made
passkeys special in CefKit, holding the first document and refusing to
let Chromium create native popups, became one general property an
attachment declares (`preparesBeforeFirstDocument`): any attachment that
must see every document from its first script needs both. A page with
no such attachment keeps native popups and starts on its page at once.

## Chromium's own features: a module, not CefKit

Bookmarks, history and autocomplete, and the presentation of Chromium's
bubbles, find bar and status bubble, used to be CefKit API. They drive
interfaces Chromium keeps private: the Mojo handlers and extension APIs of
its WebUI pages, the format of its `Bookmarks` file, the classes of its
AppKit windows and the view names its accessibility reports. Each CEF
update can break them, and a browser product needs them where an app that
embeds pages does not, so they moved to the optional `CefChromium` module,
bound to the pinned CEF. What CefKit had to keep is general: the service
host engine, which native tab discarding needs too, per-window module
state, a Chrome-command interceptor, and an overlay slot over the page.
Without the module, Chromium shows its interface as it draws it.

### What Chromium shows over a Chrome-style window

SelfTest's surface inventory (`SELFTEST_ONLY=nativeUI
SELFTEST_SURFACE_DUMP=<folder>`) triggers about seventy pieces of
Chromium's interface in a `CefWindow`, with and without Chrome's toolbar,
and records each window that appears (class, size, parent, title, Views
classes, kind) and each delegate call CefKit makes instead. On CEF 156:

- **Attached to the window, as Views widgets** (what CefChromium follows):
  find bar, status bubble, zoom bubble, QR code, downloads bubble and its
  start animation, fullscreen notice (also for keyboard lock), HTTP
  sign-in (with `authenticationPrompt = .chromium`), autofill
  suggestions, USB and serial choosers, the payment sheet, print preview,
  and, with Chrome's toolbar, the tab group editor. Before this change
  the last six were `.other` with a title or a class name, or `.other("")`;
  they now have kinds (`.autofillSuggestions`, `.deviceChooser`,
  `.paymentRequest`, `.printPreview`), and what is still unknown (the
  download animation, the tab group editor) stays `.other`, observable and
  hideable.
- **Answered by the delegate, so never Chromium's UI**: every permission
  request (camera and microphone with fake devices, location,
  notifications, clipboard, MIDI, window management, protocol handlers,
  multiple downloads, screen capture), JavaScript dialogs, `beforeunload`,
  file choosers, downloads' destinations, context menus. There is no
  permission prompt or quiet chip to hide: the delegate path is the only
  one.
- **Windows of their own**, not attached: picture in picture, the task
  manager, DevTools, the colour panel (a `RenderWidgetPopupWindow`),
  `<select>` menus (native menus), macOS's share menu; and Chromium's own
  browser windows for `chrome://` pages it opens (downloads, extensions,
  settings).
- **Nothing at all**: send tab to self, the bookmark, translate, page
  info and save-password bubbles (with or without the toolbar), the app
  and avatar menus and the omnibox popup through commands, storage access,
  a popup blocked without a gesture (not even the delegate hears of it),
  an external protocol without a handler, the date picker, the crash page
  (a page).
- **Ends the browser process**: `IDC_MANAGE_PASSWORDS_FOR_PAGE`, with or
  without the toolbar; CefKit now refuses it.

Bluetooth, HID, screen-capture pickers after a grant, passkey sheets and
Cast were not triggered: each would reach a macOS prompt (Bluetooth,
Input Monitoring, Screen Recording, Touch ID, Local Network). The full
table is the probe's `inventory.md`.

Replacement is offered only where the app can get the surface's content
and act on it through CefKit (`Kind.capabilities`, the guide's table), not
uniformly: CEF has no API for translation, saved passwords, autofill,
device choosers, payments or print preview, so those kinds can be
observed, hidden and dismissed but not replaced.

### Chrome style and a dark page's canvas

A `color-scheme: dark` page without a background of its own shows the
page's `backgroundColor` in Chrome style, where Alloy shows Blink's dark
canvas. Blink paints that canvas only when the frame's base background is
opaque; Chrome style leaves it transparent (the page's own frame reads
transparent) and paints `kColorWebContentsBackground` behind it, which
CefKit sets to `backgroundColor`. The CEF C API has nothing that sets the
base background of a Chrome-style page: `cef_browser_settings_t`'s
`background_color` does not reach it, `cef_view_t.set_background_color`
colours the view, and the theme colour is what shows through. The DevTools
protocol's `Emulation.setDefaultBackgroundColorOverride` sets it, which
should let Blink paint the dark canvas, but it would keep a DevTools
session on every Chrome-style page, which pages can notice
([guide](guide.md#features-that-use-the-devtools-protocol)); it was not
adopted or tried. SelfTest keeps its two limitation skips.

## Tabs: Chromium's tab strip under the app's own

A tabbed browser on CefSwift wants its own tab interface over Chromium's
own tab model, so that `chrome.tabs`, `chrome.tabGroups`, recently closed
tabs and moving tabs between windows behave as in Chrome. Five ways to
host many tabs in one window were tried on CEF 156 (SelfTest's
`tabHosting` group, and the exploratory probe
`CEFSWIFT_SELFTEST_PROBE=chromeTabStrip`):

| Hosting | What Chromium sees | Result |
|---|---|---|
| (a) Several Chrome-style `cef_browser_view_t` in one `cef_window_t` | — | CEF refuses: `CefBrowserViewImpl::AddedToWidget` logs "Cannot add multiple Chrome style BrowserViews" and never creates the second page; the first keeps working. Chromium's `BrowserWidget` holds one `BrowserView`. |
| (b) One `CefWindow` per tab, attached as borderless child windows over the page area of one app window | One popup window of one tab per app tab | Works as AppKit (frame tracking, full screen, minimizing, the page taking the keyboard while the app window stays main, with an override of Chromium's `canBecomeMainWindow`), but Chromium's model is N one-tab windows: no indices, no groups. Built, measured and removed. |
| (c) Native window tabbing with the system tab bar hidden | As (b) | macOS keeps the tab bar of a group of two or more tabs shown; `toggleTabBar(_:)` does nothing. No custom rail can replace it. |
| (d) Alloy-style views in an ordinary `NSWindow` | Not tabs at all | `chrome.tabs` does not list Alloy pages; no `chrome://` pages, extensions UI or history recording. |
| (e) The window Chrome draws (`openChromeWindow`) | A normal window with a real `TabStripModel` | Real tabs, pinning, groups, moves between windows. Chrome draws its own tab strip and toolbar. |

Every Chrome-style `CefWindow` is its own Chromium `Browser` with one tab
(`canExecute(.selectNextTab)` stays false even while macOS shows two of
them as one tab group; CEF's `ChromeBrowserHostImpl` says views-hosted
pages hold a single tab), and `chrome.windows` reports it as a
`popup`, so `chrome.tabs.group` and `move` refuse its tabs. Only (e) makes
the app's tabs Chromium's.

In a window Chrome draws, measured:

- `chrome.tabs.create({windowId})` adds tabs to it; each reaches the app
  as a `CefPage` (`onPageCreated`).
- From the `chrome://bookmarks` WebUI, which Chromium grants `chrome.tabs`
  and `chrome.windows` (not `chrome.tabGroups`): `update` (active,
  pinned), `move` (within and between windows), `group` (with
  `createProperties.windowId`: the default target is the caller's window,
  a popup), `ungroup`, `duplicate` and `windows.create({tabId})` work. A
  move between windows keeps the `CefPage`, its identifier and its
  page.
- `chrome.tabs.remove` and `update({muted})` from that page ended the
  browser process (status 70, nothing logged); `CefTabs` closes tabs
  through CEF instead and leaves muting to `CefPage.isAudioMuted`.
- `chrome://tab-strip-internals` loads, and `tab_strip_internals.mojom`'s
  `GetTabStripData()` returns every window's tree: pinned and unpinned
  collections, groups with their title, colour and collapsed state, tabs
  with title, address, activity and alert states, and `OnTabStripUpdated`
  on changes; its window identifiers are `chrome.windows`'. It reports
  neither a new window nor a group renamed or recoloured (an extension's
  `chrome.tabGroups.update`) by itself.
- `chrome://tab-strip.top-chrome` (the WebUI tab strip) is not built on
  macOS; `chrome://tab-search.top-chrome` loads, and its bundle
  (`tab_search.js`) exports `TabSearchApiProxyImpl`, whose
  `getProfileData()` lists windows (without identifiers), tabs, groups and
  recently closed tabs and groups, with `tabsChanged`, `tabUpdated` and
  `tabsRemoved` events and `openRecentlyClosedEntry`;
  `tabs_api.mojom.TabStripService` is bound only to the experimental WebUI
  browser window.
- Chrome's tab strip and toolbar take the top of the window (121 of 1006
  points in the probe; the page is the `WebContentsViewCocoa`). Chromium's
  `BridgedContentView` answers every hit test inside itself, so a view
  added to it gets no clicks; a view added to the window's frame view
  above the content view does, and the window buttons still work. An app
  can cover Chrome's strip and toolbar with its own this way.

CefChromium's `CefChromeWindow`, `CefTab`, `CefTabGroup` and `CefTabs`
are the result. Measured further (SelfTest `tabs`, and the
`extensions` probe's "tab strip and extensions" checks):

- **No way to have Chromium leave the strip and toolbar out.** A normal
  window always has both; popup and app windows have neither but are not
  tabbed. Chrome's vertical tabs (`vertical_tabs.enabled`, width
  `vertical_tabs.uncollapsed_width`) move the strip to the side and leave
  a toolbar of 46 points at the top. So the app's views cover them, at
  Chromium's height (87 points with tabs at the top).
- **Covered controls out of the way.** The accessibility tree loses them
  when `AXPlatformNodeCocoa`'s children leave out elements wholly under
  the cover (checked: no `AXTabGroup` or `AXToolbar` of Chromium's in the
  window's tree, the app's top bar in it). Keyboard focus Chromium moves
  to them (`IDC_FOCUS_LOCATION`, Tab past the page) does not change
  AppKit's first responder when it is already Chromium's content view, so
  CefChromium also looks at Chromium's focused accessibility element after
  each window update and moves focus to the app's views.
- **Matching tabs with pages exactly.** Neither `chrome.tabs` ids nor
  `TabHandle`s are visible to CEF, and CEF's page identifier is not the
  tab id. DevTools' `Target.getTargetInfo` gives a target id no tab API
  shows; `Browser.getWindowForTarget` gives the window, but needs a DevTools
  session on every tab. What is exact: a page's view is in its tab's
  window (`nativeView.window`, background tabs' views included, hidden),
  shown only for the active tab; and `chrome.tabs` reports `mutedInfo` for
  every tab, which CEF sets (`set_audio_muted`). So: the active tab is the
  page shown in the window, a background tab the one page in the
  window with its address, and among background tabs of one address a
  page is muted for a moment to see which tab reports it. Matches are
  kept by `chrome.tabs` id, which survives moves between windows (the
  `CefPage` does too).
- **One listener crashes Chromium: `chrome.windows.onFocusChanged`.**
  Each `chrome.tabs` and `chrome.windows` event was listened to alone on
  the `chrome://bookmarks` host, then an incognito window opened and an
  extension was disabled and enabled (`tabResearch` probe,
  `listener=<name>`): `chrome.tabs`' `onUpdated`, `onCreated`,
  `onRemoved`, `onMoved`, `onActivated`, `onAttached` and
  `chrome.windows`' `onCreated` and `onRemoved` all survived; with
  `onFocusChanged`, Chromium ended with `SIGTRAP` as the incognito window
  opened.
- **Following without polling, and without a host at idle.** CEF and
  AppKit already report most of what a tab strip shows: a page created
  (a new tab or window) or closed (`CefRuntime.pages`), each page's
  title, address, icon and loading (`CefPage`), the page a window shows
  (the shown `WebContentsViewCocoa` changes: the active tab), every Chrome
  command (`on_chrome_command`, Chrome's shortcuts included). `CefTabs`
  applies a closed tab and a new active tab at once, reads
  `chrome.windows.getAll({populate: true})` only after a new page, a
  window or tab command (`IDC_*` 34000–34999) or a change the app makes,
  and the internal page only for groups' names and colours and what
  Chromium can reopen. Each host closes 3 s after its last call (a
  per-call idle time in `CefServiceHosts`). Not reported by CEF: sound
  starting or stopping (an `NSWindow` title carries no alert state on
  macOS) and an extension's moves, pinning and grouping; with
  `observesChromiumEvents` the bookmarks host stays open listening to
  every event above but `onFocusChanged`. `chrome://tab-strip-internals`
  could not serve both: its renderer can reach `chrome.tabs` no more than
  the bookmarks renderer can bind its Mojo interface (WebUI hosts bind by
  host), and `chrome://tab-search.top-chrome` has no window identifiers.
- **What a window Chrome draws cost, and why.** The Browser example on
  `CefChromeWindow` measured 10 processes and 410 MiB (relaunch, median
  of three, alternating with the new build on one Mac), against 8 and
  215 MiB now. The two hosts were two renderers (about 45 MiB). The rest
  was Chrome's WebUI omnibox popup (`chrome://omnibox-popup.top-chrome`,
  "Tool: Omnibox" in the task manager): preloaded with every window in a
  renderer of its own (about 50 MiB) and drawn off screen, 120 MB of
  IOSurfaces in the GPU process (`footprint -p`: 127 IOSurfaces against 16
  without it), under a covered omnibox no one types in. The Browser turns
  `WebUIOmniboxPopup`, `WebUIOmniboxAimPopup` and `WebUIOmniboxFullPopup`
  off; Chromium falls back to its views popup. Disabling
  `PreloadTopChromeWebUI` did not remove it. What a window Chrome draws
  still costs, measured in one process: about 12 MB more in the GPU
  process than a `CefWindow` of the same size (35 against 23 MiB), for
  Chrome's frame, tab strip and toolbar, which are views without an
  `NSView` each, so nothing outside Chromium can hide them.
- **Group names and colours** change through Chrome's own group editor:
  the header's `AXShowMenu` opens it, kept transparent, the name is typed
  through its `NSTextInputClient` and a colour pressed through
  accessibility. **Collapsing** has no route: the header offers no
  `AXPress` or expanded state, the editor no collapse item, and neither a
  click sent through the window at the header (with the cover set aside)
  nor a Space key collapsed it, with the window key. `setCollapsed` throws
  `.unsupported`; the Browser example collapses groups in its own rail.
- **Tabs the app opens keep its configuration.** Chromium adds tabs to its
  windows only itself (`chrome.tabs.create`, its commands), with CefKit's
  default client and configuration. `CefChromeWindow.openTab` creates the
  page with the app's configuration in a window of its own, kept off
  screen and transparent, then `chrome.tabs.move`s its tab in: the page,
  its bridges and user scripts come along.
- **Surfaces in these windows.** Chromium attaches its bubbles to a
  window it draws as it does to a `CefWindow` (child windows of
  `BrowserNativeWidgetWindow`), so the same controller follows both;
  CefChromium overrides that class's `addChildWindow:ordered:` and
  `removeChildWindow:` as it does `CefNSWindow`'s. Commands come through
  CEF's command handler for every tab's page. Tab search is a
  `WebUIBubbleDialogView`, recognized by its page's host when its
  accessibility tree has it and otherwise by the command that opened it;
  the group editor is `TabGroupEditorBubbleView`. "Sharing this tab" is an
  infobar inside the window's views, not a surface.
- **Reopening and the previous session.** CEF runs no session restore:
  after a clean quit and after a kill, with `session.restore_on_startup`
  at 1 or at its default, the second launch opened nothing, Chromium's tab
  restore service listed nothing from a killed run, and no "Restore
  pages?" bubble appeared (`tabResearch` probe, `session1`/`session2`,
  `crash1`/`crash2`). The tab restore service is saved and read at the
  next launch: a window closed with `IDC_CLOSE_WINDOW` is one entry with
  its tabs and their history; a tab closed through CEF, as CefKit's quit
  closes every page, is a loose tab. `tab_search.mojom`'s
  `OpenRecentlyClosedEntry` reopens a given entry into the window of the
  page that asks (a CefWindow's is a popup, where a tab cannot stay), so
  CefChromium asks from a page in a Chrome window kept off screen and
  moves a reopened tab to where it was; only `IDC_RESTORE_TAB` puts the
  newest entry back by itself. At quit CefChromium closes each of
  Chromium's windows as a window first, and saves the windows' tabs (a
  small file in the profile's directory) as they change, marked running
  until the quit, which is what tells a crash.
- **Previews.** Chromium's hover-card thumbnails come from
  `ThumbnailTabHelper`, which only Chrome's views tab strip and the WebUI
  tab strip (not built on macOS) read; no route to them was found. The
  DevTools Protocol's `Page.captureScreenshot` does capture a background
  tab (Chromium draws a frame for it): a quarter-size JPEG of a 1200 × 900
  page took 73 ms for the active tab and 94 ms for a background one, the
  first capture attaching DevTools (`tabResearch` probe, `preview`); a
  full-size PNG took 135 ms and 560 KB. `CefTab.capturePreview()` takes
  the small one on demand; nothing captures continuously.

## Memory settings measured and not used

These were measured on the Minimal example and are not used: they saved
nothing on an idle page, cost more than they saved, or save the same as
`processPolicy = .onDemand`.

- `--js-flags=--lite-mode` and `--js-flags=--optimize-for-size`: no
  difference while idle; both slow JavaScript down.
- `--disable-extensions`, `--disable-spell-checking`, and turning off
  optimization-guide model downloads, Safe Browsing real-time lookups,
  certificate-transparency updates and preloading: no difference.
- `--disable-gpu-compositing`: 10 MB more.
- `--renderer-process-limit=1` and `--disable-site-isolation-trials`: save
  the spare renderer, as `.onDemand` does; the second also gives up site
  isolation.
- `--enable-low-end-device-mode`: saves the spare renderer and 3 MB more in
  the GPU process, and lowers rendering quality.

## A CefSwift browser beside other browsers

Measured on 2026-11-29 with
[`Scripts/bench/bench.py`](../Scripts/bench/bench.py) on an Apple M2
MacBook Air (Mac14,2) with 8 GB of memory, macOS 27.2.1, on AC power with
Low Power Mode off, CEF 158.0.6 (Chromium 158.0.8127.89). Every measured
JSON record is in
[`Scripts/bench/results/2026-11-29-m2-8gb.json`](../Scripts/bench/results/2026-11-29-m2-8gb.json).
The Browser example was bundled in release with the Command Line Tools
27.2 against the macOS 26.5 SDK (those tools have no SwiftUI macro plugin
for the 27.2 SDK), every locale pack included, signed ad hoc.

**Method.** One browser at a time, each on the same sixteen pages
(`Scripts/bench/pages.py`): generated documents of about 100 KB that
build about 2,000 elements, keep about 2 MB of data in the JavaScript
heap and draw a canvas, then stay idle. Each is on a site of its own
(`p1.localhost` … `p16.localhost`), so each tab gets a renderer, and the
script serves them itself, so the network plays no part.

- Every Chromium browser is a new instance (`open -n`) on a temporary
  profile (`--user-data-dir`, `-cacheDirectory` for the Browser example,
  `--use-mock-keychain`), so copies the user has open are not touched.
  Before each run the profile's `Sessions` are removed, so no run
  restores the one before.
- A browser's processes are the ones it started and the ones macOS counts
  it responsible for. Memory is the sum of their physical footprint (what
  Activity Monitor shows; 1 MiB = 2^20 bytes), read 20 s after every page
  has loaded, median of three readings. Idle CPU is their user and system
  time over the next 30 s, in percent of one core.
- Launch is from `open` to the page's own first contentful paint: "first"
  on a new empty profile, "relaunch" on one profile after a warm-up. The
  file cache is warm in both (clearing it needs root).
- With 10 and 16 tabs, every tab but the front one is then discarded and
  the footprint read again 20 s later: through `chrome://discards` over
  the DevTools protocol, for the Browser example too (see below).
- Chrome and Helium load a background tab opened from the command line
  only once it is shown, so the script shows each tab once over the
  DevTools protocol, then the first again. A run in which not every page
  loaded is kept apart and run again; those runs are left out of the
  medians (Chrome: 5, Helium: 6, the Browser example: none).
- Each figure is the median of three runs (five for launch), with the
  range. The machine was shared with other work for part of the session;
  the Browser example and Chrome were measured again once it was quiet
  (one-minute load average 1.4 to 3.3 at the start of every run), and those are
  the figures given; Helium and the process-policy runs were measured
  while it was quiet too.

| | CefSwift Browser example | Chrome for Testing 158.0.8127.88 | Helium 0.22.5.1 |
|---|---|---|---|
| App size (`du`) | 356 MiB | 377 MiB (Google Chrome 158.0.8127.89, universal: 754 MiB) | 354 MiB |
| First launch to first paint | 604 ms (513–645) | 568 ms (558–592) | 590 ms (570–612) |
| Relaunch to first paint | 595 ms (511–628) | 560 ms (541–566) | 588 ms (572–626) |
| 1 tab | 292 MiB, 9 processes | 282 MiB, 12 processes | 374 MiB, 10 processes |
| 10 tabs | 843 MiB (817–845), 18 processes | 864 MiB (863–864), 29 processes | 856 MiB (832–903), 19 processes |
| 10 tabs, background tabs discarded | 355 MiB (352–359) | 736 MiB (736–737) | 443 MiB (440–518) |
| 16 tabs | 1,076 MiB (1,069–1,076), 24 processes | 992 MiB (989–1,081), 37 processes | 1,081 MiB (1,037–1,124), 25 processes |
| 16 tabs, background tabs discarded | 371 MiB (371–375) | 862 MiB (842–919) | 467 MiB |
| Idle CPU, 16 tabs | 5.4 % (5.3–5.7) | 1.2 % (1.2–1.3) | 2.2 % (1.9–2.5) |

Median footprint by process with 16 tabs, in MiB:

| | Renderers | GPU process | Browser process | Network and storage |
|---|---|---|---|---|
| CefSwift Browser example | 602 (19) | 297 | 165 | 21 |
| Chrome for Testing | 731 (30) | 98 | 151 | 27 |
| Helium | 614 (18) | 278 | 172 | 21 |

**Not measured.** Safari has no separate profile: launched on this
account it restores the user's pinned tabs and tab groups, and in two
tries none of the test pages reached the local server within 120 s, so
it is left out; measuring it cleanly needs a macOS user account of its
own. Arc on an empty profile showed no page within 120 s (it asks to sign
in first) and its own profile is the user's. Dia is not installed.
Google Chrome itself was not run, because its first launch installs
Google's updater as a launch agent; Chrome for Testing is the same
Chromium version without it.

**Where the Browser example lost**, in this run (the next section has
what was done about each, and the figures since):

- *Idle CPU with many tabs*: 5.4 % of a core with 16 tabs, against 1.2 %
  for Chrome and 2.2 % for Helium. With one tab it is 1.6 %.
- *Its GPU process grows with tabs*: 112 MiB with 1 tab, 290 MiB with 10,
  297 MiB with 16, against Chrome's 60, 177 and 98. Discarding the
  background tabs brings it back to about 117 MiB, so the memory belongs
  to the background tabs. Helium shows the same growth (155, 270, 278).
- *16 tabs*: 1,076 MiB against Chrome's 992 MiB, though with 13 fewer
  processes. With 10 tabs it is 21 MiB below Chrome.
- *Discarding through CefKit did not reach these tabs.* In a
  `CefChromeWindow`, CefKit reported a background tab's `lifecycle` as
  `.passive` or `.active`, and `CefPage.discard()` refused it with
  `.blocked([.visible])`, though Chromium lists the same tab as hidden.
  The discarded figures above come from Chromium's own discarding
  (`chrome://discards`). CefChromium now tells CefKit which tab its tab
  strip shows, and `discard()` frees every background tab.
- *Launch*: 595 ms to first paint on relaunch against Chrome's 560 ms;
  within the spread of Helium's.

**Where it wins.** With its background tabs discarded it keeps 355 MiB
at 10 tabs and 371 MiB at 16, against Chrome's 736 and 862 MiB (Chrome
discarded the same tabs but kept most of their memory 20 s later) and
Helium's 443 and 467 MiB. It runs fewer processes than Chrome at every
tab count, and its app is the smallest of the three Chromium apps by a
few MiB.

**Process policy**, the Browser example with 1 and 10 tabs (relaunch,
median of three):

| `processPolicy` | Processes, 1 tab | 1 tab | 10 tabs | 10, discarded |
|---|---|---|---|---|
| `.automatic` (the `.chrome` preset) | 9 | 292 MiB | 843 MiB | 355 MiB |
| `.onDemand` | 8 | 281 MiB | 805 MiB | 339 MiB |
| `.minimal` | 7 | 272 MiB | 798 MiB | 332 MiB |

The spare renderer `.automatic` keeps is 11 MiB here, and `.minimal`'s
network service in the app's process another 9 MiB. Launch time did not
change measurably (relaunch 609 and 582 ms, against 595 ms).

### Idle CPU and the GPU process, measured again

Measured later the same day on the same Mac by the same method, the
Browser example alone (Chrome and Helium were not changed, so their
figures above stand), bundled with the Command Line Tools 27.2 against
the macOS 27.2 SDK; raw JSON in
[`Scripts/bench/results/2026-11-29-m2-8gb-idle.json`](../Scripts/bench/results/2026-11-29-m2-8gb-idle.json).
*Before* is the build with background tabs of a `CefChromeWindow`
reported hidden (so `discard()`, not `chrome://discards`, frees them);
*after* adds the four changes below. `bench.py` now also records each
process's CPU time.

| | Before | After | Chrome for Testing |
|---|---|---|---|
| Idle CPU, 1 tab | 1.3 % | 0.7 % | 0.4 % |
| Idle CPU, 16 tabs | 5.3 % (4.9–5.5) | 4.6 % (4.1–4.8) | 1.2 % |
| … of it the browser process | 0.98 % | 0.65 % | |
| … of it renderers | 4.11 % | 3.85 % | |
| GPU process, 10 tabs | 290 MiB | 199 MiB | 177 MiB |
| GPU process, 16 tabs | 298 MiB | 207 MiB | 98 MiB |
| 10 tabs | 843 MiB | 756 MiB (751–761) | 864 MiB |
| 10 tabs, background tabs discarded | 376 MiB | 359 MiB (357–383) | 736 MiB |
| 16 tabs | 1,072 MiB | 986 MiB (976–1,004) | 992 MiB |
| 16 tabs, background tabs discarded | 397 MiB | 374 MiB (373–401) | 862 MiB |

What changed, each measured on its own first:

- **Chromium's main-thread loop ran 30 times a second, always.** CEF's
  external message pump reports work that other threads and processes
  post, but not the timers Chromium's main thread sets for itself (in an
  idle browser, `on_schedule_message_pump_work` came 0.4 to 6 times a
  second, never with a delay), so `CefMessagePump` looked for due work
  every 1/30 s whatever Chromium was doing, as cefclient does; each look
  runs CEF's loop, which keeps going for up to 10 ms while a task is due
  within that time. It now looks 30 times a second for 10 s after start
  and for a quarter of a second after each request, and otherwise every
  `EnergyPolicy.idleMessageLoopInterval` (250 ms; `nil` restores 30 a
  second): the browser process's idle CPU went from 0.9 to 0.4 % with
  1 tab.
- **Chromium's sampling profiler ran.** Builds without Google Chrome's
  branding start the `ThreadProfiler` for metrics CEF never uploads;
  Chrome for Testing turns it off. With 16 tabs, 6 of the 24 processes
  ran it (`--start-stack-profiler`), and a 25 s trace had 140 ms of
  sampling in renderers, about half a percent of a core. Every
  configuration now passes `--disable-stack-profiler`.
- **Hidden tabs kept their tiles.** Each hidden tab whose last frame
  Chromium keeps for a fast switch back holds the tiles its renderer
  drew: 18.5 MiB each in a 1200 × 1029 window (four 2,400 × 475 GPU
  raster tiles, `cc/tile_memory` in the renderer, IOSurfaces in the GPU
  process). Chromium keeps up to 10 frames while memory is plentiful
  (`ScalableFrameEviction`), so 9 hidden tabs held 166 MiB; Chrome for
  Testing's evictor held 5, mostly small WebUI popups, and one hidden
  tab's tiles. `Configuration.savedFrames = .limited`, the default,
  turns the scaling off: 5 frames, 4 hidden tabs' tiles. The GPU process
  went from 298 to 207 MiB with 16 tabs; `.automatic` restores
  Chromium's choice.
- **The `chrome://discards` service host outlived the tabs it freed.**
  `discard()` and `discardBlockers()` kept its renderer, 17 MiB, for the
  service hosts' 30 s idle timeout; it now closes 3 s after the last
  call: 16 discarded tabs went from 397 to 374 MiB.

Checked and found as Chrome has it: background tabs are hidden in
Chromium (`document.visibilityState`, `chrome://discards`), their
renderers run at background priority, and their views are detached from
the window; the GPU process's swap chain is the same 56.5 MiB as
Chrome's; CefKit's own main-thread work outside Chromium's loop
(window layout, observers) is a few milliseconds a minute.

**Still behind Chrome** after these four: renderers' idle CPU with many
tabs (3.9 of the 4.6 %), the GPU process with 1 tab (111 against
60 MiB) and launch (627 against 560 ms). The next section takes each.

### Renderers, the GPU process, launch and timers

Measured later the same day, same Mac and method; raw JSON in
[`Scripts/bench/results/2026-11-29-m2-8gb-round2.json`](../Scripts/bench/results/2026-11-29-m2-8gb-round2.json).

| | Before | After | Chrome for Testing |
|---|---|---|---|
| Idle CPU, 1 tab | 0.7 % | 0.5 % | 0.4 % |
| Idle CPU, 10 tabs | 3.2 % | 0.6 % | 0.9 % |
| Idle CPU, 16 tabs | 4.6 % (4.1–4.8) | 0.9 % (0.8–0.9) | 1.2 % |
| … of it renderers | 3.85 % | 0.10 % | |
| 10 tabs | 756 MiB | 691 MiB (686–714) | 864 MiB |
| 16 tabs | 986 MiB | 919 MiB (918–937) | 992 MiB |
| 16 tabs, background tabs discarded | 374 MiB | 376 MiB (372–376) | 862 MiB |
| Relaunch to first paint | 625 ms | 617 ms (515–641) | 560 ms |

- **Renderers ran V8's memory reducer half a minute into idle.** A
  trace of each renderer (`disabled-by-default-v8.gc`, tasks' posting
  locations) showed the same sequence in both browsers: hidden, then
  backgrounded, `Heap::ActivateMemoryReducerIfNeeded`, then a
  memory-reducing mark-compact. Chrome for Testing ran it 8 s after
  load, the Browser example 30 s after: Chrome for Testing's renderers
  used `LimitBasedMemoryReducer` (its timer task posted with an 8 s
  delay), the Browser example's the classic `MemoryReducer` (30 s, V8's
  `gc_memory_reducer_start_delay_ms`). The flag
  (`--memory-reducer-limit-based`, off in V8) comes from Chrome for
  Testing's field-trial configuration as the feature
  `V8Flag_memory_reducer_limit_based`. Not the cause: the off-screen
  window a new tab of a `CefChromeWindow` starts in (tabs Chromium makes
  itself through `Target.createTarget` did the same), the order in
  which tabs load (Chrome for Testing, given the same tabs the same way,
  still collected at 8 s), renderer priority (`ps`: background in both),
  and the isolate-priority features `IsolatesPriorityUseProcessPriority`
  and `IsolatesPriorityBestEffortWhenHidden`. Every configuration now
  turns the feature on: renderers' CPU in the measured 30 s went from
  3.85 to 0.10 %, and as the heaps are collected while the pages are
  fresh, renderers hold 539 instead of 600 MiB with 16 tabs.
- **The GPU process with 1 tab** holds the same shared images as Chrome
  for Testing's (86 MiB: the window's swap chain, 56.5 MiB; the tab's
  tiles; Chromium's own UI). `footprint` counts the swap chain against
  Chrome for Testing's GPU process only in part, because Chrome presents
  through the remote Core Animation API and CefKit turns it off
  (`RemoteCoreAnimationAPI`, see
  [Presenting pages](architecture.md#presenting-pages)). Turned on again
  with CEF 158, SelfTest's `visibility` checks still fail on every
  windowed path (8 of 26: the windows show their background), so the
  difference stays; it is in where the memory is counted, not in how
  much there is. (Those checks' pictures were what failed, not the
  screen: see
  [Launch and the GPU process](#launch-and-the-gpu-process-like-with-like).)
- **Launch.** Marks from `main` to the first page's load in the Browser
  example (median of 4 relaunches, ms after `open`): `main` 217, the
  application object 274, `cef_initialize` done 343, SwiftUI's launch
  done 436, the window asked of Chromium 449, its browser created 493,
  the page's load started 599, first paint 633. The service hosts that
  start meanwhile (bookmarks at 515, tab-strip internals at 598,
  extensions at 783) were held until the first page had loaded in an
  experiment: first paint did not move (626 and 628 ms against 626 and
  659), so they stay as they are. What remains is before `main` and in
  SwiftUI's own launch, which the Browser example waits for before it
  opens a window.
- **Timers** (`bench.py --timers`: every page keeps a 50 ms interval
  that changes its title, a 1 s timeout chain and an animation-frame
  loop), 16 tabs, median of three: 43.0 % (42.3–44.9) of a core in the
  Browser example, 36.6 % in Chrome for Testing. Renderers took 2.2 %
  against Chrome's 10.1 %, and the GPU process 5.3 % against 10.9 %; the
  browser process took 35.4 % against 15.4 %. Every title change
  (20 a second in the visible tab, one a second in each hidden one)
  makes Chromium update its tab strip under the app's views and SwiftUI
  lay out the tab rail's hosting view again. The address field also
  redrew, with every feature's toolbar items in it, on each title change
  of the visible page; it now reads a page's title only for an internal
  page, which took the browser process from 38.6 to 35.4 %
  (45.6 to 43.0 % in all). The rest is SwiftUI's layout of the
  window's top bar (`NSHostingView` transactions, about a third of the
  main thread) and Chromium's own work, about another third.
  `IntensiveWakeUpThrottling`, Chromium's one-wake-up-a-minute limit,
  applies only to pages hidden for 5 minutes, so this measurement does
  not show it; neither browser changes Chromium's default for it.

  Measured again (2026-11-29, one run each), most of the browser
  process's time is neither SwiftUI nor Chromium's own work but CEF's
  external message pump waiting. `cef_do_message_loop_work` runs
  Chromium's tasks for up to 10 ms and does not return while a task is
  due within that time: it polls. A title change in a Chromium-drawn
  window repaints its tab strip, and the frame that follows keeps tasks
  coming (the display link, raster tasks finishing, the frame's
  deadline), so each change costs one slice of exactly 10 ms. Timing
  every call: about 28 such slices a second, 1.4 s of every 5 s, with 16
  timer tabs; one tab changing its title 20 times a second alone makes
  20 to 27 a second. A Chromium trace of that one tab shows 0.28 s of
  tasks in 6 s (tab strip paint and layout, one frame per change): the
  rest of the slices is the polling. An Alloy page changing its title as
  often (the Minimal example) makes none, as nothing of Chromium's
  redraws. With Chrome's own UI shown and the app's top bar left out the
  process took 32.1 %, against 35.9 % with it, so the top bar is about
  4 points. Not running a slice within 100 ms of one that polled to its
  end (an experiment, not kept: it delays Chromium's main thread) took
  the browser process to 18.1 %. Getting under Chrome needs Chromium's
  own message loop (`cef_run_message_loop`, which waits in the run loop
  as Chrome does) rather than the external pump: see
  [Chromium's own message loop](#chromiums-own-message-loop). Two smaller changes
  stay. CefKit applies titles and icons at most once a frame for all
  pages together (`CefDisplayUpdates`). The Browser example's tab title
  and tooltip are views of their own, so a title change updates its
  text, not the tab's body. Neither moves this measurement, because the
  10 ms slices already batch what arrives within them. Chromium's tab
  icon is not animating on its own here: in the trace,
  `TabIcon::UpdateThrobber` runs only in the paint after each title
  change, and no tab reports loading.

### Chromium's own message loop

Measured on 2026-11-29 with CEF 158 on the same M2 (8 GB, macOS 27.2),
the Browser example, three runs each, median and range unless noted;
the loop was then an option (`-messageLoop chromium`). It is now the
default, in Chrome's arrangement: see
[Chrome's arrangement in SwiftUI](#chromes-arrangement-in-swiftui).

**Where the polling is.** `cef_do_message_loop_work` runs
`RunLoop::RunUntilIdle` on CEF's `MessagePumpExternal`
(`libcef/browser/browser_message_loop.cc`), made with a time slice of
0.01 s. Its `Run` calls `DoWork` in a loop and leaves only once the next
task's run time is more than 10 ms after the slice began. A delayed task
due inside that window is waited for by calling `DoWork` again and
again, and with no task queued at all the loop runs out the full 10 ms.
Chromium's own pumps (`MessagePumpCFRunLoopBase`,
`MessagePumpNSApplication`) take no part while the external pump is in
use, and the 10 ms is CEF's constant, not Chromium's. A frame of a
Chrome-style window posts tasks a few milliseconds apart (begin frame,
deadline, raster replies), so each title change keeps a slice polling
to its end.

An embedder decides only when a slice starts. Honouring `delay_ms`
exactly, coalescing requests to the display's refresh, or ignoring the
requests made during a slice shorten no slice: the waiting happens
inside the call, for tasks posted during it. Starting fewer slices does
(18.1 % in the experiment above) by running Chromium's tasks late. The
external pump is therefore unchanged.

**Chromium's loop.** `CefRuntime.Configuration.messageLoop = .chromium`
runs `cef_run_message_loop()` inside the app's run loop
([architecture](architecture.md#threads)). Chromium then wakes the main
thread through a run loop source and a timer set for its next task, as
in Chrome. `bench.py --timers`, 16 tabs:

| CPU, % of a core | External pump | Chromium's loop | Chrome for Testing |
|---|---|---|---|
| Browser process | 37.7 (34.9–39.8) | 22.7 (22.0–24.2) | 15.4 |
| GPU process | 5.2 (5.0–5.5) | 9.3 (9.2–10.0) | 10.9 |
| Renderers | 2.3 (1.9–2.5) | 3.8 (3.1–4.1) | 10.1 |
| All processes | 45.3 (42.9–46.9) | 36.3 (34.5–38.2) | 36.6 |

The GPU process and the renderers do more because frames are no longer
held up behind the polling: each title change's frame of Chromium's
window is drawn when it is due. The browser process stays above
Chrome's. A 10 s `sample` of its main thread with Chromium's loop found
it waiting 58 % of the time; of the rest, about half was Chromium's
tasks and over a third SwiftUI's hosting-view transactions for the tab
rail (resolving and drawing the changed titles, then laying out the
rail's scroll view), at 20 changes a second in the visible tab and one a
second in each other. Chrome draws one tab strip; the Browser example
draws its own and keeps Chromium's, under its views, drawing too.

Nothing else measured got worse:

- **Input to paint** (SelfTest `-benchmark frames -frameTiming
  "chromium timer"`, an offscreen page at 60 Hz, 40 mouse moves to the
  frame that shows each, two launches of two runs): median 16.1 to
  19.0 ms, 90th percentile 22.2 to 26.1 ms, against 15.3 to 19.4 ms and
  22.5 to 25.7 ms with the external pump.
- **A round trip to a renderer** (`-benchmark evaluate`, 2000
  `evaluateJavaScript` calls returning an integer, two runs):
  0.063 to 0.072 ms each, against 0.068 to 0.090 ms.
- **Launch** (`bench.py`, first launch and relaunch to first contentful
  paint, 12 of each, the two loops alternating): 624 and 593 ms, against
  606 and 595 ms. Sixteen tabs loaded in 5.0 to 5.3 s, against 5.7 to
  7.0 s.
- **Idle CPU**, 16 tabs without timers, the two loops alternating:
  1.5 % (0.7–1.6) of a core in all, the browser process 0.8 %,
  against 1.8 % (1.3–2.0) and 1.2 %. Another app kept the load average
  between 4.5 and 6 meanwhile, so both are above the 0.9 % measured on a
  quiet Mac earlier.
- **SelfTest**: the whole suite run with Chromium's loop passed 1390 of
  1391 checks; the one failure was a probe crashing as it quit, a probe
  that runs with the external pump and failed the same way in another run
  of the unchanged suite. The `lifecycle` group now starts a probe with
  Chromium's loop and checks that pages load, titles arrive, and that
  Chromium has shut down when `willTerminate` arrives.

It was not the default then. Started from inside the app's run loop,
the app's own `-[NSApplication run]` stayed below Chromium's loop for the
rest of the process, so `-[NSApplication stop:]` no longer ended it.
Ending the loop also makes Chromium post
`NSApplicationWillTerminateNotification` itself, which CefKit drops by
swapping `NSNotificationCenter`'s post method for the duration of
`cef_quit_message_loop()`.

### Chrome's arrangement in SwiftUI

Measured on 2026-11-29 with CEF 158.0.6 on the same M2 (8 GB, macOS
27.2.1), against Chrome for Testing 158.0.8127.88, while other work kept
the load average between 3 and 5. `Scripts/bench/ux.py`: a measuring page
in front, changing its title every 50 ms, and 15 of bench.py's timer
pages behind it, as `bench.py --timers` with 16 tabs; three runs of each
browser, alternating, median.

**Chromium's loop below the app's.** Chrome calls
`-[NSApplication run]` from inside Chromium's message loop
(`MessagePumpNSApplication::DoRun` finds `NSApp` not running). CefKit now
does the same: `-[CefApplication run]` runs `cef_run_message_loop()`,
which calls `run` again, and the override runs AppKit's loop
([architecture](architecture.md#threads)). A `sample` of the Browser
example's main thread shows Chrome's stack under SwiftUI's `App.main()`.
`stop:` ends both loops and `run()` returns, as without Chromium; a later
`run()` starts both again. SelfTest's `lifecycle` group checks both: a
nested `run()` ended by `stop:`, and (probe `stopRun`) the outermost one,
run again from `main`, with pages answering after each. With `stop:`
working, Chromium's loop became the default in the library and in the
Browser example; `.external` stays for an app that starts the runtime
after its run loop or does not want that loop wrapped. The whole SelfTest
suite with it as the default passed 1445 of 1453 checks; the eight
failures were the `systemPrompts` group's watch, which counted any call
with Chromium's frames below it, and so AppKit's own
`NSUserNotificationCenter` call as the app finishes launching. With that
call left out, the group passes.

**Where the browser process's time went.** A 10 s `sample` of the main
thread in each, share of samples:

| Main thread | Chromium's loop, before | After | Chrome for Testing |
|---|---|---|---|
| Waiting | 66 % | 75 % | 85 % |
| Chromium's tasks | 13 % | 13 % | 11 % |
| AppKit's display cycle (layout, drawing, Core Animation commit) | 7 % | 7 % | 1 % |
| SwiftUI transactions (`NSHostingView`) | 10 % | 1 % | – |

Chromium's own work costs about what it costs in Chrome. The rest was
the Browser example's tab rail: each title change of a page, 20 a second
in front and one a second in each tab behind it, was a SwiftUI
transaction of the window's top bar, laid out in the next display cycle.
The rail now draws a tab's title with an AppKit view of its own
(`TabTitle`, an `NSViewRepresentable` that follows the title with
Observation, outside SwiftUI, with a fixed height so a new title never
lays the rail out again); its tooltip and VoiceOver label follow a title
that keeps changing at most once a second, all tabs' together on one
deadline (`SettledTitle`). A title shown with SwiftUI's `Text` and a
change applied once per display frame (`CefDisplayUpdates`) was not
enough: each frame with a change was still a transaction. What is left
of the display cycle is mostly AppKit's own work for the window title
Chromium sets on each change (`-[NSWindow _dosetTitle:]`, which Chrome
pays too) and drawing the titles. CefChromium also stopped saving the
session file when only a title changed (it did once a second here).

**Results**, `ux.py`, three runs each (range in brackets):

| | CEF's external pump (before) | Chromium's loop, after | Chrome for Testing |
|---|---|---|---|
| Browser process CPU, % of a core | 35.3 (34.1–37.3) | 21.6 (20.6–21.7) | 16.8 (16.7–16.9) |
| All processes CPU, % | 41.6 (40.7–43.3) | 34.0 (32.6–34.1) | 34.6 (33.7–35.0) |
| Browser process wake-ups a second | 19 | 47 (39–51) | 32 |
| Frames dropped: page in front (5 s), scrolling, resizing | 0, 0, 0 | 0, 0, 0 | 0, 0, 0 |
| Frame interval, 99th percentile, ms | 18.7 | 18.5 | 16.8 |
| `setTimeout(16)` late, median / 95th percentile, ms | 2.0 / 2.6 | 2.0 / 2.2 | 2.1 / 2.2 |
| Key press round trip (`Input.dispatchKeyEvent`), median / 95th, ms | 0.8 / 2.6 | 1.4 / 4.6 | 1.6 / 4.6 |
| Key press to the frame showing it, median / 95th, ms | 0.5 / 0.9 | 1.1 / 1.9 | 1.0 / 1.7 |

An earlier round, with the tooltips' once-a-second deadline kept per
tab, gave 20.1 % against Chrome's 14.3 % for the browser process and
32.1 % against 31.3 % for all. Chromium's loop with the old rail took the
browser process to 23.6 % (22.5–24.6, two runs) and all processes to
33.7 %. The input figures go through the DevTools protocol and so
through the browser's main thread; the external pump answers fastest
because it polls, which is what costs it the CPU. Frame intervals are
the same in every CefSwift configuration, 18.2 to 18.7 ms at the 99th
percentile against Chrome's 16.8, with no frame dropped under load in
either: a difference in when frames start, not in how many, and not from
the message loop. The browser process wakes more often than Chrome's
under this load, though its CPU time is lower than before; which of its
threads wake was not measured (it needs `powermetrics`, which needs
root).

**Idle**, `ux.py --quiet` (the measuring page alone, nothing changing),
two runs each, 30 s:

| | CEF's external pump (before) | Chromium's loop, after | Chrome for Testing |
|---|---|---|---|
| Browser process CPU, % | 0.74 | 0.43 | 0.62 |
| All processes CPU, % | 0.83 | 0.53 | 1.29 |
| Browser process wake-ups a second | 6.9 | 1.7 | 4.0 |

Idle, nothing ticks: the external pump's quarter-second look is gone, and
the browser process wakes less than Chrome's.

**Chromium's own timers.** SelfTest `-benchmark chromiumTimers`: a
timer posted from inside a Chromium main-thread task, as Chromium's code
sets them, after 400 ms of quiet:

| Delay | Chromium's loop, late: median / 95th, ms | External pump |
|---|---|---|
| 1 ms | 0.6 / 15.3 | 0.2 / 0.5 |
| 16 ms | 0.7 / 7.7 | 5.7 / 27.5 |
| 50 ms | 7.7 / 8.9 | 0.5 / 21.5 |
| 100 ms | 7.0 / 9.4 | 0.7 / 15.2 |
| 250 ms | 7.1 / 9.0 | 0.2 / 5.6 |

Twenty timers of each delay, one run each. With Chromium's loop, longer
timers run about 7 ms late, the same with `--disable-features=AlignWakeUps`.
That came from how the benchmark was started, not from Chromium: see
[Closing the gaps to Chrome](#closing-the-gaps-to-chrome). The external
pump is closer to the time in the median because it keeps looking 30
times a second for a quarter of a second after each request, which is
what it spends its CPU on, and later in the tail.

**Still above Chrome.** Under this load the browser process stays about
5 points above Chrome's, all processes level. What that was, and what
closed most of it, is in the next section.

### Closing the gaps to Chrome

Measured on 2026-11-29 with CEF 158.0.6 on the same M2 (8 GB, macOS
27.2.1), against Chrome for Testing 158.0.8127.88, `ux.py` as above.
Four gaps were left: the browser process's CPU, its wake-ups, frame
intervals at the 99th percentile, and Chromium's main-thread timers.
Per-thread CPU came from `proc_pidinfo` (`PROC_PIDTHREADINFO`), wake-ups
from `proc_pid_rusage`, and where the time went from `sample`; without
root there is no per-thread wake-up count, so each suspect was taken
out in turn and the wake-ups measured again.

**Chromium's tab strip cannot be left out.** CEF's headers have no
setting for it: `get_chrome_toolbar_type` and `CEF_SHOW_STATE_*` apply
to a `CefWindow`, whose Chromium window is a popup with no tabs. In
Chromium (read on `main`), `View::SchedulePaintInRectImpl` stops at a
hidden view, but the tab strip's views have no `NSView` and nothing
outside Chromium can hide them; occlusion is per window
(`kNotifyCompositorOfWindowOcclusionOnMacOs`, off by default), and the
page is in the same window. Collapsed vertical tabs
(`vertical_tabs.collapsed_state`) give a title no size, but a zero-size
view still asks for a commit, and the strip would move the page. Chrome
paints its own strip too, so this is equal work, not extra: the
browser's raster thread (`CompositorTileWorker1`) took 2.2 % against
Chrome's 2.1 %.

**The app's own drawing.** Taking parts out of the Browser example one
at a time, one run each, browser process:

| Taken out | CPU, % | Wake-ups / s |
|---|---|---|
| Nothing | 22.2 | 42.6 |
| Chromium's `setTitle:` of the window | 20.6 | 45.8 |
| Redrawing the tab titles | 19.7 | 32.8 |
| Tooltip and VoiceOver label updates | 21.9 | 40.8 |
| All three | 18.5 | 31.5 |

Every change of a title on screen cost the main thread a wake-up of its
own, whoever drew it: with the title drawn by a `CATextLayer` instead of
an `NSView` the CPU fell and the wake-ups did not. On macOS 26 and later
a change to a layer waits for the next display frame
(`UC::DriverCore` in the samples) and wakes the main thread for it.
A transaction of the label's own (`CATransaction.begin()` and
`commit()`), alone in its pass of the run loop, goes to the screen at
once, while the thread is awake: 36 and 39 wake-ups a second against
42 to 54 without it (`CATransaction.flush()` gave 32 to 41). With other
changes pending it waits for them, so nothing reaches the screen half
done. Drawn this way, the title also skips AppKit's display cycle:
layout, the window's drag regions, which ask every view in the title
bar, SwiftUI's hosting views included, and `drawRect:`.

Chromium sets the window's title on every change of the active tab's
(`-[NSWindow setTitle:]`): AppKit then lays out the title bar, works out
the drag regions again and runs a display cycle, for a title the window
does not show. CefChromium applies it at once after a quiet second and
at most once a second while it keeps changing, the last one always
(SelfTest `tabs`). The window's title is its name in the Window menu,
Mission Control and VoiceOver, none of which follows a title changing
20 times a second.

`CefDisplayUpdates` asked for the next pass of the run loop with
`asyncAfter(deadline: .now())`, a timer; it uses `async` when there is
nothing to wait for. Not measurable alone.

**Frame intervals.** Chrome's GPU process has no `CVDisplayLink` thread;
CefSwift's had one. Chromium's `CADisplayLinkInGpu` (off by default in
Chromium's code) takes the display's refresh from a `CADisplayLink` on
the compositor thread; turned on in CefSwift, its GPU process has the
threads Chrome for Testing's has (no `CVDisplayLink`, a
`WindowServerEventPumpThread`), so Chrome runs with it. With `CVDisplayLink`, a
frame's time was now and then up to 2 ms off the refresh (intervals of
14.7 and 18.7 ms in pairs), whatever the main thread did; with
`CADisplayLink` every interval was 16.6 to 16.8 ms. It is not on by
default: with it, windowed pages showed white bars along the growing
edges during SelfTest `resizeEdges`' springs (16 of 269 and 13 of 273
pictures, bars up to 82 px), which the frame sized ahead and the cover
of the growth cover (`CefWindowedGrowthCover`) keep at 0 with `CVDisplayLink`. Sizing ahead by 250 ms widened
the bars (to 201 px) and a 250 ms cover left 7 of 273, so frames at a
new size come back later with it than the cover can wait for. An app
without animated windowed pages can list it in `enabledFeatures`.

**Chromium's main-thread timers.** The 7 ms was macOS's timer
coalescing for a process that was not launched as an app: SelfTest run
from a shell. A run loop timer of SelfTest's own, without tolerance, was
as late (`-benchmark chromiumTimers` now measures one beside Chromium's).
`--enable-features=AddTaskLeeway:leeway/0ms` changed nothing, and
Chromium asks the run loop for a delayed task's exact time
(`MessagePump::AdjustDelayedRunTime` snaps it only with `AlignWakeUps`;
`CFRunLoopTimerSetTolerance` is called only with `TimerSlackMac`, both
off). Launched with `open`, as a person launches it, three runs, late by
(median of the runs' medians / 95th percentiles):

| Delay | Chromium's timer, launched, ms | The app's run loop timer, launched, ms | Chromium's timer, started from a shell, ms |
|---|---|---|---|
| 1 ms | 0.20 / 1.18 | 0.36 / 1.53 | 0.66 / 3.79 |
| 4 ms | 0.16 / 1.09 | 1.04 / 1.10 | 2.05 / 2.14 |
| 16 ms | 0.35 / 2.09 | 1.02 / 4.31 | 1.09 / 7.42 |
| 50 ms | 0.50 / 2.24 | 1.92 / 3.17 | 6.69 / 10.02 |
| 100 ms | 0.18 / 2.15 | 1.99 / 2.37 | 3.52 / 9.31 |
| 250 ms | 0.39 / 2.26 | 2.07 / 3.12 | 4.72 / 8.91 |

Chromium's main-thread timers run within half a millisecond of their
time in the median, closer than a plain run loop timer of the app's.
Nothing in CefSwift needed changing. The shell column is one run; the
earlier table in this section was measured the same way.

**Results**, `ux.py`, three runs of each, alternating, median. `ux.py`
shows Chrome's background tabs again when some have not loaded; even so
Chrome loaded 11, 14 and 3 of the 15 in the three runs (another app took
the load average to 12 in the third), and a page that has not loaded
runs no timers, so Chrome's CPU figures are low. CefSwift loaded all 15
each time.

| | Before (Chromium's loop, previous section) | After | Chrome for Testing |
|---|---|---|---|
| Browser process CPU, % of a core | 22.4 (18.6–22.5) | 20.5 (18.2–21.0) | 16.3 (16.1–16.9) |
| All processes CPU, % | 35.4 | 34.0 | 33.7 |
| Browser process wake-ups a second | 40.2 (36.9–41.0) | 27.6 (22.6–27.9) | 32.1 (27.5–38.4) |
| Frames dropped: page in front (5 s), scrolling, resizing | 0, 0, 0 | 0 (one in one run), 0, 0 | 0 (one in one run), 0, 0 |
| Frame interval, 99th percentile: page, scrolling, resizing, ms | 18.6, 18.7, 17.7 | 16.8, 16.8, 16.8 | 16.8, 16.8, 16.8 |
| `setTimeout(16)` late, median / 95th, ms | 2.1 / 2.4 | 2.1 / 2.7 | 2.1 / 2.6 |
| `setTimeout(100)` late, median / 95th, ms | 2.3 / 2.9 | 2.3 / 2.9 | 2.4 / 2.9 |
| Key press round trip, median / 95th, ms | 1.5 / 5.9 | 1.5 / 4.2 | 1.6 / 3.9 |
| Key press to the frame showing it, median / 95th, ms | 0.7 / 1.2 | 0.6 / 1.1 | 0.7 / 1.1 |

The After column ran with `CADisplayLinkInGpu` on; as shipped it is off,
and frame intervals at the 99th percentile are as Before. An earlier set
of three runs, before `ux.py` showed Chrome's tabs again,
gave the same picture: browser process 20.0, 20.7 and 15.9 %; wake-ups
43.4, 27.1 and 33.6; frame intervals at the 99th percentile 18.6, 16.8
and 16.8 ms.

**What is left.** The browser process still takes more CPU than
Chrome's under this load. A `sample` at 10 ms intervals, 15 s each, all
15 pages loaded in both, had its main thread busy in 129 samples against
Chrome's 100: Chromium's own tasks about the same (84 against 77, ours
including the app's), the rest drawing the app's tab titles (20) and
AppKit's display cycle. Chromium's hidden tab strip draws every title
as Chrome's does, and the app draws it again; leaving either out would
change what a person sees. Taking the tooltips' once-a-second update
out did not move the CPU measurably.

### What the CPU and memory changes cost a person

Each change above that lowers CPU or memory was measured again for what
someone using the app would notice: frame pacing, timers, a click's
latency, a title's latency, switching to a page that was hidden, and a
page's edges while SwiftUI resizes it. Measured on 2026-11-29 on the
same M2 (8 GB, macOS 27.2.1, a 60 Hz display, so 120 Hz is not
measured), CEF 158.0.6, with SelfTest's `-benchmark ux`: a windowed page
in SelfTest's window; 180 animation frames; forty 10 ms timeouts;
fifteen clicks and fifteen title changes, each after a quiet second, so
the message loop has slowed to its idle interval; eight pages shown one
at a time, each time the one hidden longest, timed to its first
animation frame and to its colour on screen in pictures of the window;
and five springs of `resizeEdges`. One run of each setting, settings
switched through the environment (`SELFTEST_SAVED_FRAMES`,
`SELFTEST_DISABLE_FEATURES`, `SELFTEST_ENERGY`); the default ran twice.
Chrome for Testing 158.0.8127.88 ran the same pages (`raf`, timeouts,
eight tabs activated over the DevTools protocol's HTTP endpoint) twice.

| | Default (two runs) | `savedFrames = .automatic` | Limit-based memory reducer off | `EnergyPolicy.disabled` | Chrome for Testing (two runs) |
|---|---|---|---|---|---|
| Animation frame interval, median | 16.7 ms | 16.7 ms | 16.7 ms | 16.7 ms | 16.7 ms |
| Frames over 25 ms in 3 s | 1, 0 of 180 | 1 | 1 | 1 | 0, 0 of 181 |
| 10 ms timeout lateness, median | 2.6, 5.0 ms | 3.0 ms | 4.0 ms | 4.9 ms | 3.2, 5.0 ms |
| Click to its handler, median (max) | 1.3 (6.0), 0.3 (1.9) ms | 1.4 (3.3) ms | 1.3 (3.8) ms | 0.4 (2.1) ms | |
| Title to `CefPage.title`, median, the script's round trip included | 1.1, 1.5 ms | 1.1 ms | 1.6 ms | 0.4 ms | |
| Page hidden longest of 8, shown: first animation frame, median | 2.1, 0.6 ms | 1.7 ms | 0.7 ms | 0.4 ms | 4.9, 2.3 ms (from the activation request) |
| … on screen, median (max) | 10.5 (26.8), 4.7 (11.1) ms | 11.4 (17.1) ms | 5.7 (15.6) ms | 5.1 (21.3) ms | |
| … pictures without the page first | 0, 0 | 0 | 2 | 0 | |
| Spring resize: pictures with a white bar | 0 of 455, 0 of 466 | 0 of 457 | 0 of 463 | 0 of 465 | |

The spread between the two default runs is as large as any difference
between settings, so none of these settings shows a cost here. Verdicts:

| Change | What it could cost | Measured | Verdict |
|---|---|---|---|
| Idle message-loop interval, 250 ms (`EnergyPolicy.idleMessageLoopInterval`) | A timer Chromium's main thread sets for itself runs up to 250 ms late | Clicks, titles, page switches, frames and resize edges within the default runs' spread of `.disabled`'s | Kept. Timers of Chromium's own UI (tooltips, hover cards) are not measured here; the loop is being reworked separately |
| `--disable-stack-profiler` | Nothing a person sees: the profiler samples call stacks for metrics CEF never uploads | No path to frames or input; Chrome for Testing passes it too | Kept |
| `savedFrames = .limited` | A page hidden longer than the four last hidden draws again before it shows | 8 pages: on screen as fast as with `.automatic`, no picture without the page in either | Kept |
| `chrome://discards` host closes 3 s after its last call | The next `discard()` after 3 s starts the host again | Not on a path a person waits on (no frame, input or navigation) | Kept |
| V8's limit-based memory reducer | Collections of hidden pages' heaps 8 s after load rather than 30 s | Frames, timers and clicks of the visible page as with it off; Chrome for Testing runs the same flag | Kept |
| Titles and icons applied once a frame (`CefDisplayUpdates`) | A second title within a frame waits for the next | 1 to 2 ms from `document.title` to `CefPage.title` | Kept |
| The Browser example's address field reads titles of internal pages only | Nothing: it shows other pages' addresses | — | Kept |
| Background tabs of a `CefChromeWindow` reported hidden | Nothing: Chromium already treated them as hidden | — | Kept |

What did show a cost was older than these changes: a windowed page
growing under an animation showed white bars along its trailing and
bottom edges on a quarter of the pictures, with every setting above
alike, fixed in `CefWindowedPageView`
([Presenting pages](architecture.md#presenting-pages)). Offscreen
pages under `EnergyPolicy` draw at 30 frames a second in Low Power
Mode or under thermal pressure, a reduction made before these changes
and documented with the policy.

### Launch and the GPU process, like with like

Measured on 2026-11-29 on the same M2 (8 GB, macOS 27.2.1), CEF 158.0.6,
against Chrome for Testing 158.0.8127.88, with Chromium's own message
loop the default; raw JSON in
[`Scripts/bench/results/2026-11-29-m2-8gb-launch-gpu.json`](../Scripts/bench/results/2026-11-29-m2-8gb-launch-gpu.json).
Other work kept the one-minute load average between 1.9 and 9 during
these runs; each figure says what it ran beside.

**The launch figures had a cost of the script's own.** `bench.py`
started the Browser example with `open --stdin <FIFO> --stdout <file>
--stderr <file>`, which its `discard` command needs, and the other
browsers with a plain `open -n -a`. Handing standard input and output to
an app through `open` moves everything after it later. The same build,
both ways, ten relaunches each, alternating with Chrome for Testing
(load average 5.9 to 9.0):

| Milliseconds after `open`, median | Through a FIFO | Plain `open` | Chrome for Testing |
|---|---|---|---|
| GPU process starts | 237 | 194 | 189 |
| First renderer starts | 461 | 436 | 325 |
| Navigation starts (`performance.timeOrigin`) | 451 | 427 | 343 |
| Request sent | 504 | 472 | 479 |
| First contentful paint | 589 | 564 | 583 |

`bench.py` now starts every browser with a plain `open -n -a` for launch
runs and quits the Browser example by its pid, as the others; the FIFO
stays for the tab runs, which send commands. Launch by `bench.py`, two
rounds of five each, the browsers one after the other (load average
3.0 to 6.4 for the Browser example, 3.4 to 3.8 for Chrome for Testing):

| | Before (the FIFO, [above](#chromiums-own-message-loop)) | Now | Chrome for Testing |
|---|---|---|---|
| First launch to first paint | 624 ms | 565 ms (491–643) | 570 ms (542–645) |
| Relaunch to first paint | 593 ms | 506 ms (453–600) | 587 ms (559–654) |

**Where the time goes.** In the first table: Chrome for Testing
navigates 84 ms sooner, then waits about 135 ms for its request; the
Browser example sends its request 45 ms after navigating, and its first
paint follows its response sooner. Marks inside the Browser example
(a timestamp written at each step, an experiment not kept; median of
five relaunches, ms after `open`): `main` 118, `cef_initialize` called
189, returned 258, `applicationWillFinishLaunching` 261,
`applicationDidFinishLaunching` 344, the window asked of Chromium 379,
its browser created 417, navigation 424. A 1 ms `sample` of the first
second puts most of the 83 ms between the two launch notifications in
SwiftUI building the main menu from the scene's commands
(`AppKitMainMenuItem.updateMainMenu`, which also loads the Writing Tools
framework for the Edit menu's text items) and AppKit showing the menu
bar. Chrome for Testing navigates before `NSApplication` finishes
launching (`applicationWillFinishLaunching` at 387 ms, after its
navigation at 352 ms).

Tried and not kept:

- *Opening the first window before SwiftUI's launch*, right after
  `cef_initialize`, with `cef_browser_host_create_browser_sync` (an
  asynchronous create runs only once the run loop does, after SwiftUI's
  launch): navigation at 362 against 402 ms and first paint 30 ms
  sooner after `cef_initialize` (median of eight), but the window shows
  with Chromium's own tab strip and toolbar before the app's views are
  over them. The same at `applicationWillFinishLaunching` gained
  nothing measurable: creating the browser synchronously takes about
  90 ms of the main thread there.
- *Linking the framework at launch is not what makes launch slow.* A
  C program in an app bundle, launched with `open`, reaches `main` in
  17 ms; linked to the framework, in 42 ms; loading it with `dlopen` in
  `main`, as Chrome does, costs 33 ms there. The Browser example's
  executable reaches `main` 46 to 67 ms after `open` when it stops
  there (eight runs). Its main process and Chrome for Testing's load
  about the same images (1,163 and 1,209). In full launches the time
  before `main` varied from 45 to 190 ms; with arguments after `--args`
  it was the longer in 13 of 14 runs, against 0 of 11 without, but
  `applicationDidFinishLaunching` came no later (357 to 480 ms, against
  270 to 650), so the time moved
  rather than added up, which points at LaunchServices finishing the
  launch, not at the executable. Chrome for Testing's GPU process
  started 165 to 216 ms after `open`, the Browser example's 135 to
  330 ms.

**The GPU process.** With one tab, `footprint` counts 112 MiB against
Chrome for Testing's 64 MiB. Region by region (`footprint -v`, one run
each, 20 s after load):

| GPU process, MiB | Swap chain (three 2400 × 2058 IOSurfaces) | Other IOSurfaces (tiles, Chromium's UI) | PartitionAlloc and Metal (`App-Specific Tag 14`) | Total |
|---|---|---|---|---|
| Browser example, 1 tab | 56.5 | 29.5 | 12 | 112 |
| Chrome for Testing, 1 tab | 0 of 56.5 | 30 | 21 | 65 |
| Browser example, 10 tabs | 56.5 | 105.5 | 17 | 200 |
| Chrome for Testing, 10 tabs | 0 of 56.5 | 118 | 19 | 158 |

Both have the same three swap-chain surfaces, the window's size at 2×.
Chrome for Testing's are mapped in its GPU process but not resident
there (`vmmap`: 86.1 MiB of IOSurface mapped, 29.5 MiB resident), because
it presents through the remote Core Animation API, which CefKit turned
off; the same surfaces then counted against the GPU process. Everything
else is the same or smaller in the Browser example: its tiles and
Chromium's UI take 12 MiB less with 10 tabs.

**The remote Core Animation API works.** CefKit had turned it off
because pictures of the app's own windows showed no page with it on. A
picture a process takes of its own window leaves out what another
process draws into it; `screencapture -l` of the same window, from a
process of its own, shows the page, as it does for Chrome for Testing
([Presenting pages](architecture.md#presenting-pages)). With SelfTest's
`visibility` group looking through ScreenCaptureKit, all 18 checks pass
with the feature on and with it off. Stamping the executables with the
SDK they were built against (`cef bundle` records the deployment target
in its place, as SwiftPM's Swift Build backend links them; `swiftc`
alone records the SDK) changed nothing here, so `cef bundle` is
unchanged. CefKit now leaves the feature at Chromium's default, on.
With one tab the Browser example's GPU process then counts 53 MiB,
against Chrome for Testing's 63.

`ux.py`, three runs of each, alternating, load average 2.4 to 4.7 (the
same build; *off* passes `--disable-features=RemoteCoreAnimationAPI`):

| | On | Off | Chrome for Testing |
|---|---|---|---|
| Browser process CPU, % of a core | 22.1 (21.9–22.4) | 22.5 (22.3–23.0) | 16.7 (16.3–16.8) |
| All processes CPU, % | 34.4 (34.4–35.1) | 35.5 (35.3–35.9) | 34.2 (33.6–34.6) |
| Browser process wake-ups a second | 49.7 (49.0–55.8) | 39.9 (38.9–41.6) | 29.6 (27.6–36.0) |
| Frame interval, 99th percentile: page, scrolling, resizing, ms | 18.6, 18.7, 18.6 | 18.5, 18.7, 18.3 | 16.8, 16.8, 16.8 |
| Frames dropped (5 s, scrolling, resizing) | 0, 0, 0 | 0, 0, 0 | 0, 0, 0 |
| `setTimeout(16)` late, median, ms | 2.1 | 2.0 | 2.1 |
| Key press round trip, median / 95th, ms | 1.6 / 5.6 | 1.4 / 4.3 | 1.3 / 3.9 |
| Key press to the frame showing it, median / 95th, ms | 0.7 / 1.2 | 0.6 / 1.1 | 0.6 / 1.1 |

Frames are paced the same either way, so the 99th percentile's 1.8 ms
above Chrome's does not come from presenting through the browser
process. The browser process wakes about 10 times a second more with
the feature on, for less CPU; the key press's 95th percentile is within
the runs' spread (4.9 to 8.2 ms on, 4.3 to 5.2 off).

Memory by `bench.py`, median and range of two runs (load average 1.7
to 6.5): the Browser example with the remote Core Animation API off (as
before) and on (now). In one of Chrome for Testing's two 10-tab runs only
6 tabs loaded after three tries, so its 10-tab figures are the one
complete run and, in brackets, the `footprint -v` run above:

| | Browser example, off | Browser example, on | Chrome for Testing |
|---|---|---|---|
| 1 tab | 288 MiB (288–291), GPU process 111 MiB | 228 MiB, GPU process 53 MiB | 283 MiB (278–288), GPU process 63 MiB |
| 10 tabs | 701 MiB (700–702), GPU process 200 MiB | 627 MiB (624–629), GPU process 140 MiB | 833 MiB (709), GPU process 143 MiB (158) |
| 10 tabs, background tabs discarded | 324 MiB (310–337) | 255 MiB (251–259) | 701 MiB |
| 16 tabs | 922 MiB (903–941), GPU process 207 MiB | 842 MiB (841–843), GPU process 148 MiB | 1,096 MiB (1,073–1,118), GPU process 170 MiB (154–186) |
| 16 tabs, background tabs discarded | 357 MiB (354–360) | 282 MiB (272–292) | 921 MiB (919–922) |

Launch above was measured with the feature off, and not again with it
on.

## Locale packs, SwiftShader and component updates

Measured on 2026-11-13 with CEF 156.0.28 arm64 on an M3, macOS 27.2.

**Bundle size.** The Minimal example (English only), logical size of
regular files: 333.0 MiB with every locale pack, 284.0 MiB with `en` only
(54 packs, 48.9 MiB, left out), 268.0 MiB without SwiftShader as well
(16.1 MiB). `du` reports 334 MiB, 284 MiB and 268 MiB.

**A locale without a pack.** Chromium told `--lang=ja` with no `ja.lproj`
in the framework starts, reports the locale it was told, and shows English
strings: `NSBundle` falls back to another localization of the framework.
CefKit therefore resolves the locale against the packs before
`cef_initialize`, so the locale Chromium reports matches its strings.

**SwiftShader.** Pages render, windowed and offscreen, with and without it
and with `--disable-gpu`. WebGL runs on ANGLE's Metal backend with the GPU;
with `--disable-gpu` there is no WebGL unless `--enable-unsafe-swiftshader`
is passed and SwiftShader is in the bundle. Chromium 156 does not fall back
to SwiftShader by itself.

**Component updates off.** With `--disable-component-update` Chromium
registers none of the components of `RegisterComponentsForUpdate`
(Widevine, CRLSet, PKI metadata, Safe Browsing lists, origin trials, …),
but it still registers the on-device model manifest ("Optimization Guide
On DeviceModels Manifest") and starts downloading it: the optimization
guide registers it outside that function. Turning off the
`OptimizationHints` or `OptimizationGuideModelExecution` features does not
stop it; no switch that does was found.

**Widevine with component updates on and protected media off.** CefSwift
does not ask for the CDM, and Chromium's updater still tries to fetch it:
in a run with `protectedMedia = .disabled`, `componentUpdates = .automatic`
and an unreachable DNS-over-HTTPS server, the Widevine component, which
started as not installed, reported an update error within 170 seconds,
having been checked without any request from CefSwift.

## Sandbox

Measured on 2026-11-13 with CEF 156.0.28 on an M3 MacBook, macOS 27.2, ad
hoc signed bundles, `Scripts/measure-footprint.py --kinds relaunch`
(median of five runs, physical footprint of the app and every helper,
launch to the first `page(_:didFinishLoadWithStatus:)`). Another build
ran on the same Mac at the time, so run-to-run spread is wider than in the guide's table.

| App | Sandbox | Launch | Memory (range) |
|---|---|---|---|
| Minimal (`.embedded`) | On | 322 ms | 108.6 MiB (102.7–113.0) |
| Minimal (`.embedded`) | Off (`-sandbox NO`) | 315 ms | 110.6 MiB (90.2–118.2) |
| Browser (`.chrome`) | On | 440 ms | 173.2 MiB (171.1–179.3) |
| Browser (`.chrome`) | Off (`--no-sandbox`) | 384 ms | 162.0 MiB (160.9–165.1) |

In an earlier pair of Minimal runs, per process: GPU 24.5 MiB sandboxed
against 21.0 MiB, network service 10.9 against 7.7 MiB, the others within
1 MiB. The sandbox costs a few MiB in the GPU and network processes and
some tens of milliseconds at launch; SelfTest passes every check with it
on (491 checks, none skipped). It is on by default in every preset.

## Bridge and evaluation transport

Bridge calls and `evaluateJavaScript` carried JSON text in process
message strings: the renderer built a tree of the V8 value and wrote it
as text, the browser process parsed the text into `CefJSON` with
`JSONDecoder`, then encoded that tree with `JSONEncoder` and decoded it
again into the handler's type; results went back the same way, through
`cef_parse_json` and a second tree in the renderer. `Data` became base64
text and an `ArrayBuffer` an empty object. They carry the wire format in
[Data paths](architecture.md#data-paths) instead.

Measured with `SelfTest -benchmark bridge`, `evaluate` and `codec` on
2026-11-13, on AC power, Low Power Mode off, other apps open, the two
builds back to back; the second of two runs. Calls are sequential, each
awaited before the next. Allocations are those of the app's main thread,
counted through `malloc_logger`; the renderer's are not counted.

| Bridge call | JSON: calls a second | Allocations a call | Wire: calls a second | Allocations a call |
|---|---|---|---|---|
| `ping(Int) -> Int` | 14 700 | 90 | 18 500 | 38 |
| 20-field struct, both ways | 4 560 | 559 | 13 100 | 53 |
| 10 000 small structs, both ways | 3.0 | 1 290 375 | 26.7 | 30 076 |
| 16 MB `ArrayBuffer` in | not possible | | 529 (1.9 ms) | 42 |
| 16 MB `Data` out | 0.75 (1.33 s, as base64) | 352 | 253 (3.95 ms) | 47 |
| 16 MB as base64 text in | 1.55 (645 ms) | 463 | 35 (28.7 ms) | 48 |

| `evaluateJavaScript` | JSON: calls a second | Allocations | Wire: calls a second | Allocations |
|---|---|---|---|---|
| `Int` | 17 600 | 51 | 20 900 | 23 |
| 20-field object as a struct | 5 380 | 284 | 15 900 | 26 |
| 10 000-element array as `[Struct]` | 6.1 | 640 171 | 40 | 10 042 |
| The same as `CefJSON` | 7.4 | 490 097 | 44 | 10 023 |

In-process codec cost (`-benchmark codec`, same build, per value):

| Value | JSON decode | Wire decode | JSON encode | Wire encode |
|---|---|---|---|---|
| `Int` | 2.0 µs, 20 allocations | 0.13 µs, 1 | 2.9 µs, 22 | 0.27 µs, 4 |
| 20-field struct | 42 µs, 252 | 2.2 µs, 4 | 51 µs, 257 | 2.0 µs, 15 |
| 10 000 small structs | 100 ms, 640 119 | 5.1 ms, 10 020 | 118 ms, 650 121 | 4.3 ms, 20 017 |

What remains per call is mostly Chromium's: the message, its argument
list and binary value, the frame wrapper and its address, which the
origin check parses, and a `Task` for the handler. Decoding allocates
one container per struct (`Codable`'s `KeyedDecodingContainer` box) and
a string longer than 15 UTF-8 bytes. The wire form is 10 to 30% larger
than JSON text (fixed-width lengths and counts), which no measurement
showed a cost for.

Below 64 KB a payload travels in a `cef_binary_value_t`; above, in
shared memory, whose region costs a mapping on each side but saves
Chromium's copy of the argument list. A 16 MB `ArrayBuffer` argument is
copied once, into the region; the handler's `Data` is the region.

## Offscreen frames: copied, and only where they changed

Presenting Chromium's `IOSurface` directly would cost nothing, but
Chromium renders into a delivered surface again two or three frames
later and nothing the browser process does stops it
([architecture](architecture.md#frame-ownership) has the source
citations). So `CefOffscreenCompositor` copies, and copies only the
damage Chromium reports with each frame, into up to four surfaces of its
own, three above 32 MB a surface.

`SelfTest -benchmark compositor` on 2026-11-13, AC power, Low Power Mode
off, other apps open and other builds running, offscreen frame rate 120,
3 s of animation, two runs each, the two modes from one build
(`-compositorCopy whole` copies every frame whole into up to four
surfaces, as before). "Full" is a page whose whole background changes
every frame; "one block" a 4×4 grid of which one block changes per frame.

| Page, surface | Whole frames: presented a second | Memory | Damage only: presented a second | Memory |
|---|---|---|---|---|
| Full, 1280×800 | 119.8 | +13–63 MB | 119.6–119.9 | +53–63 MB |
| Full, 2560×1600 | 93–116 | +36–56 MB | 106–113 | +50–60 MB |
| Full, 5120×3200 | 47.5–52 | +191–221 MB | 71–115 | +128–159 MB |
| One block, 1280×800 | 119.2–120.1 | +53–63 MB | 119.7–119.8 | +53–63 MB |
| One block, 2560×1600 | 119.9–120.2 | +33–60 MB | 116–117 | +48–60 MB |
| One block, 5120×3200 | 78–83 | +131–237 MB | 98–101 | +129–174 MB |

The 5120×3200 one-block rows again, the two modes alternating, two
processes each:

| 5120×3200, one block | Presented a second | App CPU | App CPU per presented frame | Memory, second run |
|---|---|---|---|---|
| Whole frames | 44.8–48.6 | 19.5–22.9% | 4.1–4.9 ms | +192 MB |
| Damage only | 73.8–100.6 | 23.6–30.0% | 2.9–3.2 ms | +128–129 MB |

The display shows at most 60 frames a second. In every run, no presented
surface changed while it was the layer's contents and every one-block
frame was whole (the `compositor` checks read each presented surface
every 2 ms). App CPU varied by ±8 points between runs on this machine
with other work running, more than any difference between the modes, so
it is not compared here.

## Offscreen accessibility updates

Chromium's accessibility updates arrive as `cef_value_t` trees on the
main thread. A 28 000-node page (`-benchmark axingest`, 2026-11-13, the
two ways alternating in one build, with other builds running, so the
absolute times vary from batch to batch):

| Batch | Way | Main thread | Background | Tree ready |
|---|---|---|---|---|
| 1 | `cef_write_json`, text decoded, parsed on a queue | 63 ms | 315 ms | 971 ms |
| 1 | `copy()`, read value by value on a queue | 19 ms | 542 ms | 1 132–1 203 ms |
| 2 | `cef_write_json`, text decoded, parsed on a queue | 110–127 ms | 554–673 ms | 1 652–2 140 ms |
| 2 | `copy()`, read value by value on a queue | 32 ms | 826–835 ms | 1 838–1 844 ms |

The copy keeps the main thread free for three quarters of the time; the
tree is ready at about the same time either way, the slower background
read making up for the shorter main-thread step. CefKit copies. Reading
the original tree value by value on the main thread, without a copy, took
452 ms there for a 15 000-node page in an earlier measurement.

## Strings, scheme bodies and DevTools events

Measured the same way, 2026-11-13, before and after builds back to back
(`-benchmark requests`, `devtools`; nine and two runs):

- A string going into CEF was copied into an `Array` of UTF-16 units and
  then into a heap buffer; it is transcoded once into a stack buffer.
  The request filter's own work around the filter (three strings out,
  two URLs parsed, headers in) took 3.1–4.9 µs a request before and
  2.9–3.4 µs after: parsing the URL dominates; the referrer is
  parsed only when a filter reads it.
- A 200 MB `.file` body was read in 256 KB `Data` chunks on
  `CefFileActor` and copied from them into Chromium's buffer; it is read
  with `pread(2)` straight into Chromium's buffer. Total time (242–339 ms
  before, 280–284 ms after), peak footprint (+13–15 MB, +12–15 MB) and
  app CPU (220–328 ms, 222–234 ms) did not change measurably: Chromium's
  own work on the body sets them. What changed is one copy and one
  allocation per 256 KB fewer, and no actor hop per chunk.
- 20 000 DevTools events nobody listens to: CefKit copied each event's
  parameters before looking for a listener; it looks first. 8.0–8.2
  allocations an event on the main thread before, 6.0–6.3 after; CefKit's
  own time stayed at 0.9–1.0 µs an event.

The Minimal example's footprint (`measure-footprint.py`, median of five
relaunches) is 88.5 MiB after these changes, as before (88 MiB). The
web-compatibility probe (`compat-matrix.py probe`, rows `nothing`,
`bridge` and `evaluateJavaScript` in the windowed, offscreen and window
hosts) reads the same with the wire transport as without a feature,
except for the bridge's own global.

## Persistent profiles: directly in the root, and loaded before use

Observed on 2026-11-14 with CEF 156.0.28 (Chrome runtime) on an M3,
macOS 27.2, with Chromium's log at `info` and each case run on a new
root cache directory, then again on the same one.

**The rule.** `cef_types.h` says a request context's `cache_path` must
be "equal to or a child directory of" `root_cache_path`. Chromium 156 is
stricter: its profile manager creates profiles only in a direct child of
the user data directory (`root_cache_path`). With the earlier layout,
`<root>/Profiles/<id>`, every persistent profile logged

    ERROR:cef/libcef/browser/chrome/chrome_browser_context.cc:116] Cannot create profile at path …/Profiles/<id>

and got a new off-the-record profile instead, in windowed, offscreen and
Chrome-style pages alike, at the first launch and every later one:
the directory CefKit had made stayed empty, cookies, local storage and
history lasted as long as the process, and CEF still reported the
context initialized, so nothing in CefKit or SelfTest noticed. Moved to
`<root>/Profile-<id>`, the same profiles were real: Chromium created the
directory and wrote `Cookies`, `Local Storage`, `History`, `Preferences`
and the rest, and found them at the next launch.

**Links count.** The comparison is made with symbolic links resolved: a
root under `FileManager.temporaryDirectory` (`/var/folders/…`, a link to
`/private/var/folders/…`) refused every `<root>/Profile-<id>` built from
it, with the same silent fall-back. CefKit builds profile paths from
`realpath` of the root. (`URL.resolvingSymlinksInPath()` does not help:
it keeps `/var`.)

**The global context.** A `cache_path` other than the root itself is
ignored for the global context: with `<root>/Custom` the directory was
created and stayed empty, and the default profile lived in
`<root>/Default`. CefKit therefore no longer has a `cacheDirectory`
option; the default profile is always `<root>/Default`.

**Creation while loading.** Chromium creates a disk profile
asynchronously; `on_request_context_initialized` reports it, 0.1–0.3 s
after `cef_request_context_create_context` the first time, less once its
directory exists. Until then `cef_browser_host_create_browser_sync`
(windowed pages) fails, `cef_browser_view_create` gives a view whose
page never appears (a `CefWindow` stayed empty, its page
`.pending`), and preferences read `nil` and refuse writes; the
asynchronous `cef_browser_host_create_browser` (offscreen, Chrome's own
window) waits by itself. An in-memory profile, incognito or a fall-back,
is ready at once. CefKit waits for the callback before creating any
page on a new profile, then checks the context's `get_cache_path` and
the directory, so a fall-back becomes `CefError.profileUnavailable`.
SelfTest's `profileStorage` group creates pages on brand-new profiles
in each host, and runs two launches on one root to check what survives.

## System notifications at launch

Observed on 2026-11-14 with CEF 156.0.28 on macOS 27.2, from the unified
log (`usernoted`'s “Connection <bundle ID> with path …” lines) and with
`UNUserNotificationCenter` and `NSUserNotificationCenter` swizzled in
SelfTest, in launches that only open a page.

With Chromium's defaults, every launch, `.embedded` and `.chrome` alike,
connected the app's bundle and `<App> Helper (Alerts)` to `usernoted`
within a second of start-up, before any page used notifications: Chromium
gets `NSUserNotificationCenter.defaultUserNotificationCenter` in the
browser process and starts the Alerts helper (for about 70 ms) as it sets
up system notifications for the default profile. At an app's first
launch that is what shows two “would like to send notifications”
banners. What stops it:

| Change | App connects | Alerts helper starts | Web notifications |
|---|---|---|---|
| None | Yes | Yes | Through Notification Center |
| `--disable-features=SystemNotifications` | No | No | Shown, in Chromium's own popups (`onshow` fires, permission `granted`) |
| `--disable-features=NativeNotifications` | No | No | The same |
| `--disable-notifications` | Yes | Yes | `Notification` is undefined |
| `LazyKeyedServiceInstantiation` features on | Yes | Yes | — |

CefKit disables `SystemNotifications` unless
`services.systemNotifications` is `.automatic`. No switch was found that
keeps system notifications and defers the authorization request until a
page shows one.

Other prompts, from `tccd`, `locationd` and `mDNSResponder` in the same
launches: TCC saw only preflights (camera and microphone in both presets,
Input Monitoring in `.chrome`), which never prompt; `locationd` registered
a location client of the app's, with no authorization request; nobody
browsed for Bonjour services, so Local Network was not asked for; there
was no Bluetooth request. The keychain is the mock keychain in ad hoc
builds.

## Building with SwiftPM and with Xcode: one tool, two front ends

Measured and decided on 2026-11-14 with Xcode 27.2 and Swift 6.4, by
setting up a new app each way from scratch (an `swift package init` app,
and a SwiftUI app project as Xcode 27's template makes it, both depending
on a local CefSwift).

**What each track needed before.** SwiftPM: seven steps (init, platforms
and dependency in Package.swift, the app, `cef bundle` with its two
`--allow-…` options, open, `.gitignore`), one surprise (`swift run` cannot
start Chromium) and one wrong hint (the bundle's "check it with" line left
out the options `cef doctor` needs). Xcode: the build succeeded and the app
stopped at launch with `CefError.frameworkNotFound`, whose fix named
`swift package cef bundle`. Nothing described the Xcode track beyond "build
the same two products with the same link order"; making it work by hand
meant downloading and converting CEF, linking the helper as the plugin
does, writing five helper apps and their Info.plists, signing inside out,
and finding out, one launch at a time, that:

- Xcode's template turns on App Sandbox, in which Chromium stops at launch
  (`bootstrap_check_in …MachPortRendezvousServer…: Permission denied`;
  [bundling](bundling.md#app-sandbox));
- the template's User Script Sandboxing keeps a Run Script phase from
  reading anything it did not declare or writing into the app;
- Release builds are universal by default, and a CEF distribution has one
  architecture;
- Xcode turns the hardened runtime off for ad hoc Debug builds but keeps
  it for Release, where library validation refuses an ad hoc framework (and
  Xcode's own `.debug.dylib`, had the Debug build kept it);
- Xcode signs the app last, so the parts inside must be signed before, in
  a phase after Xcode's own; and Xcode's resource bundles
  (`CefSwift_CefKit.bundle`, with an Info.plist and no code) are sealed by
  the app's signature, not signed on their own.

What worked without help: Xcode builds the package, copies its resource
bundles to `Contents/Resources`, where `Bundle.module` finds them, and the
Debug build's `.debug.dylib` and `__preview.dylib` do not disturb the
helpers, whose names derive from `EXECUTABLE_NAME`.

**Where the shared logic lives.** It was Swift in the command plugin, which
only SwiftPM can run. The options:

| Option | For | Against | Chosen |
|---|---|---|---|
| An executable tool target that the plugin and an Xcode Run Script phase both run | One implementation; the convention of SwiftLint, swift-format and DocC (a plugin over a tool); testable as a library target | The Xcode phase builds the tool with SwiftPM once per derived-data folder (about a minute) | Yes: `CefBundling` (library) and `cefswift` (tool) |
| A SwiftPM build tool plugin on the app target | Xcode runs it with no script | A build tool plugin writes only into its own work directory; its outputs become sources or resources (`Contents/Resources`), never `Contents/Frameworks`, and it runs before the app is linked and signed. It cannot add helper apps to the app or sign them, in Xcode 27 as before | No |
| An Xcode command plugin (XcodeProjectPlugin) | Runs from Xcode's menu | Manual, not part of a build | No |
| Helper apps as Xcode targets | Xcode signs and embeds them | Five targets, Info.plists and Copy Files phases in every app project; helper names follow the app's, so they cannot come with the package | No |
| Prebuilt helpers shipped in a framework or XCFramework | Xcode embeds them | Chromium finds helpers as `<executable> Helper (…)` in the app's `Contents/Frameworks`, their bundle identifiers follow the app's, and they must carry the app's signature for library validation, while Embed & Sign signs the framework, not the apps inside it | No |
| CEF as an XCFramework binary target (proposed separately) | Xcode embeds, signs and links the framework itself; universal builds | Needs a release asset per CEF version; does not cover the helpers | The seam: `CEF_EMBED_FRAMEWORK = NO` |

The phase's script builds the tool and runs `cefswift embed`, which reads
Xcode's build settings from its environment, as Xcode's own tools do; the
plugin runs `cefswift bundle` with the facts only it has (the product's
build products, from the package graph). Both then use `CefEmbedder` for
the framework, startup library and helpers, `DistributionPlan` for
Info.plists and entitlements, the same signer, and `cef doctor`'s checks;
the phase reports those as `error:` and `warning:` lines, with
`file:line:` for a `cefapp.json` key, which Xcode puts in its Issue
navigator.

**Settings: each track's own place.** Xcode has a build setting for most of
what `cefapp.json` holds (bundle identifier, version, signing, hardened
runtime, entitlements, usage descriptions); the phase reads those, and adds
`CEF_…` settings, each named after the `cefapp.json` key it matches, for
what only CefSwift has (locale packs, SwiftShader, capabilities, helper
entitlements, the CEF cache). The app's entitlements stay Xcode's: the
phase derives the helpers' from them (get-task-allow, camera, microphone)
rather than asking for them twice, and stops the build, naming the
setting, when one the plan needs is missing. A project built both ways
points `CEF_APP_CONFIG` at its `cefapp.json`.

**Conventions followed.** Apple's guidance for nested code: sign inside out,
each item before what contains it, never with `--deep`; nested helpers in
`Contents/Frameworks` (as Chrome's are) with their own bundle identifiers
and `LSUIElement`; the app's signature last, by Xcode in Xcode. Sparkle
ships its helpers (Autoupdate, its XPC services) generic and signed inside
its framework; Chromium's cannot be generic, since their names, identifiers
and entitlements follow the app's. Electron's and
swift-bundler's packagers assemble the bundle outside Xcode, as `cef
bundle` does for SwiftPM. Helpers of an App Sandbox app would take
`com.apple.security.inherit`; the App Sandbox is not supported with
official CEF builds, so both tracks refuse it instead.

**Previews.** Xcode's previews run the app's code in a process of Xcode's;
Chromium cannot start its helpers there. `CefSwiftApp` skips Chromium when
`XCODE_RUNNING_FOR_PREVIEWS` is 1, and `CefWebView` shows a placeholder
while the runtime has not started, so a view with a web view previews
without crashing. Checked by launching the Debug build of the Xcode example
with that variable set: it stays up with its window and no helper
processes. Xcode's preview canvas itself was not exercised: it has no
command-line entry point.

**Cost.** The Xcode example (`Scripts/check-xcode-example.sh`: Debug and
Release builds, archive, export, three smoke launches, `cef doctor`) took
156 to 159 s in three runs from clean derived data on an M3, including Xcode's own
build of CefSwift twice (build and archive); an incremental build of the
example takes 3.7 s, of which the phase is 2.0 s, most of it `cef doctor`'s
checks: it skips SwiftPM when the tool and helper are newer than their
sources, since SwiftPM's own checks (three builds, each with its own linker flags,
and their `--show-bin-path`) took 15.7 s to find nothing to do.

## The framework as a binary target

**Measured and not used.** Pull request #27, ported as the first version
of #41, made CEF a SwiftPM binary target: both architectures' minimal
distributions merged into one XCFramework zip (`lipo -create` of each
Mach-O file, everything else unchanged), hosted as a GitHub release asset
and pinned by checksum, so SwiftPM and Xcode would fetch it while
resolving the package. Measured with CEF 158.0.6 on an M3:

| | CEF's distributions (kept) | XCFramework binary target (not used) |
|---|---|---|
| Download for an arm64 build | 141 MB | 278 MB (both architectures, always) |
| Download for an x86_64 build | 149 MB | 278 MB |
| Download for a universal build | 290 MB | 278 MB |
| An arm64-only zip, same packaging | – | 154 MB |
| Hosting | CEF's CDN | A release asset per CEF version, never deleted once a tag pins it |
| `Minimal.app`, arm64 | 306,148 KiB | 306,136 KiB, the same files |

What decided it:

- **A binary target cannot be conditioned on architecture.** Its
  conditions are platforms, so a package cannot fetch only the slices a
  build targets; and SwiftPM fetches every remote binary target of every
  package in the graph when it resolves it, whether or not a product being
  built uses it (a fixture whose unused binary target named a missing
  asset failed `swift build` of an unrelated product with
  `badResponseStatusCode(404)`). Every dependent, a library-only one
  included, would download 278 MB, about twice what a one-architecture
  build needs.
- **CEF's own archives are as small, and already pinned.** The arm64
  distribution, `.tar.bz2`, is 141 MB against 154 MB for the arm64
  framework alone as a zip, and `CEF_VERSION.json` already pins each
  archive's size and SHA-1, so per-architecture fetches need no hosting
  and no one-way release asset.
- What the binary target did offer, Xcode embedding the framework itself
  and a cache shared by every project, is not needed by the Xcode phase,
  which embeds and signs the framework either way.

So both tracks fetch CEF's distribution for each architecture they build
for, and merge the two for a universal build
([Architectures](bundling.md#architectures)). The merge is the same one
the XCFramework packaging did, with the same checks. Measured on the same Mac:

| `cef bundle --product Minimal` | Downloads | Time | App |
|---|---|---|---|
| arm64, empty cache | arm64 (141 MB) | 198 s | 306,136 KiB, arm64 |
| `--architectures universal` after it | x86_64 only (149 MB), then a 3.2 s merge | 497 s, most of it compiling for x86_64 | 592,916 KiB, both |
| `--architectures x86_64` after it | Nothing | 150 s | 322,212 KiB, x86_64 |
| arm64 again | Nothing | 32 s | 306,136 KiB |

The Xcode phase, driven with an Xcode build's environment and an empty
cache: a Debug build (`ONLY_ACTIVE_ARCH`, `ARCHS` for both) fetched arm64
alone and took 365 s, most of it building `cefswift` and the helper; an
archive for both then fetched only x86_64, merged, and made a universal
helper and framework in 177 s. The universal app runs natively, and under
Rosetta (`arch -x86_64`) with its browser process in x86_64 and some
helpers natively; the x86_64 app runs entirely under Rosetta. Each loaded
its page and quit cleanly. Timings were taken with other builds running.

## Request filter matching

A profile's request filter is consulted for every request of every page
in the profile. `-benchmark filters` loads a page that fetches 500 small
responses through a scheme handler, in a profile with no filter, with a
filter that wants every request, and with one whose hosts no request
matches, alternating four times each. CefKit's own time on Chromium's IO
thread per request (`CefDiagnostics`), on an M3 MacBook Air:

| Profile filter | `get_resource_request_handler` (lock, type and address test) | `on_before_resource_load` around the filter | The filter's closure | 500 fetches, as the page timed them |
|---|---|---|---|---|
| None | 0.01 µs (0.10 µs in the first run) | — | — | 68–80 ms |
| Wants every request, allows it | 1.76–1.95 µs | 4.97–5.43 µs | 0.18–0.21 µs | 72–82 ms |
| Hosts no request matches | 0.26–0.29 µs | — | — | 66–74 ms |

A filter that wants a request costs about 7 µs of IO-thread time: a
handler and a cookie filter allocated for the request, and the request's
address, method, referrer, first party and frame read into Swift values.
A filter whose declarative match rules a request out costs a quarter of a
microsecond, an address read and tested in C, and the request never
reaches Swift values. The page's own timing does not move measurably:
Chromium's work for 500 requests dominates.


## System media decoders: a sandboxed service, FLAC and native functions

`services.systemMediaDecoders = .audio`
([guide](guide.md#system-media-decoders)) decodes pages' AAC, ALAC, AC-3
and E-AC-3 with AudioToolbox. Measured with CEF 158.0.6 on macOS 27.2.1,
an Apple M2, in the Compat example, on a machine shared with other builds
(load average 10 to 105), so the times are upper bounds.

**Where decoding runs.**

| Place | Result |
|---|---|
| The renderer | Closed: Chromium's sandbox refuses the decoder, `AudioConverterNew` returns `'fmt?'`. |
| The browser process (#28) | Works, but the page's audio is parsed in the one process with no sandbox at all. |
| An XPC service in the App Sandbox (`<App> Media.xpc`), chosen | Works with no entitlement besides `com.apple.security.app-sandbox`. The first append, which starts the service, took 4.6 s here; later one-second fragments took 16 to 19 ms each, the service's decode and the two copies included. Playing a 30-second AAC file used 0.93, 1.00 and 1.44 s of CPU per 15 s across every process of the app and the service; the same audio as a native FLAC file 0.52, 0.99 and 1.29 s; the idle page 0.22 to 1.06 s. |

**What Chromium gets.** The service writes FLAC in fragmented MP4 itself,
in Swift, rather than handing PCM to the renderer for JavaScript to wrap as
#28 did: the decoder writes planar big-endian samples, which are FLAC's
verbatim subframes byte for byte, so the FLAC is one copy of the decoded
audio, and the renderer appends the service's answer in one native
`appendBuffer`. A page's append then fires one `updatestart`, `update` and
`updateend`, as natively, which a wrapper `SourceBuffer` (#28's) could
only imitate; `addSourceBuffer` returns Chromium's own buffer, so
`sourceBuffers`, `instanceof` and identity checks hold.

**How the replacements look.** CEF's `cef_v8_value_create_function` makes a
native function whose `toString` is `function name() { [native code] }`;
calling the JavaScript implementation with `set_rethrow_exceptions` passes
its exceptions to the caller untouched (`TypeError: Illegal invocation`,
Chromium's `InvalidStateError` messages). Measured: the 14 replaced
functions print as native code with the originals' `name` and `length`.
They differ in two ways CEF cannot change: they have an own, non-configurable
`prototype` (`delete` returns `false`) and they can be called with `new`.
The alternatives were worse: a `Proxy` of the original prints
`function () { [native code] }`, without the name, and patching
`Function.prototype.toString` is itself a replaced native.

**Lossless at any depth.** AAC and Dolby decode to 16-bit FLAC; ALAC keeps
24 bits when its source had more than 16. A 16-bit ALAC file decodes to
exactly its input samples (unit test), and 5.1 AAC plays each channel in
FLAC's place: 498, 750, 1002, 64, 1248 and 1500 Hz heard for 500, 750,
1000, 62.5, 1250 and 1500 Hz written (the analyser's bins are 5.9 Hz wide).

<a id="system-video-decoders-measured-not-built"></a>

## System video decoders: the routes measured

CEF's official builds cannot decode H.264 or HEVC, and unlike AAC
([System media decoders](guide.md#system-media-decoders)) there is no
lossless, cheap format Chromium does decode that a decoded video frame can
be rewritten into. These are the routes measured with CEF 158.0.6 on
macOS 27.2.1, an Apple M2, by pages run in the Compat example
(`-printValue`). `services.systemMediaDecoders = .video` builds the
second, re-encoding ([below](#the-re-encoding-route-built)); SelfTest's
`videoRoutes` group checks the facts the table rests on against each CEF
update.

| Route | What it keeps | Result |
|---|---|---|
| WebCodecs `VideoDecoder` with `avc1` or `hvc1` | Everything: the page decodes in Chromium's sandboxed GPU process | Closed: `isConfigSupported` is `false` for `avc1.640028`, `avc1.42E01E`, `hvc1.1.6.L120.90` and `hev1.1.6.L93.B0`; `true` for `vp09.00.10.08` and `av01.0.04M.08`. CEF's build leaves H.264 and HEVC out (`proprietary_codecs`), WebCodecs' decoders included. (WebCodecs *encodes* `avc1.640028` through VideoToolbox; that does not help a page that must decode.) |
| Decode in the media service (VideoToolbox), re-encode to VP9 or AV1 in the renderer (WebCodecs, libvpx/libaom in software), append that to a native `SourceBuffer` | Everything the element does: clock, `buffered`, seeking, full screen, picture in picture, `drawImage`, `requestVideoFrameCallback`; page content above the video stays above it | Built, as `.video`: WebCodecs in real-time mode at 4 Mb/s encoded 1280×720 at 239–256 frames a second (VP9), 200–259 (VP8), 225 (AV1), and 1920×1080 at 170–187 (VP9), 55–111 (VP8), on synthetic frames, with the machine idle (load average 3); with its load at 30–45 the same runs gave 2 to 31. A 30 fps 1080p stream would spend about a sixth of the encoder's real-time capacity, every frame crosses two processes uncompressed (1080p NV12 is 3.1 MB, 93 MB/s at 30 fps), and the picture is lossy a second time at the bitrate the shim picks. See [The re-encoding route, built](#the-re-encoding-route-built). |
| `MediaStream` (`srcObject`) from decoded frames, or WebRTC's H.264 decoder | The element's picture | Closed, as #28 found: a `MediaStream` replaces the element's clock, `buffered`, `duration` and seeking with a live stream's, which hls.js, Shaka and dash.js rely on; CEF lists no H.264 in `RTCRtpSender.getCapabilities`, and Blink refuses an encoded frame whose `payloadType` changed (0 of 300 frames decoded). |
| Native layer over the element: decode in the media service, present in an `AVSampleBufferDisplayLayer` the app positions over the element's rectangle, timed by the element's clock; a black VP9 track of the same timeline in the element keeps its clock, `buffered` and size | The element's clock and events, and hardware decoding at about the cost of native playback | Not built. It shows the video, but over the page: whatever the page draws above the video — the player's controls, subtitles, an ad overlay — is hidden under the layer, the element itself shows black in full screen, picture in picture, `drawImage` and `requestVideoFrameCallback`, and clipping (`overflow`, `border-radius`, transforms, `clip-path`) is the page's to know and the app's to mimic. Chromium has no hole-punching for an embedder (its `VideoHoleFrame` is for Android and Cast), and a transparent video track still leaves the player's own background above a layer underneath. |

What the overlay route would need, measured as far as it goes:

- **A placeholder track.** WebCodecs encodes one black 1920×1080 VP9 key
  frame in 965 bytes, and MSE accepts `video/mp4; codecs="vp09.00.10.08"`;
  one such sample a GOP would give the element a real video track with the
  source's size and timeline at one decode a second.
- **The clock.** `currentTime` read at each animation frame against the
  page's clock is what the layer's timebase would follow; the app would
  get it in a process message, a 0.13 ms round trip floor
  ([Service calls](#service-calls-measured)), and set the timebase rate
  from `playbackRate`.
- **Decoding outside the app.** The media service would decode with
  `VTDecompressionSession` and hand frames to the app as `IOSurface`s
  (`IOSurfaceCreateXPCObject`) without a copy; the app would only display
  them. Not measured: whether VideoToolbox's hardware decoder opens in the
  App Sandbox service as AudioToolbox does.

### The re-encoding route, built

`services.systemMediaDecoders = .video`
([guide](guide.md#system-media-decoders)) hands Chromium VP9 in place of
H.264 and HEVC where the [direct route](#the-direct-route-measured)
cannot apply: elements with native controls, and MediaSource pages that
asked about VP8, VP9 or AV1. Measured on 2026-11-29 with CEF 158.0.6, macOS 27.2.1, an
Apple M2 with 8 GB, on a machine shared with other builds (load average 3
to 6).

```text
renderer (MediaShim)   demux MP4 (avcC/hvcC, samples)                      wire payload
  │  cefswift.media.decodeVideo, ≤ 24 MB of frames a request
browser                relays the packets; copies each IOSurface once      shared memory to the renderer
  │  decodeVideo(…) → [IOSurface]                                          XPC, no copy
<App> Media.xpc        VTDecompressionSession, hardware, NV12 video range  App Sandbox
renderer               VideoFrame (transfer) → VideoEncoder vp09 realtime → fMP4 → native appendBuffer
```

**Which codec to hand Chromium.** VideoToolbox on this Mac encodes H.264,
HEVC and ProRes in hardware and nothing Chromium decodes
(`VTCopyVideoEncoderList`), and decodes neither VP9 nor AV1 in hardware,
so the second encode is Chromium's, in software. Encoding 300 frames of
1920×1080 at a paced 30 a second with WebCodecs in real-time mode (a
scrolling texture, harder than the clips below) took, in the renderer:

| Codec | CPU for 10 s | Bitrate it made |
|---|---|---|
| VP9, 6 Mb/s asked, chosen | 10.1 s | 5.8 Mb/s |
| VP9, 3 Mb/s | 8.8 s | 3.9 Mb/s |
| VP9, 12 Mb/s | 14.1 s | 9.0 Mb/s |
| AV1 (`av01.0.08M.08`), 6 Mb/s | 9.6 s | 3.6 Mb/s |
| VP8, 6 Mb/s | 32.1 s | 6.0 Mb/s |

AV1 encodes for about VP9's cost, but decoding it costs more: the same
clip as native AV1 (dav1d) took 4.2 s of renderer CPU per 16 s of playback,
as native VP9 1.3 to 1.4 s. VP9 at 0.1 bit a pixel a frame (6 Mb/s at
1080p30, clamped to 1.5–40 Mb/s) is what `.video` uses.

**Where the time goes.** Per process over 16 s of the H.264 clip below:
renderer 10.6 to 11.6 s (the VP9 encode, Chromium's VP9 decode, the
shim), browser process 0.8 to 1.4 s (one copy of each frame, 93 MB/s at
1080p30), GPU process 0.7 to 1.3 s, media service 0.10 to 0.13 s: the
decode is in hardware, also in the sandboxed service. The same clip as
native VP9 without the shim: renderer 1.3 s, browser process 0.8 to 1.1 s,
GPU process 1.1 to 1.6 s.

**Against WebKit.** A 30-second 1920×1080 clip at 30 fps (a scrolling
texture, a gradient, a moving square; H.264 High at 8 Mb/s or HEVC Main at
5 Mb/s, with AAC; made with AVFoundation), played by `<video src>` from a
local HTTP server for 25 s after its first frame, in the Compat example
(windowed) and in a `WKWebView`, three alternating runs each, median and
range. CPU is every process of the engine (the app, its helpers or WebKit's
WebContent, GPU and Networking processes, and the media service) from 6 s
to about 24 s after launch; energy impact is `top`'s `POWER` column summed
over those processes (`powermetrics` needs root, which this machine's
account does not have); memory is `footprint`'s `phys_footprint` summed.

| | Chromium, `.video`, H.264 | WebKit, H.264 | Chromium, `.video`, HEVC | WebKit, HEVC |
|---|---|---|---|---|
| CPU, % of one core | 82 (81–101) | 11 (11–12) | 82 (79–89) | 15 (10–15) |
| Energy impact | 77 (70–91) | 9.7 (4.8–10.4) | 87 (74–103) | 12.8 (6.3–13.9) |
| Memory | 559 MB (547–582) | 152 MB | 537 MB (537–564) | 151 MB |
| First frame after `src` | 577 ms (577–696) | 254 ms (229–304) | 596 ms (571–642) | 266 ms (221–275) |
| Frames dropped | 0 of 729 | 0 of 721 | 0 of 713 | 0 of 716 |
| Frame shown against the clock | −2.6 ms (−13 to +12) | 0.0 ms (±1) | −4.3 ms (−7 to +7) | −0.1 ms (±1) |
| Frame number read back | the clock's frame | the clock's frame | within one frame | the clock's frame |

Native VP9 of the same clip in Chromium, for scale: 12 to 25 % CPU, 265 MB,
first frame in 290 to 310 ms. "Frame shown against the clock" is the
frame's `mediaTime` less the element's clock at its `expectedDisplayTime`
(`requestVideoFrameCallback`); both engines drive the clock from the
audio, so it is the picture's offset from the sound. The frame number is
read from the picture (a row of blocks) every 15 frames.

So the route works and keeps up, at about seven times WebKit's CPU and
three and a half times its memory. Most of the memory is the renderer
(300 MB against 100 MB for native VP9): libvpx's encoder at 1080p and the
frames in flight. Two things the numbers decided:

- **Frames leave a request in presentation order but are encoded after
  every sample that shows earlier has been decoded.** With B-frames a
  request of eight frames can end before a frame that shows inside it; a
  first version encoded each request on its own and lost one frame in
  eight at batch boundaries (609 of 729 frames). Holding a frame until no
  sample left to decode shows before it made it 729 of 729.
- **The service keeps the last four replies' surfaces out of the
  decoder's pool.** With two, the browser process's copy took 9.9 s of CPU
  per 16 s instead of 1.0 s.

The renderer frees each frame's 3 MB as soon as the encoder has it
(`VideoFrame`'s `transfer`, then `ArrayBuffer.prototype.transfer(0)`),
which took the renderer from 414 to 300 MB.

**Seeking and start.** A file's first chunk is half a second, so the
first frame waits for one hardware decode and one encode of fifteen frames;
later chunks are two seconds, kept up to eight seconds ahead and ten
behind. A seek outside what is buffered starts at the key frame before
the target. Not measured: quality against the source (the second encode
is lossy, at the bitrate above); 4K, where 0.1 bit a pixel is 25 Mb/s
and the encoder has four times the pixels; MSE players under
adaptive switching, where each new initialization segment starts a new
decoder and encoder.

### The direct route, measured

Since 2026-11-29 `.video` does not encode again where it can avoid it. An
element without native controls shows the service's frames itself: the
renderer wraps each in a `VideoFrame` and writes it to a
`MediaStreamTrackGenerator`, the element's `srcObject`. A clock element of
the shim's, never in the document, plays the media: the AAC as FLAC, and in
place of the video a placeholder VP9 track of 64×64 black key frames at the
source's times, so its clock, `buffered`, seeking and events are
Chromium's. The page's element answers for the clock element (time,
duration, `paused`, `buffered`, `readyState`, `play()`, `pause()`, the
media events, Web Audio's `createMediaElementSource`), and at each
animation frame the frame the clock will be at when it reaches the screen
is written. The lead is corrected from `requestVideoFrameCallback`'s
display times (60 ms to start with); since, a worker writes the frames
([Frames as IOSurfaces, measured](#frames-as-iosurfaces-measured),
"Timing"). Frames are decoded half a second ahead; compressed samples are kept by time and decoded from the key frame
before a seek.

Measured as the table above, three alternating runs on a quieter machine
(load average 1.6 to 3.5), median and range:

| | Direct, H.264 | WebKit, H.264 | Direct, HEVC | WebKit, HEVC |
|---|---|---|---|---|
| CPU, % of one core | 37 (37–38) | 16 (16–17) | 39 (37–39) | 16 (16) |
| Energy impact | 34.5 (32–35) | 14.0 (13–15) | 34.2 (32–35) | 14.1 (13.5–15) |
| Memory | 325 MB (315–326) | 148 MB | 323 MB (304–326) | 145 MB |
| First frame after `src` | 269 ms (266–301) | 152 ms (151–216) | 278 ms (220–294) | 190 ms (181–196) |
| Frames dropped | 0 of 747 | 0 of 721 | 0 of 747 | 0 of 717 |
| Picture against the clock, 5th to 95th percentile | −8 to +29 ms | −0.9 to +0.7 ms | −24 to +31 ms | −0.9 to +0.7 ms |
| Frames within ±20 ms | 76–96 % | 100 % | 71–97 % | 100 % |

Against the VP9 route (82 % of a core, 550 MB, first frame in 0.6 s) it
takes less than half the CPU and 60 % of the memory, with no second lossy
encode. Against WebKit it takes 2.3 to 2.4 times the CPU and energy and
2.2 times the memory: the frames still cross three processes uncompressed
(the service's IOSurface, the browser process's copy into shared memory,
the renderer's ArrayBuffer, then the upload to the GPU), 93 MB/s at
1080p30, where WebKit shows the decoder's IOSurface as it is (the
browser process's copy is gone since: [Frames as IOSurfaces,
measured](#frames-as-iosurfaces-measured)). Per 16 s:
renderer 2.3 to 3.0 s, browser process 1.3 to 1.8 s, GPU process 0.9 to
1.3 s, the media service 0.1 s. The mean offset is under a millisecond;
the spread is the display's: 30 frames a second on a 60 Hz display, timed
from animation frames, put some frames a refresh early or late, where
WebKit presents each frame at its time.

Two things did not work:

- An ArrayBuffer over the message's shared memory, to save the renderer's
  copy: `cef_v8_value_create_array_buffer` always returns null with V8's
  sandbox, which CEF 158 has on.
- On a loaded machine (another build running, 2 GB of swap in use), 5 of
  11 launches ran in a second mode: browser process 10 to 11 s and
  renderer 8 s per 16 s, GPU process half its usual, with the same work
  done (113 decode requests, 900 frames written). Not explained then; it
  did not happen in the runs of the table. The instructions each process
  retires do not change between the modes (see [Frames as IOSurfaces,
  measured](#frames-as-iosurfaces-measured)): it is the same work at a
  lower clock or on the efficiency cores.

What a page can tell, beyond the VP9 route's list: the forwarded media
events have `isTrusted` false; `captureStream()` on the element has no
audio track; picture in picture's own play and pause act on the element's
stream, not the clock (not tested); full screen was not tested. A
MediaSource takes the direct route only if the page has not asked
`isTypeSupported` or `decodingInfo` about VP8, VP9 or AV1 first (such a
page may well choose them, and they stay native); otherwise, and for
elements with native `controls`, video takes the VP9 route.
`CEFSWIFT_DIRECT_VIDEO=0` in the app's environment sends all of it there.

The other routes looked at for this:

- **WebCodecs' hardware encoders.** `VideoEncoder.isConfigSupported` with
  `hardwareAcceleration: 'prefer-hardware'` says yes for `avc1.640028`
  (VideoToolbox) and no for HEVC, VP9 and AV1; an H.264 re-encode is no
  use, since Chromium decodes no `avc1` (`MediaSource.isTypeSupported` and
  `VideoDecoder.isConfigSupported` are false). Dropped.
- **A cheaper VP9.** WebCodecs exposes no speed setting (`cpu-used`); real
  time is already libvpx's fastest. Halving the bitrate saved 13 % of the
  encode (the table in "Which codec"); key frames already follow the
  source's; dropping frames would drop frames. Not pursued: the direct
  route costs less than half.

### Frames as IOSurfaces, measured

Since 2026-11-29 the browser process copies no pixels, the renderer
copies each frame once, when it shows it, and a worker writes the frames
at their refresh. Measured on 2026-11-29 with CEF 158.0.6 on macOS
27.2.1, an Apple M2 with 8 GB, with Chromium's message loop (the default
since then), on a machine shared with other builds and benchmarks (load
average 1.2 to 24): the 1080p30 clips of the tables above, played by
`bench.html` for 22 s after the first frame, each process's counters
from 6 s to 22 s after launch, footprint at 14 s. "Before" is the direct
route as first built (the table above's code). Medians of sixteen
runs after, seven before, four of WebKit, interleaved; HEVC one each.

**Instructions, not CPU time.** On this machine the CPU time of a run
moved by up to half from one launch to the next with the same work done
(14 to 47 % of a core for the same build): a run on the efficiency
cores, or at a lower clock, takes longer for the same instructions. That
is the "second mode" above. The instructions each process retires
(`proc_pid_rusage`, `ri_instructions`) stayed within about a tenth from
run to run, so they are the measure here, in millions a second.

| H.264 | Before | After | WebKit |
|---|---|---|---|
| Instructions, millions a second, all processes | 660 (618–746) | 415 (367–458, one run at load 24: 629) | 370 (358–372) |
| browser process (WebKit: the app) | 186 | 81 | 29 |
| renderer | 333 | 221 | |
| GPU process | 103 | 75 | |
| network, audio and media service | 37 | 37 | |
| WebKit's WebContent, GPU and Networking | | | 341 |
| Memory | 342 MB (323–358) | 320 MB (306–356) | 149 MB |
| of it the renderer's | 109 MB | 79 MB | |
| First frame after `src` | 383 ms (288–1152) | 134 ms (116–382) | 252 ms (157–379) |
| Frames dropped | 0 | 0 | 0 |
| Frame number read back | the clock's frame | the clock's frame | the clock's frame |
| Frames within ±20 ms of the clock, each run | 69, 77, 80, 88, 90, 91, 96 % | 100 % in 14 runs; 81 and 96 % | 100 % |
| Picture against the clock, each run's mean | 0 ms | −14 to +7 ms | 0 ms |

HEVC: 660, 374 and 362 million instructions a second, 346, 343 and
143 MB, first frame in 349, 160 and 256 ms, 90, 100 and 100 % of frames
within ±20 ms. The VP9 route (`CEFSWIFT_DIRECT_VIDEO=0`, measured before
the worker) changed little, its renderer's encode being most of it:
6,448 and 6,295 million instructions a second (95 and 94 % of a core),
559 and 567 MB. An idle page, before Chromium's loop was the default:
63 to 140 million instructions a second in this app (most of it CEF's
external pump in the browser process), 18 in WebKit; 165 to 183 MB
against 68 to 71.

Chrome for Testing 158.0.8127.88, which decodes H.264 itself (in its GPU
process), was to be the scale for Chrome's own builds; launched from this
harness its pages did not play (its child processes could not reach its
Mach port rendezvous), so it has no row.

**Timing.** Before, each animation frame wrote the frame the clock would
be at when it reached the screen, by a lead steered from the frames'
error. Two things put a frame a refresh early or late, in 4 to 31 % of
frames a run. The lead cannot change the error but by a whole refresh,
so steering it walked the frames' phase onto a refresh boundary; and a
frame written on the page's main thread missed its refresh whenever the
page kept that thread busy (`bench.html` reads a frame back into a
canvas every fifteen). Now the renderer copies each frame into a
`VideoFrame` 150 ms ahead and hands it to a worker of the shim's, which
holds the generator's stream. The worker writes each frame halfway
between two refreshes (from the animation frames' times, which the main
thread sends it), at the time the clock reaches the frame less the
latency to the screen it measures, and each frame's slot follows the
last one's by the frames' spacing, so that the clock's jitter cannot
split neighbours across a refresh; a drift of more than three quarters
of a refresh moves the slots. Each run's picture then sits at a steady
offset from the sound within a refresh (−14 to +7 ms in these runs,
the picture late by at most 14 ms), where WebKit's is 0. Two runs of
sixteen still had frames a refresh off (19 and 4 % of them), not
explained. Writing at the
refresh nearest the frame's time from the main thread (no worker) gave
85 to 98 %; also steering the slots by the offset the page's element
reports, 71 to 100 %.

**What changed.**

- **The frame port.** XPC hands the browser process the decoder's
  IOSurfaces without a copy; the browser process used to copy each into
  the CEF message's shared memory (93 MB/s at 1080p30), and the renderer
  to copy it again into an ArrayBuffer. Now the surfaces go on to the
  renderer as Mach ports ([architecture](architecture.md#page-facing-features),
  "The frame port"), and the browser process does no more work than for
  an idle page.
- **Frames stay in the service until shown.** The renderer holds a
  decoded frame as its surface, marked in use so that the decoder's pool
  does not hand it out again, and copies it when the clock reaches it:
  the half second decoded ahead no longer sits in the renderer's heap.
  The copy goes into one ArrayBuffer kept for the purpose, from which the
  `VideoFrame` copies in turn; a new ArrayBuffer a frame, `transfer`red to
  the `VideoFrame`, took about 20 million more instructions a second in
  the renderer (its memory mapped and faulted in each time). The surfaces
  stay mapped between frames, as the pool hands out the same few again;
  looking each up afresh took about 20 million more.
- **One placeholder frame a group of pictures, for files.** The clock
  element's placeholder track had one tiny VP9 frame a video frame, and
  each cost the GPU process too (27 million instructions a second at 30
  fps). For a file, whose MediaSource is the shim's and never the page's,
  it now has one a group of pictures, as long as the group. A page's
  MediaSource keeps one a frame: its `buffered` after a `remove` that
  ends inside a group must stay what it was.
- **The first frame.** The first frame waited for the service's launch,
  VideoToolbox's first session in it (about 70 ms) and, on the service's
  one queue, the decode of the file's first ten seconds of audio. Now the
  shim asks for the service when a page sets a media file as a `src` or
  asks about a type it plays (`cefswift.media.prepare`), which starts it
  and opens a session; audio and video decode on a queue each; the first
  chunk of a file with video is half a second; and the first request
  after a start or seek is the key frame alone.

**Where it goes now.** The browser process's 81 million instructions a
second are about what it spends on an idle page (with CEF's external
pump, before Chromium's loop was the default, 51 to 112 million; WebKit's
idle page: 18 million for all its processes). Writing no frame at all to the element (decoding,
the clock element and the sound only) took the renderer 78 million and
the GPU process 39; copying the frames but not writing them, the renderer
180 (before the changes above). The rest is Chromium's own way with a
`MediaStreamTrackGenerator`'s frames: the renderer copies each into a
`GpuMemoryBuffer` on its worker threads, the GPU process composites it,
and the browser process draws the window's layer. A page's JavaScript has
no way to hand Chromium a frame already on the GPU, and CEF's API none to
hand it an IOSurface.

**What did not work, or was not used.**

- IOSurfaces looked up by a global identifier (`kIOSurfaceIsGlobal`,
  `IOSurfaceLookup`): the renderer's sandbox allows it and it saved as
  much as the frame port, but any process could then read a page's
  frames.
- Animation frames only when a frame is due, a timer in between: no
  change in any process. Writing half a refresh after each animation
  frame, from the main thread: no better.
- An `<audio>` element as the clock, which decodes no video at all: no
  better than one placeholder frame a group of pictures.
- Starting the service with the runtime: the first frame would no longer
  wait for its launch, but every app with the option would run it from
  launch; not done.

## Rewriting response bodies

`.rewriteResponse(_:)` installs a `cef_response_filter_t` only for a
response whose rewriter's `prepare` returns a rewrite; a rewriter that
returns `nil` installs none. `-benchmark rewrite` fetches a 64 MB
response and 200 small pages from the local server in a windowed page,
with no filter, a filter that allows, a rewriter that declines, one that
passes the body through (past `maximumLength`) and one that rewrites the
whole body (returning it unchanged), three runs each in alternation, on
an M2 on AC power with other builds running (2026-11-28, CEF 158.0.6).
The app process's peak footprint above where it started, and the 64 MB
fetch as the page timed it:

| Filter | 64 MB fetch | Peak footprint | App CPU |
|---|---|---|---|
| None | 69–130 ms | +0–5 MB | 387–564 ms |
| `.allow` | 48–78 ms | +1–3 MB | 304–558 ms |
| Rewriter declines (`nil`) | 66–70 ms | +1–3 MB | 416–550 ms |
| Body passes through the filter | 146–181 ms | +57–64 MB | 732–764 ms |
| Whole body rewritten | 240–253 ms | +90–135 MB | 788–815 ms |

Declining costs nothing measurable. A filter that only copies the body
through, holding at most 1 MB of its own, still adds about the body's
size to the browser process's peak footprint and doubles the fetch's
time: what CEF buffers around a response filter, not the rewriter. A
whole-body rewrite adds the body once more, as it must. So a rewriter
looks at `Content-Type` and `expectedContentLength` and declines media,
downloads and anything large, as the guide's example does; the 200 small
pages showed no difference beyond the run-to-run noise (148–750 ms).

Response headers are not rewritten. CEF hands them to
`get_resource_response_filter` and `on_resource_response` read-only. The
one route around that, a `cef_resource_handler_t` that fetches the
request itself with `cef_urlrequest_t` and answers with edited headers,
takes the response out of Chromium's network loader: CORS, the HTTP
cache, service workers and the cookie access filter would act on the
app's answer rather than the site's, and every byte would cross the IO
thread twice. It was not built.
