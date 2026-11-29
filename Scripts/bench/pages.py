"""The fixed page set of the browser benchmark (Scripts/bench/bench.py).

Sixteen pages, each served from a site of its own (`p1.localhost` …
`p16.localhost`, which macOS and every browser resolve to the loopback
address), so that each tab gets a renderer of its own as a page from a
different site would. The pages are generated from their index alone, so
every run, on every Mac, loads the same bytes.

A page is a static document of the kind people keep open (an article, a
table, a documentation page, a feed, a form, a dashboard): about 100 KB of
HTML, CSS and JavaScript that builds about 2,000 elements, keeps a data
model of about 2 MB in the JavaScript heap, and draws a canvas. Nothing
runs after load: no timers, animations or network requests, so a browser's
idle CPU is its own. With `bench.py --timers` each page also runs
TIMER_SCRIPT, timers of the kind background tabs keep, to measure how a
browser throttles them.

Each page reports two events to the server it came from with
`navigator.sendBeacon`: `load` (the window's load event) and `fcp` (first
contentful paint, which a hidden tab never reaches). Times are wall-clock
milliseconds since 1970 (`performance.timeOrigin` plus the entry's start
time), so the harness can subtract the moment it launched the browser.
"""

import random

COUNT = 16

KINDS = ["article", "table", "docs", "feed", "form", "dashboard", "gallery", "thread"]

WORDS = (
    "chromium swift render layer frame process tab memory window profile helper "
    "network cache paint script style module bridge scheme page view toolbar "
    "history bookmark session extension download search address origin site "
    "policy footprint launch signal thread queue buffer surface compositor"
).split()

BEACON_SCRIPT = """
(function () {
  var id = %(index)d;
  function send(event, t) {
    var body = JSON.stringify({page: id, run: location.search.slice(1), event: event, t: t,
                               ua: navigator.userAgent});
    if (!navigator.sendBeacon('/beacon', body)) {
      fetch('/beacon', {method: 'POST', body: body, keepalive: true});
    }
  }
  try {
    new PerformanceObserver(function (list) {
      list.getEntries().forEach(function (entry) {
        if (entry.name === 'first-contentful-paint') {
          send('fcp', performance.timeOrigin + entry.startTime);
        }
      });
    }).observe({type: 'paint', buffered: true});
  } catch (e) {}
  window.addEventListener('load', function () { send('load', Date.now()); });
})();
"""

APP_SCRIPT = """
(function () {
  // A data model kept alive, as a page's framework state would be.
  var rng = %(seed)d;
  function next() { rng = (rng * 1103515245 + 12345) %% 2147483648; return rng; }
  var words = %(words)s;
  window.model = [];
  for (var i = 0; i < 12000; i++) {
    window.model.push({
      id: i,
      title: words[next() %% words.length] + ' ' + words[next() %% words.length],
      score: next() %% 1000,
      tags: [words[next() %% words.length], words[next() %% words.length]],
      text: new Array(6).fill(0).map(function () { return words[next() %% words.length]; }).join(' ')
    });
  }
  // About 1,500 elements built by script, as a client-rendered list would be.
  var list = document.getElementById('generated');
  var fragment = document.createDocumentFragment();
  for (var j = 0; j < 300; j++) {
    var item = window.model[j * 7];
    var row = document.createElement('div');
    row.className = 'row';
    row.innerHTML = '<b>' + item.title + '</b> <span>' + item.score + '</span> <i>' +
      item.tags.join(', ') + '</i> <small>' + item.text + '</small>';
    fragment.appendChild(row);
  }
  list.appendChild(fragment);
  // A drawn chart.
  var canvas = document.getElementById('chart');
  var context = canvas.getContext('2d');
  context.fillStyle = '#f4f4f8';
  context.fillRect(0, 0, canvas.width, canvas.height);
  for (var k = 0; k < 120; k++) {
    context.fillStyle = 'hsl(' + (next() %% 360) + ', 60%%, 55%%)';
    var h = next() %% (canvas.height - 10);
    context.fillRect(k * 6, canvas.height - h, 5, h);
  }
})();
"""

STYLE = """
body { font: 15px/1.5 -apple-system, Helvetica, sans-serif; margin: 0; color: #222; background: #fff; }
header { background: hsl(%(hue)d, 45%%, 35%%); color: #fff; padding: 14px 28px; }
header nav a { color: #fff; margin-right: 14px; text-decoration: none; }
main { display: grid; grid-template-columns: 220px 1fr; gap: 24px; padding: 20px 28px; }
aside li { margin: 4px 0; }
.card { border: 1px solid #ddd; border-radius: 8px; padding: 12px 16px; margin: 0 0 12px; box-shadow: 0 1px 2px rgba(0,0,0,.06); }
.row { padding: 3px 0; border-bottom: 1px solid #eee; }
.row span { color: hsl(%(hue)d, 50%%, 40%%); }
table { border-collapse: collapse; width: 100%%; }
td, th { border: 1px solid #e4e4e4; padding: 3px 6px; text-align: left; }
canvas { width: 720px; height: 160px; border: 1px solid #ddd; }
"""


