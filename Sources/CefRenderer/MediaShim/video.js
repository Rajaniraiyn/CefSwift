// One stream of H.264 or HEVC video. The media service decodes it with
// VideoToolbox, in hardware, and returns the frames as NV12; this side
// encodes them as VP9 with Chromium's own encoder (WebCodecs, in this
// renderer) and writes fragmented MP4 to append to a native
// `video/mp4; codecs="vp09…"` SourceBuffer. Each of the source's groups of
// pictures starts with a VP9 key frame at the same time, so seeking and
// `buffered` match the source's.
// WebCodecs' classes, taken when first needed: Chromium installs some of
// them on the global after the shim has run.
let webCodecs = null;
function nativeWebCodecs() {
  if (!webCodecs && typeof VideoEncoder === 'function' && typeof VideoFrame === 'function') {
    webCodecs = { Encoder: VideoEncoder, Frame: VideoFrame };
  }
  return webCodecs;
}
const VP9_TYPE = 'video/mp4; codecs="vp09.00.51.08"';
// VP9 level (times ten) for a size: 5.1 covers 4096×2176.
const vp9Level = (width, height) => (width * height <= 1280 * 720 ? 31 : width * height <= 2048 * 1088 ? 41 : width * height <= 4096 * 2176 ? 51 : 61);
// The bits a second VP9 gets: 0.1 bit a pixel a frame, which leaves the
// second, lossy encode about as sharp as the source at the source's usual
// rates, within 1.5 to 40 Mb/s.
const vp9Bitrate = (width, height, rate) => Math.min(40e6, Math.max(1.5e6, width * height * Math.min(rate, 60) * 0.1));
// The most frames' bytes one decode request returns: about 24 MB, eight
// 1080p frames, so a request's frames are encoding while the next decodes.
const frameBudget = 24 << 20;

// A VideoFrame of a decoded frame. It takes the buffer (`transfer`)
// where Chromium can; a buffer over the message's memory it cannot take
// is read once and released below.
function nv12Frame(f, width, height) {
  const init = {
    format: 'NV12', codedWidth: width, codedHeight: height,
    timestamp: Math.round(f.start * 1e6), duration: Math.round(f.duration * 1e6),
    colorSpace: { primaries: 'bt709', transfer: 'bt709', matrix: 'bt709', fullRange: false },
  };
  const { Frame } = nativeWebCodecs();
  try { return new Frame(f.data, { ...init, transfer: [f.data] }); } catch (e) { return new Frame(f.data, init); }
}

// Frees an ArrayBuffer's memory now rather than at a garbage collection.
function release(buffer) {
  try { if (!buffer.detached) buffer.transfer(0); } catch (e) {}
}

class SystemVideoStream {
  // `video`: {codec, configuration: Uint8Array, width, height}.
  constructor(video) {
    this.id = ++nextStream;
    this.video = video;
    this.restarting = true;
    this.encoder = null; this.encoded = []; this.failure = null;
    this.size = null; this.sequence = 0; this.initChanged = false; this.queue = Promise.resolve();
  }

  // The next samples do not continue the last ones (a seek, an abort).
  // It takes effect with the next transcode, after the one running.
  restart() { this.restarting = true; }
  release() { native.release(this.id); if (this.encoder && this.encoder.state !== 'closed') this.encoder.close(); }

  // `samples`: [{pts, dur, key, data: Uint8Array}] in decode order, times
  // in seconds. Resolves to {initChanged, fragment}: whether the
  // initialization segment changed (initSegment() has the new one), and
  // the media segment to append, or null when nothing was encoded.
  // Calls run one after another.
  transcode(samples, cancelled = () => false) {
    const run = this.queue.then(() => this.run(samples, cancelled));
    this.queue = run.catch(() => {});
    return run;
  }

  initSegment(extra = null) {
    const { width, height } = this.size;
    return FMP4.initSegment(width, height, vp9Level(width, height), extra);
  }

