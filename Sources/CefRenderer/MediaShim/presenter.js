// The direct route for video: no second encode. The page's <video> shows
// the system decoder's frames through a MediaStreamTrackGenerator
// (`srcObject`), and a clock element of the shim's, never in the
// document, plays the media: the audio, and in place of the video a
// placeholder VP9 track of tiny black key frames with the source's
// times (one a frame for a page's MediaSource, one a group of pictures
// for a file), so that its clock, `buffered`, seeking and events are
// Chromium's own. The page's element answers for the clock element
// (currentTime, paused, buffered, play(), the media events…), and each
// animation frame shows the decoded frame the clock is at. Decoded
// frames stay in the media service's IOSurfaces until then, where the
// renderer has a frame port (`native.copyFrame`).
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
const NativeWorker = typeof Worker === 'function' ? Worker : null;
const NativeBlob = Blob;
const routes = new WeakMap(); // the page's element -> Route
const routeOfSource = new WeakMap(); // the page's MediaSource -> Route
const mediaSourceURLs = new Map(); // object URL -> the page's MediaSource
const mediaEvents = ['abort', 'canplay', 'canplaythrough', 'durationchange', 'emptied', 'ended', 'error', 'loadeddata',
  'loadedmetadata', 'loadstart', 'pause', 'play', 'playing', 'progress', 'ratechange', 'seeked', 'seeking', 'stalled',
  'suspend', 'timeupdate', 'volumechange', 'waiting'];
// What a MediaStream frame takes to reach the screen, to start with:
// 60 ms on an Apple M2. Each route measures it from the frames' display
// times.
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
    for (const f of this.frames) releaseFrame(f);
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
    // The first request after a start or seek is the key frame alone, so
    // that the picture comes as soon as one frame is decoded.
    const perRequest = this.frames.length ? Math.max(1, Math.min(30, Math.floor(frameBudget / (this.stream.video.width * this.stream.video.height * 1.5)))) : 1;
    const batch = this.samples.slice(this.next, this.next + perRequest);
    this.next += batch.length;
    this.busy = true; this.stats.requests++;
    const generation = this.generation;
    this.read(batch).then((samples) => this.stream.decode(samples)).then((decoded) => {
      if (generation !== this.generation) { decoded.frames.forEach(releaseFrame); return; }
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
    for (let k = 0; k < i; k++) releaseFrame(this.frames[k]);
    this.stats.dropped += i;
    this.frames = this.frames.slice(i + 1);
    if (!this.size || writer.desiredSize <= 0) { this.stats.full++; releaseFrame(f); return; }
    const frame = nv12Frame(f, this.size.width, this.size.height);
    releaseFrame(f);
    if (!frame) return;
    writer.write(frame).catch(() => {}); this.stats.written++;
    this.shown = f;
  }

  // For the frame worker: hands over, as VideoFrames, the frames that
  // start by `time`, skipping those whose successor starts by then too.
  feed(time, post) {
    this.lastTime = time;
    this.fill(time);
    let i = 0;
    while (i + 1 < this.frames.length && this.frames[i + 1].start <= time - handAhead) { releaseFrame(this.frames[i]); i++; }
    this.stats.dropped += i;
    this.frames = this.frames.slice(i);
    while (this.size && this.frames.length && this.frames[0].start <= time) {
      const f = this.frames.shift();
      const frame = nv12Frame(f, this.size.width, this.size.height);
      releaseFrame(f);
      if (!frame) continue;
      post(frame); this.stats.written++;
      this.shown = f;
    }
  }

  release() { for (const f of this.frames) releaseFrame(f); this.frames = []; this.stream.release(); }
}

