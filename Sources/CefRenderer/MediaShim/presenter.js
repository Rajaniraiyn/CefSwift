// The direct route for video: no second encode. The page's <video> shows
// the system decoder's frames through a MediaStreamTrackGenerator
// (`srcObject`), and a clock element of the shim's, never in the
// document, plays the media: the audio, and in place of the video a
// placeholder VP9 track of tiny black key frames with the source's
// times, so that its clock, `buffered`, seeking and events are
// Chromium's own. The page's element answers for the clock element
// (currentTime, paused, buffered, play(), the media events…), and each
// animation frame shows the decoded frame the clock is at.
//
// Elements with native `controls` keep the VP9 route: a MediaStream's
// controls are a live stream's. CEFSWIFT_DIRECT_VIDEO=0 in the app's
// environment sends all video the VP9 route (design notes, "The direct
// route, measured").
const generatorClass = () => (typeof MediaStreamTrackGenerator === 'function' ? MediaStreamTrackGenerator : null);
const createElement = Document.prototype.createElement;
const getVideoTracks = MediaStream.prototype.getVideoTracks;
const NativeMediaStream = MediaStream;
const srcObject = getOwn(HTMLMediaElement.prototype, 'srcObject');
const nativeMuted = getOwn(HTMLMediaElement.prototype, 'muted');
const requestFrame = window.requestAnimationFrame.bind(window);
const routes = new WeakMap(); // the page's element -> Route
const routeOfSource = new WeakMap(); // the page's MediaSource -> Route
const mediaSourceURLs = new Map(); // object URL -> the page's MediaSource
const mediaEvents = ['abort', 'canplay', 'canplaythrough', 'durationchange', 'emptied', 'ended', 'error', 'loadeddata',
  'loadedmetadata', 'loadstart', 'pause', 'play', 'playing', 'progress', 'ratechange', 'seeked', 'seeking', 'stalled',
  'suspend', 'timeupdate', 'volumechange', 'waiting'];
// How far ahead of the clock a frame is written, to start with: what a
// MediaStream frame takes to reach the screen, measured at 60 ms on an
// Apple M2. Each route corrects it from the frames' display times.
const presentationLead = 0.06;
const requestVideoFrame = HTMLVideoElement.prototype.requestVideoFrameCallback;
// How far ahead of the clock frames are decoded: half a second, about
// 46 MB of 1080p.
const decodeAhead = 0.5;

const directOn = !!native.direct;
const canRouteDirectly = (element) => directOn && videoOn && element instanceof HTMLVideoElement && !element.hasAttribute('controls')
  && !!generatorClass() && !!nativeWebCodecs();

// MediaSource object URLs, so that `video.src = url` can be told apart.
replaceMethod(URL, 'createObjectURL', function createObjectURL(object) {
  const url = apply(original.createObjectURL, this, [object]);
  if (object instanceof MediaSource) mediaSourceURLs.set(url, object);
  return url;
});

// One key frame of 64×64 black, the placeholder track's every sample.
let placeholderFrame = null;
function placeholderKey() {
  if (placeholderFrame) return placeholderFrame;
  placeholderFrame = new Promise((resolve, reject) => {
    const { Encoder, Frame } = nativeWebCodecs();
    let bytes = null;
    const encoder = new Encoder({ output: (chunk) => { bytes = new Uint8Array(chunk.byteLength); chunk.copyTo(bytes); }, error: reject });
    encoder.configure({ codec: 'vp09.00.10.08', width: 64, height: 64, bitrate: 1e5, latencyMode: 'realtime' });
    const data = new Uint8Array(64 * 64 * 1.5); data.fill(16, 0, 64 * 64); data.fill(128, 64 * 64);
    const frame = new Frame(data, { format: 'NV12', codedWidth: 64, codedHeight: 64, timestamp: 0 });
    encoder.encode(frame, { keyFrame: true }); frame.close();
    encoder.flush().then(() => { encoder.close(); bytes ? resolve(bytes) : reject(new Error('no placeholder')); }, reject);
  });
  return placeholderFrame;
}
const PLACEHOLDER_TYPE = 'video/mp4; codecs="vp09.00.10.08"';
const placeholderInit = (extra = null) => FMP4.initSegment(64, 64, 10, extra);
// A media segment of placeholder samples at `samples`' presentation times
// (seconds), each as long as the gap to the next.
async function placeholderSegment(samples) {
  const key = await placeholderKey();
  const times = samples.map((s) => ({ start: s.pts, dur: s.dur })).sort((a, b) => a.start - b.start);
  return FMP4.mediaSegment(0, times.map((t) => ({ timestamp: Math.round(t.start * 1e6), duration: Math.round(t.dur * 1e6), key: true, data: key })));
}