def sentence(rng: random.Random, length: int) -> str:
    text = " ".join(rng.choice(WORDS) for _ in range(length))
    return text[0].upper() + text[1:] + "."


def body(kind: str, rng: random.Random) -> str:
    parts = []
    if kind in ("article", "docs", "thread"):
        for section in range(18):
            parts.append(f"<h2>{sentence(rng, 4)[:-1]}</h2>")
            for _ in range(4):
                parts.append(f"<p>{' '.join(sentence(rng, 14) for _ in range(4))}</p>")
            if kind == "docs":
                parts.append("<pre><code>" + "\n".join(
                    f"let {rng.choice(WORDS)} = {rng.choice(WORDS)}.{rng.choice(WORDS)}({rng.randint(0, 99)})"
                    for _ in range(8)) + "</code></pre>")
    elif kind in ("table", "dashboard"):
        parts.append("<table><tr>" + "".join(f"<th>{w}</th>" for w in rng.sample(WORDS, 8)) + "</tr>")
        for _ in range(140):
            parts.append("<tr>" + "".join(f"<td>{rng.choice(WORDS)} {rng.randint(0, 9999)}</td>"
                                          for _ in range(8)) + "</tr>")
        parts.append("</table>")
    elif kind in ("feed", "gallery"):
        for _ in range(90):
            hue = rng.randint(0, 359)
            parts.append(
                f'<div class="card"><svg width="64" height="64" style="float:left;margin-right:12px">'
                f'<rect width="64" height="64" rx="10" fill="hsl({hue},55%,60%)"/>'
                f'<circle cx="32" cy="32" r="{rng.randint(8, 24)}" fill="hsl({(hue + 180) % 360},55%,70%)"/></svg>'
                f"<h3>{sentence(rng, 5)[:-1]}</h3><p>{sentence(rng, 26)}</p></div>")
    elif kind == "form":
        for _ in range(60):
            name = rng.choice(WORDS)
            parts.append(
                f'<div class="card"><label>{sentence(rng, 3)[:-1]} <input name="{name}" value="{rng.choice(WORDS)}">'
                f"</label> <select>{''.join(f'<option>{w}</option>' for w in rng.sample(WORDS, 6))}</select>"
                f"<p>{sentence(rng, 20)}</p></div>")
    return "\n".join(parts)


# With `--timers`: what many open tabs do in the background, polling and
# updating a clock. Every 50 ms an interval touches the data model and the
# DOM; every second a timeout chain re-renders a line; and an animation
# frame loop runs while the tab is visible. Browsers throttle all three in
# background tabs to different degrees, which is what this variant shows.
TIMER_SCRIPT = """
(function () {
  var model = window.model || [];
  var title = document.title;
  var clock = document.createElement('p');
  document.body.appendChild(clock);
  var n = 0;
  setInterval(function () {
    n++;
    var item = model.length ? model[n % model.length] : null;
    if (item) { item.ticks = (item.ticks || 0) + 1; }
    document.title = title + ' (' + (n % 10) + ')';
  }, 50);
  (function tick() {
    clock.textContent = new Date().toISOString();
    setTimeout(tick, 1000);
  })();
  (function frame() { n++; requestAnimationFrame(frame); })();
})();
"""


def page(index: int, timers: bool = False) -> str:
    """The HTML of page `index`, 1 to COUNT; `timers` adds TIMER_SCRIPT."""
    rng = random.Random(index)
    kind = KINDS[(index - 1) % len(KINDS)]
    hue = (index * 47) % 360
    title = f"Page {index}: {kind}"
    navigation = "".join(f'<a href="#">{w}</a>' for w in rng.sample(WORDS, 6))
    sidebar = "".join(f"<li>{sentence(rng, 3)[:-1]}</li>" for _ in range(40))
    # Inline padding script, standing in for a site's framework bundle:
    # parsed and compiled, mostly never run.
    library = "\n".join(
        f"function {rng.choice(WORDS)}_{i}(a, b) {{ return a {rng.choice('+-*')} b * {rng.randint(1, 99)}; }}"
        for i in range(1400))
    words_js = "[" + ",".join(f'"{w}"' for w in WORDS) + "]"
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<title>{title}</title>
<style>{STYLE % {"hue": hue}}</style>
<script>{BEACON_SCRIPT % {"index": index}}</script>
</head><body>
<header><h1>{title}</h1><nav>{navigation}</nav></header>
<main><aside><ul>{sidebar}</ul></aside>
<section><canvas id="chart" width="720" height="160"></canvas>
{body(kind, rng)}
<div id="generated"></div></section></main>
<script>{library}</script>
<script>{APP_SCRIPT % {"seed": index * 7919, "words": words_js}}</script>
{"<script>" + TIMER_SCRIPT + "</script>" if timers else ""}
</body></html>
"""


def url(index: int, port: int, run: str) -> str:
    """Page `index` on its own site; `run` comes back in its beacons."""
    return f"http://p{index}.localhost:{port}/?{run}"