// The frames' writer, in a worker of the shim's: a frame written from the
// page's main thread at an animation frame missed its refresh whenever
// the page kept that thread busy (a canvas read of the video, a long
// script), and showed a refresh late. The renderer copies each frame
// into a VideoFrame on the main thread a little ahead of its time and
// hands it over; the worker writes it to the generator's stream, which
// it holds, when it is due: at the time the clock reaches the frame's
// start, less the latency to the screen it measures, so that each frame
// shows within half a refresh of its time. The main thread sends the
// clock (its time, rate, state) at each animation frame and the display
// times the page's element reports; times are absolute
// (`timeOrigin` + `now()`), the two threads' clocks differing in origin.
const frameWorkerSource = `
let writer = null, frames = [], clock = null, latency = 0.06, generation = 0, timer = 0, shownPaused = -1;
const written = new Map();
const now = () => performance.timeOrigin + performance.now();
// Writes land halfway between two refreshes (the animation frames' times,
// which the main thread sends), never close to the moment the compositor
// takes its frame. Each frame's slot follows the last one's by the frames'
// spacing, so that jitter in the clock does not move a frame whose time
// falls near a refresh to one side and its successor to the other; only
// a drift of more than three quarters of a refresh moves the slots.
const snap = (t) => (clock.vsync ? clock.vsync + clock.period * (Math.round((t - clock.vsync) / clock.period - 0.5) + 0.5) : t);
const rawDue = (f) => clock.at + (f.timestamp / 1e6 - clock.time) / clock.rate * 1000 - latency * 1000;
let last = null; // {timestamp, raw, slot} of the frame written last
const due = (f) => {
  const raw = rawDue(f);
  let slot = last && f.timestamp > last.timestamp ? snap(last.slot + (raw - last.raw)) : snap(raw);
  if (Math.abs(slot - raw) > clock.period * 0.75) slot = snap(raw);
  return slot;
};
function write(frame) {
  const slot = due(frame);
  last = { timestamp: frame.timestamp, raw: rawDue(frame), slot };
  written.set(frame.timestamp, now());
  if (written.size > 120) written.delete(written.keys().next().value);
  writer.write(frame).catch(() => {});
}
function run() {
  clearTimeout(timer);
  if (!clock || !writer || !frames.length) return;
  if (clock.paused) {
    last = null;
    let i = -1;
    while (i + 1 < frames.length && frames[i + 1].timestamp / 1e6 <= clock.time + 1e-6) i++;
    if (i < 0 || frames[i].timestamp === shownPaused) return;
    for (let k = 0; k < i; k++) frames[k].close();
    shownPaused = frames[i].timestamp;
    write(frames[i]);
    frames = frames.slice(i + 1);
    return;
  }
  shownPaused = -1;
  const t = now();
  let i = -1;
  while (i + 1 < frames.length && due(frames[i + 1]) <= t) i++;
  if (i >= 0) {
    for (let k = 0; k < i; k++) frames[k].close();
    write(frames[i]);
    frames = frames.slice(i + 1);
  }
  if (frames.length) timer = setTimeout(run, Math.max(1, due(frames[0]) - t));
}
postMessage('ready');
onmessage = (e) => {
  const m = e.data;
  if (m.writable) writer = m.writable.getWriter();
  if (m.flush !== undefined) { generation = m.flush; for (const f of frames) f.close(); frames = []; shownPaused = -1; last = null; }
  if (m.frame) {
    if (m.generation !== generation) { m.frame.close(); return; }
    frames.push(m.frame);
    frames.sort((a, b) => a.timestamp - b.timestamp);
  }
  if (m.shown) {
    const at = written.get(m.shown.timestamp);
    if (at !== undefined) {
      written.delete(m.shown.timestamp);
      const l = (m.shown.display - at) / 1000;
      if (l > 0 && l < 0.25) latency += (l - latency) * 0.1;
    }
  }
  if (m.clock) clock = m.clock;
  if (m.close) { for (const f of frames) f.close(); frames = []; try { writer.close(); } catch (e) {} close(); return; }
  run();
};
`;
let frameWorkerURL = null;
function frameWorker() {
  if (!NativeWorker) return null;
  try {
    if (!frameWorkerURL) frameWorkerURL = apply(original.createObjectURL, URL, [new NativeBlob([frameWorkerSource], { type: 'text/javascript' })]);
    return new NativeWorker(frameWorkerURL);
  } catch (e) { return null; }
}
// How far ahead of its time a frame is handed to the worker.
const handAhead = 0.15;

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
    // The main thread writes the frames until the worker says it runs (a
    // page's CSP can refuse it without an exception); then the stream
    // goes to it.
    this.flushes = 0;
    this.writer = this.generator.writable.getWriter();
    this.worker = null;
    const worker = frameWorker();
    if (worker) {
      worker.onmessage = () => {
        worker.onmessage = null;
        if (this.closed) { worker.terminate(); return; }
        try {
          this.writer.releaseLock();
          worker.postMessage({ writable: this.generator.writable }, [this.generator.writable]);
          this.writer = null;
          this.worker = worker;
        } catch (e) {
          worker.terminate();
          if (!this.generator.writable.locked) this.writer = this.generator.writable.getWriter();
        }
      };
    }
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
    clock.addEventListener('seeking', () => {
      for (const lane of this.lanes) lane.seek(clock.currentTime);
      if (this.worker) this.worker.postMessage({ flush: ++this.flushes });
    });
    listenForErrors(visible);
    // When a written frame reaches the screen: the page's element reports
    // each frame it shows, and its expected display time less the time
    // the frame was written is the latency. Each animation frame then
    // writes the frame whose start is nearest the clock at the time a
    // frame written now will be on screen: the clock there plus half a
    // refresh. A frame then shows within half a refresh of its time,
    // whatever the phase of the frames against the display's refreshes.
    // (Steering a lead by the frames' error instead walked the phase onto
    // a refresh boundary, where frames fell a refresh early or late in
    // turn.)
    this.latency = presentationLead;
    this.refresh = 1 / 60;
    const written = new Map(); // a frame's timestamp (µs) -> when it was written (ms)
    const calibrate = (now, meta) => {
      if (this.closed) return;
      const key = Math.round(meta.mediaTime * 1e6);
      if (this.worker) {
        this.worker.postMessage({ shown: { timestamp: key, display: performance.timeOrigin + meta.expectedDisplayTime } });
        apply(requestVideoFrame, visible, [calibrate]);
        return;
      }
      const at = written.get(key);
      if (at !== undefined) {
        written.delete(key);
        const latency = (meta.expectedDisplayTime - at) / 1000;
        if (latency > 0 && latency < 0.25) this.latency += (latency - this.latency) * 0.1;
      }
      apply(requestVideoFrame, visible, [calibrate]);
    };
    if (requestVideoFrame) apply(requestVideoFrame, visible, [calibrate]);
    let lastTick = 0;
    const tick = (now) => {
      if (this.closed) return;
      if (lastTick && now - lastTick > 4 && now - lastTick < 50) this.refresh += ((now - lastTick) / 1000 - this.refresh) * 0.05;
      lastTick = now;
      const rate = clock.playbackRate || 1;
      if (this.worker) {
        const paused = clock.paused || clock.seeking || clock.readyState < 3;
        const current = clock.currentTime;
        this.worker.postMessage({ clock: {
          time: current, at: performance.timeOrigin + performance.now(), rate, paused,
          vsync: performance.timeOrigin + now, period: this.refresh * 1000,
        } });
        const generation = this.flushes;
        for (const lane of this.lanes) {
          lane.feed(current + (paused ? 0 : handAhead * rate), (frame) => this.worker.postMessage({ frame, generation }, [frame]));
        }
        requestFrame(tick);
        return;
      }
      const time = clock.currentTime + (clock.paused ? 0 : (this.latency + this.refresh / 2) * rate);
      for (const lane of this.lanes) {
        const shown = lane.shown;
        lane.present(time, this.writer);
        if (lane.shown && lane.shown !== shown) {
          written.set(Math.round(lane.shown.start * 1e6), performance.now());
          if (written.size > 120) written.delete(written.keys().next().value);
        }
      }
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
    if (this.worker) this.worker.postMessage({ close: true });
    else try { this.writer.close(); } catch (e) {}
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