// The frames of one H.264 or HEVC track: its compressed samples, kept by
// time, decoded by the media service a little ahead of the clock.
class DirectVideoLane {
  // `read(samples)`: resolves to the samples with their `data`.
  constructor(video, read) {
    this.stream = new SystemVideoStream(video);
    this.read = read;
    this.samples = []; // decode order
    this.next = 0; this.frames = []; this.shown = null; this.busy = false; this.generation = 0;
    this.stats = { requests: 0, decoded: 0, written: 0, seeks: 0, dropped: 0, full: 0 };
  }

  // Samples appended (MSE) replace those they overlap, as in a SourceBuffer.
  add(samples) {
    if (!samples.length) return;
    let lo = Infinity, hi = -Infinity;
    for (const s of samples) { lo = Math.min(lo, s.pts); hi = Math.max(hi, s.pts); }
    const kept = this.samples.filter((s) => s.pts < lo || s.pts > hi);
    const merged = kept.concat(samples).sort((a, b) => a.dts - b.dts);
    const at = this.samples[this.next];
    this.samples = merged;
    this.next = at ? Math.max(0, merged.indexOf(at)) : merged.indexOf(samples[0]);
    if (this.next < 0) this.next = 0;
  }

  remove(start, end) {
    const at = this.samples[this.next];
    this.samples = this.samples.filter((s) => s.pts < start || s.pts >= end);
    const index = at ? this.samples.indexOf(at) : -1;
    this.next = index >= 0 ? index : this.startAt(this.lastTime || 0);
  }

  // The last key frame showing at or before `time`, in decode order.
  startAt(time) {
    let best = 0;
    for (let i = 0; i < this.samples.length; i++) if (this.samples[i].key && this.samples[i].pts <= time + 1e-6) best = i;
    return best;
  }

  seek(time) {
    this.stats.seeks++;
    this.generation++;
    for (const f of this.frames) release(f.data);
    this.frames = []; this.shown = null; this.busy = false;
    this.next = this.startAt(time);
    this.stream.restart();
    this.stream.restarting = false; this.stream.discontinuity = true;
  }

  // Decodes the next request's worth of samples when fewer than
  // `decodeAhead` seconds of frames wait.
  fill(time) {
    if (this.busy || this.next >= this.samples.length) return;
    const last = this.frames.length ? this.frames[this.frames.length - 1].start : -Infinity;
    if (last >= time + decodeAhead) return;
    // Behind the clock by more than a group of pictures: start again from
    // the key frame before it.
    if (this.samples[this.next].pts < time - 1 && !this.frames.length) this.seek(time);
    const perRequest = Math.max(1, Math.min(30, Math.floor(frameBudget / (this.stream.video.width * this.stream.video.height * 1.5))));
    const batch = this.samples.slice(this.next, this.next + perRequest);
    this.next += batch.length;
    this.busy = true; this.stats.requests++;
    const generation = this.generation;
    this.read(batch).then((samples) => this.stream.decode(samples)).then((decoded) => {
      if (generation !== this.generation) { decoded.frames.forEach((f) => release(f.data)); return; }
      this.size = { width: decoded.width, height: decoded.height }; this.stats.decoded += decoded.frames.length;
      this.frames = this.frames.concat(decoded.frames).sort((a, b) => a.start - b.start);
    }, () => {}).finally(() => { if (generation === this.generation) this.busy = false; });
  }