  async run(samples, cancelled) {
    if (this.restarting) { this.restarting = false; this.discontinuity = true; this.needsKey = true; this.last = -Infinity; }
    if (!samples.length) return { initChanged: false, fragment: null };
    // A frame rate for the encoder's rate control: the samples' median
    // duration.
    const durations = samples.map((s) => s.dur).filter((d) => d > 0).sort((a, b) => a - b);
    this.rate = durations.length ? Math.min(240, 1 / durations[durations.length >> 1]) : 30;
    const perRequest = Math.max(1, Math.min(60, Math.floor(frameBudget / (this.video.width * this.video.height * 1.5))));
    const batches = [];
    for (let i = 0; i < samples.length; i += perRequest) batches.push(samples.slice(i, i + perRequest));
    // Frames come back in presentation order within a request; one with
    // B-frames may still show before a frame of the next request. So a
    // frame waits until no sample left to decode shows before it.
    const later = new Array(batches.length + 1).fill(Infinity);
    for (let i = batches.length - 1; i >= 0; i--) {
      later[i] = Math.min(later[i + 1], ...batches[i].map((s) => s.pts));
    }
    let waiting = [];
    let decoding = this.decode(batches[0]);
    for (let i = 0; i < batches.length; i++) {
      const decoded = await decoding;
      if (i + 1 < batches.length) decoding = this.decode(batches[i + 1]);
      if (cancelled()) { await decoding.catch(() => {}); break; }
      waiting = waiting.concat(decoded.frames).sort((a, b) => a.start - b.start);
      const cut = later[i + 1] - 1e-6;
      const ready = waiting.filter((f) => f.start < cut);
      waiting = waiting.filter((f) => f.start >= cut);
      await this.encode({ width: decoded.width, height: decoded.height, frames: ready });
    }
    if (this.encoder && this.encoder.state === 'configured') await this.encoder.flush();
    if (this.failure) throw this.failure;
    const chunks = this.encoded; this.encoded = [];
    const initChanged = this.initChanged; this.initChanged = false;
    if (cancelled() || !chunks.length) return { initChanged, fragment: null };
    return { initChanged, fragment: FMP4.mediaSegment(++this.sequence, chunks) };
  }

  // Resolves to {width, height, frames: [{start, duration, key, data: ArrayBuffer}]}.
  async decode(batch) {
    let size = 0; for (const s of batch) size += s.data.length;
    const joined = new Uint8Array(size);
    const sizes = new Uint32Array(batch.length), timing = new Float64Array(batch.length * 3);
    let o = 0;
    batch.forEach((s, i) => {
      joined.set(s.data, o); o += s.data.length; sizes[i] = s.data.length;
      timing[3 * i] = s.pts; timing[3 * i + 1] = s.dur; timing[3 * i + 2] = s.key ? 1 : 0;
    });
    const { codec, configuration, width, height } = this.video;
    const discontinuity = this.discontinuity; this.discontinuity = false;
    const config = configuration.byteOffset === 0 && configuration.byteLength === configuration.buffer.byteLength
      ? configuration.buffer : configuration.slice().buffer;
    const reply = await native.decodeVideo(this.id, discontinuity, codec, width, height, config, joined.buffer, sizes.buffer, timing.buffer);
    if (!reply.length) return { width, height, frames: [] };
    const header = new Float64Array(reply[0]);
    const frames = [];
    for (let i = 0; 2 + 3 * i + 2 < header.length; i++) {
      frames.push({ start: header[2 + 3 * i], duration: header[3 + 3 * i], key: header[4 + 3 * i] !== 0, data: reply[1 + i] });
    }
    return { width: header[0], height: header[1], frames };
  }

  configure(width, height) {
    if (this.size && this.size.width === width && this.size.height === height && this.encoder.state === 'configured') return;
    this.failure = null;
    if (!this.encoder || this.encoder.state === 'closed') {
      this.encoder = new (nativeWebCodecs().Encoder)({
        output: (chunk) => {
          const data = new Uint8Array(chunk.byteLength); chunk.copyTo(data);
          this.encoded.push({ timestamp: chunk.timestamp, duration: chunk.duration || 0, key: chunk.type === 'key', data });
        },
        error: (error) => { this.failure = error; if (this.wake) this.wake(); },
      });
      this.encoder.addEventListener('dequeue', () => { if (this.wake) this.wake(); });
    }
    this.encoder.configure({
      codec: `vp09.00.${vp9Level(width, height)}.08`, width, height, framerate: this.rate,
      bitrate: vp9Bitrate(width, height, this.rate), bitrateMode: 'variable', latencyMode: 'realtime',
    });
    this.size = { width, height }; this.initChanged = true; this.needsKey = true;
  }

  // Encodes the frames, in presentation order, waiting while the
  // encoder's queue is long.
  async encode({ width, height, frames }) {
    if (!frames.length) return;
    this.configure(width, height);
    for (const f of frames) {
      if (this.failure) throw this.failure;
      // A frame that arrives behind one already encoded (an open group of
      // pictures split across appends) cannot be placed: VP9 has no
      // reordering.
      if (f.start <= this.last || f.start < 0) { release(f.data); continue; }
      this.last = f.start;
      // The frame takes the buffer (`transfer`), so its 3 MB a 1080p frame
      // are freed when the encoder is done with it, not at the next
      // garbage collection.
      const frame = nv12Frame(f, width, height);
      release(f.data);
      this.encoder.encode(frame, { keyFrame: f.key || this.needsKey });
      frame.close();
      this.needsKey = false;
      while (this.encoder.encodeQueueSize > 4 && !this.failure) {
        await new Promise((resolve) => { this.wake = resolve; });
        this.wake = null;
      }
    }
  }
}
