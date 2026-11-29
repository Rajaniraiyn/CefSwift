// Progressive files: an <audio> or <video> whose MP4 or ADTS source
// Chromium cannot play (system audio and, with video on, H.264 or HEVC
// video), and whose bytes the page could read itself (same origin, or
// cross-origin with `crossorigin` and CORS). The shim catches the
// element's "not supported" error before the page sees it, fetches the
// file in ranges as the playhead needs it, and plays it from a
// MediaSource of its own (media-file.js). `src` and `currentSrc` keep the
// page's address.
const takenOver = new WeakMap(); // element -> the page's URL
const takeovers = new WeakMap(); // element -> promise of the takeover's first append
replaceAccessor(HTMLMediaElement.prototype, 'src', function () {
  const url = takenOver.get(this);
  return url !== undefined ? url : apply(original.src.get, this, []);
}, function (value) {
  const route = routes.get(this);
  if (route) route.close();
  takenOver.delete(this); takeovers.delete(this);
  listenForErrors(this);
  if (mediaExtension.test(String(value))) prepareService();
  if (routeMediaSource(this, String(value))) return;
  return apply(original.src.set, this, [value]);
});
replaceAccessor(HTMLMediaElement.prototype, 'currentSrc', function () {
  const url = takenOver.get(this);
  return url !== undefined ? url : apply(original.currentSrc.get, this, []);
});

const mediaExtension = videoOn ? /\.(m4a|m4b|mp4|aac|m4v|mov)(\?|#|$)/i : /\.(m4a|m4b|mp4|aac)(\?|#|$)/i;
let redispatching = false;
// Starts playing `element` from the shim's MediaSource when its source,
// from `target` (the element or one of its <source> children), is one the
// shim plays and the page could read. Returns the takeover's promise, or
// null.
function takeOver(element, target) {
  let url, type = '';
  if (target instanceof HTMLSourceElement) {
    url = target.src; type = target.type;
  } else {
    url = apply(original.src.get, element, []) || apply(original.currentSrc.get, element, []);
    if (!element.error || element.error.code !== MediaError.MEDIA_ERR_SRC_NOT_SUPPORTED) return null;
  }
  if (takeovers.has(element)) return takeovers.get(element);
  if (!url || /^(blob|data|mediasource|mediastream):/i.test(url)) return null;
  if (type ? !canTakeOver(systemType(type, false)) : !mediaExtension.test(url)) return null;
  let parsed; try { parsed = new URL(url, document.baseURI); } catch (e) { return null; }
  if (!/^(https?|file):$/.test(parsed.protocol) && parsed.origin !== location.origin) return null;
  const sameOrigin = parsed.origin === location.origin;
  if (!sameOrigin && element.crossOrigin === null) return null; // the page could not read these bytes
  const takeover = playFile(element, parsed.href, sameOrigin);
  takeovers.set(element, takeover);
  takeover.catch(() => {
    const route = routes.get(element); if (route) route.close();
    takenOver.delete(element); takeovers.delete(element);
    redispatching = true; try { target.dispatchEvent(new Event('error')); } finally { redispatching = false; }
  });
  return takeover;
}
// The element's "not supported" error, caught before the page's own
// listeners: on the window for elements in the document, on the element
// for one that is not (`new Audio(url)`), once it has a source.
function caught(event) {
  if (redispatching) return;
  const target = event.target;
  const element = target instanceof HTMLSourceElement ? target.parentElement : target;
  if (!(element instanceof HTMLMediaElement)) return;
  if (takeOver(element, target)) event.stopImmediatePropagation();
}
addEventListener('error', caught, true);
const listening = new WeakSet();
function listenForErrors(element) {
  if (listening.has(element)) return;
  listening.add(element);
  element.addEventListener('error', (event) => { if (!element.isConnected) caught(event); }, true);
}

// `new Audio(url)` starts loading before any setter of the page's runs,
// and its element is in no document: the shim listens on it from the
// start.
if (typeof Audio === 'function') {
  const NativeAudio = Audio;
  const replacement = nativeLike('Audio', NativeAudio.length, function Audio(...args) {
    const element = Reflect.construct(NativeAudio, args);
    listenForErrors(element);
    return element;
  });
  replacement.prototype = NativeAudio.prototype;
  defineOwn(window, 'Audio', { ...getOwn(window, 'Audio'), value: replacement });
}

// A page that calls play() right after setting src gets the rejection of
// Chromium's failed load before the shim takes over; such a play() waits
// for the takeover and plays then, as it would with a source Chromium
// plays. An element out of the document whose error went unseen is taken
// over here.
// A routed element (presenter.js) plays its clock element.
const playTarget = (element) => { const route = routes.get(element); return route ? route.clock : element; };
replaceMethod(HTMLMediaElement.prototype, 'play', function play() {
  const element = this;
  listenForErrors(element);
  return apply(original.play, playTarget(element), []).catch((error) => {
    if (!error || error.name !== 'NotSupportedError') throw error;
    const takeover = takeovers.get(element) || takeOver(element, element);
    if (!takeover) throw error;
    return takeover.then(() => apply(original.play, playTarget(element), []), () => { throw error; });
  });
});

async function fetchRange(url, credentials, start, end) {
  const response = await original.fetch.call(window, url, { credentials, headers: { Range: `bytes=${start}-${end - 1}` }, cache: 'force-cache' });
  if (!response.ok) throw new Error('fetch failed');
  const bytes = new Uint8Array(await response.arrayBuffer());
  return { bytes, partial: response.status === 206 };
}