  // Writes the frame the clock is at, once.
  present(time, writer) {
    this.lastTime = time;
    this.fill(time);
    let i = -1;
    while (i + 1 < this.frames.length && this.frames[i + 1].start <= time) i++;
    if (i < 0) return;
    const f = this.frames[i];
    for (let k = 0; k < i; k++) release(this.frames[k].data);
    this.stats.dropped += i;
    this.frames = this.frames.slice(i + 1);
    if (!this.size || writer.desiredSize <= 0) { this.stats.full++; release(f.data); return; }
    const frame = nv12Frame(f, this.size.width, this.size.height);
    release(f.data);
    writer.write(frame).catch(() => {}); this.stats.written++;
    this.shown = f;
  }

  release() { for (const f of this.frames) release(f.data); this.frames = []; this.stream.release(); }
}

let forwarding = false;
class Route {
  constructor(visible) {
    this.visible = visible;
    const clock = this.clock = apply(createElement, document, ['video']);
    for (const name of ['volume', 'playbackRate', 'defaultPlaybackRate', 'loop', 'preservesPitch', 'crossOrigin', 'preload']) {
      try { clock[name] = visible[name]; } catch (e) {}
    }
    apply(nativeMuted.set, clock, [apply(nativeMuted.get, visible, [])]);
    clock.autoplay = visible.autoplay;
    this.lanes = [];
    const Generator = generatorClass();
    this.generator = new Generator({ kind: 'video' });
    this.writer = this.generator.writable.getWriter();
    // The page's element plays the stream, silent: it has no audio, and
    // the clock element plays the sound.
    apply(nativeMuted.set, visible, [true]);
    apply(srcObject.set, visible, [new NativeMediaStream([this.generator])]);
    apply(original.play, visible, []).catch(() => {});
    routes.set(visible, this);
    for (const type of mediaEvents) {
      clock.addEventListener(type, () => {
        forwarding = true;
        try { visible.dispatchEvent(new Event(type)); } finally { forwarding = false; }
      });
    }
    clock.addEventListener('seeking', () => { for (const lane of this.lanes) lane.seek(clock.currentTime); });
    listenForErrors(visible);
    // The lead follows what the page's element reports of each frame it
    // shows: when it will be on screen, against where the clock will be.
    this.lead = presentationLead;
    const calibrate = (now, meta) => {
      if (this.closed) return;
      if (!clock.paused && !clock.seeking && clock.readyState >= 3) {
        const rate = clock.playbackRate || 1;
        const clockAt = clock.currentTime + (meta.expectedDisplayTime - performance.now()) / 1000 * rate;
        const error = (meta.mediaTime - clockAt) / rate;
        if (Math.abs(error) < 0.5) this.lead = Math.min(0.25, Math.max(0, this.lead - error * 0.05));
      }
      apply(requestVideoFrame, visible, [calibrate]);
    };
    if (requestVideoFrame) apply(requestVideoFrame, visible, [calibrate]);
    const tick = () => {
      if (this.closed) return;
      const time = clock.currentTime + (clock.paused ? 0 : this.lead * clock.playbackRate);
      for (const lane of this.lanes) lane.present(time, this.writer);
      requestFrame(tick);
    };
    requestFrame(tick);
  }

  // A video track the shim does not decode (the page's own VP9, say):
  // the page's element shows the clock element's picture instead.
  captureNative() {
    if (this.captured) return;
    this.captured = true;
    const tracks = apply(getVideoTracks, this.clock.captureStream(), []);
    apply(srcObject.set, this.visible, [new NativeMediaStream(tracks)]);
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    for (const lane of this.lanes) lane.release();
    this.clock.pause(); this.clock.removeAttribute('src'); this.clock.load();
    try { this.writer.close(); } catch (e) {}
    routes.delete(this.visible);
    apply(srcObject.set, this.visible, [null]);
  }
}

// The page's own media events of a routed element come from its stream;
// the clock element's, forwarded, stand in for them.
function quiet(event) {
  if (!forwarding && routes.has(event.target)) event.stopImmediatePropagation();
}
for (const type of mediaEvents) addEventListener(type, quiet, true);

// The element's state is the clock element's.
const forwarded = ['currentTime', 'duration', 'paused', 'ended', 'seeking', 'buffered', 'seekable', 'played', 'readyState',
  'networkState', 'playbackRate', 'defaultPlaybackRate', 'volume', 'muted', 'loop', 'error', 'preservesPitch'];
for (const name of forwarded) {
  const descriptor = getOwn(HTMLMediaElement.prototype, name);
  if (!descriptor || !descriptor.get) continue;
  const get = descriptor.get, set = descriptor.set;
  replaceAccessor(HTMLMediaElement.prototype, name, function () {
    const route = routes.get(this);
    return apply(get, route ? route.clock : this, []);
  }, set && function (value) {
    const route = routes.get(this);
    return apply(set, route ? route.clock : this, [value]);
  });
}
replaceAccessor(HTMLMediaElement.prototype, 'srcObject', function () {
  return routes.has(this) ? null : apply(srcObject.get, this, []);
}, function (value) {
  const route = routes.get(this);
  if (route) { route.close(); takenOver.delete(this); }
  return apply(srcObject.set, this, [value]);
});
const nativePause = HTMLMediaElement.prototype.pause;
replaceMethod(HTMLMediaElement.prototype, 'pause', function pause() {
  const route = routes.get(this);
  return apply(nativePause, route ? route.clock : this, []);
});
const nativeLoad = HTMLMediaElement.prototype.load;
replaceMethod(HTMLMediaElement.prototype, 'load', function load() {
  const route = routes.get(this);
  if (route) { route.close(); takenOver.delete(this); }
  return apply(nativeLoad, this, []);
});
if (typeof HTMLMediaElement.prototype.fastSeek === 'function') {
  const nativeFastSeek = HTMLMediaElement.prototype.fastSeek;
  replaceMethod(HTMLMediaElement.prototype, 'fastSeek', function fastSeek(time) {
    const route = routes.get(this);
    return apply(nativeFastSeek, route ? route.clock : this, [time]);
  });
}

// `video.src = <a MediaSource's URL>` on an element the direct route can
// take: the MediaSource opens in the clock element instead.
//
// A page that has asked about a video codec Chromium plays itself (VP9,
// AV1, VP8) may well choose it, and its MediaSource stays on its element:
// if it then appends H.264 after all, that goes the VP9 route.
let askedNativeVideo = false;
const nativeVideoCodec = /^(vp8|vp9|vp09|av01)/i;
function noteQuery(type) {
  const parsed = parseType(type);
  if (parsed && parsed.mime.startsWith('video/') && parsed.codecs.some((c) => nativeVideoCodec.test(c))) askedNativeVideo = true;
}
function routeMediaSource(element, url) {
  const source = mediaSourceURLs.get(url);
  if (!source || askedNativeVideo || !canRouteDirectly(element)) return false;
  const route = new Route(element);
  routeOfSource.set(source, route);
  takenOver.set(element, url);
  apply(original.src.set, route.clock, [url]);
  return true;
}

// Web Audio from a routed element takes the clock element's sound, which
// is where the sound is. An element taken into Web Audio before it is
// routed keeps its own, silent, output.
for (const Context of [typeof AudioContext === 'function' ? AudioContext : null, typeof BaseAudioContext === 'function' ? BaseAudioContext : null]) {
  const descriptor = Context && getOwn(Context.prototype, 'createMediaElementSource');
  if (!descriptor || typeof descriptor.value !== 'function') continue;
  const nativeSource = descriptor.value;
  replaceMethod(Context.prototype, 'createMediaElementSource', function createMediaElementSource(element) {
    const route = element && routes.get(element);
    return apply(nativeSource, this, [route ? route.clock : element]);
  });
}
