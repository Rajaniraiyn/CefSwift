// A file the shim plays for an element (media-element.js): its tracks,
// read from the moov, and a MediaSource of the shim's with one native
// SourceBuffer a track (FLAC for audio, VP9 for video), fed ahead of the
// playhead from ranges of the file.

// {whole, duration, audio: {decoder, packets} | null, video: {video, samples} | null};
// packets and samples are [{pts, dts, dur, key, data | off, size}] in decode order.
async function openFile(url, credentials) {
  // The head of the file says what it is; an MP4's moov may be at its end.
  const head = await fetchRange(url, credentials, 0, 1 << 20);
  let whole = head.partial ? null : head.bytes;
  const adts = audioOn ? parseADTS(head.bytes) : null;
  if (adts) {
    if (head.partial && head.bytes.length === 1 << 20) whole = (await fetchRange(url, credentials, 0, 1 << 30)).bytes;
    const parsed = whole ? parseADTS(whole) : adts;
    const packets = parsed.packets.map((p) => ({ ...p, dts: p.pts, key: true }));
    return { whole, duration: parsed.duration, audio: { decoder: parsed.decoder, packets }, video: null };
  }
  let moov = null, data = head.bytes;
  for (const b of MP4.boxes(data, 0, data.length)) {
    if (b.type === 'moov') { moov = b; break; }
    if (b.truncated) break;
  }
  if (!moov || moov.truncated) {
    // Walk the top-level boxes by their headers to find the moov.
    moov = null;
    let position = 0;
    for (let guard = 0; guard < 64; guard++) {
      const header = (await fetchRange(url, credentials, position, position + 16)).bytes;
      if (header.length < 8) break;
      const view = new DataView(header.buffer); let size = view.getUint32(0);
      const type = String.fromCharCode(...header.subarray(4, 8));
      if (size === 1) size = Number(view.getBigUint64(8));
      if (type === 'moov') { data = (await fetchRange(url, credentials, position, position + size)).bytes; moov = { start: 0 }; break; }
      if (size < 8) break;
      position += size;
    }
    if (!moov) throw new Error('no moov');
  }
  const box = data.subarray(moov.start);
  const init = MP4.parseInit(box);
  if (!init) throw new Error('no moov');
  // Every track is one the shim plays, or the file is not played: a
  // video without its sound, or the reverse, would be a different file.
  const sound = init.tracks.filter((t) => t.handler === 'soun'), picture = init.tracks.filter((t) => t.handler === 'vide');
  const audioTrack = sound.find((t) => t.decoder), videoTrack = picture.find((t) => t.video);
  if (sound.length && !(audioOn && audioTrack)) throw new Error('an audio track the system does not decode');
  if (picture.length && !(videoOn && videoTrack && canTakeOver({ video: true }))) throw new Error('a video track the system does not decode');
  if (!audioTrack && !videoTrack) throw new Error('nothing to play');
  const main = videoTrack || audioTrack;
  return {
    whole, duration: init.duration || main.duration / main.timescale,
    audio: audioTrack ? { decoder: audioTrack.decoder, packets: MP4.progressiveSamples(box, audioTrack) } : null,
    video: videoTrack ? { video: videoTrack.video, samples: MP4.progressiveSamples(box, videoTrack) } : null,
  };
}

// The groups of pictures of `samples` (decode order), by their first
// sample: each group's earliest start and latest end.
function placeholderGroups(samples) {
  const groups = new Map();
  let current = null;
  for (const s of samples) {
    if (s.key || !current) { current = { pts: s.pts, end: s.pts + s.dur }; groups.set(s, current); }
    else { current.pts = Math.min(current.pts, s.pts); current.end = Math.max(current.end, s.pts + s.dur); }
  }
  return groups;
}
async function playFile(element, url, sameOrigin) {
  const credentials = sameOrigin ? 'same-origin' : element.crossOrigin === 'use-credentials' ? 'include' : 'omit';
  takenOver.set(element, url);
  const file = await openFile(url, credentials);
  let whole = file.whole;
  // Video plays by the direct route where it can (presenter.js): the
  // MediaSource opens in its clock element.
  const route = file.video && canRouteDirectly(element) ? new Route(element) : null;
  const host = route ? route.clock : element;
  const media = new MediaSource();
  const objectURL = original.createObjectURL.call(URL, media);
  apply(original.src.set, host, [objectURL]);
  await new Promise((resolve) => media.addEventListener('sourceopen', resolve, { once: true }));
  original.revokeObjectURL.call(URL, objectURL);
  media.duration = file.duration;
  // One lane a track: its buffer, its items, the next one to send.
  const lanes = [];
  if (file.video && route) {
    const direct = new DirectVideoLane(file.video.video, async (samples) => (await read([samples]))[0]);
    direct.add(file.video.samples);
    route.lanes.push(direct);
    lanes.push({ buffer: apply(original.addSourceBuffer, media, [PLACEHOLDER_TYPE]), items: file.video.samples, next: 0,
      stream: direct, placeholder: true, initialized: false, groups: placeholderGroups(file.video.samples) });
  } else if (file.video) {
    lanes.push({ buffer: apply(original.addSourceBuffer, media, [VP9_TYPE]), items: file.video.samples, next: 0,
      stream: new SystemVideoStream(file.video.video), video: true });
  }
  if (file.audio) {
    lanes.push({ buffer: apply(original.addSourceBuffer, media, [FLAC]), items: file.audio.packets, next: 0,
      stream: new SystemAudioStream(file.audio.decoder), video: false });
  }
  // Video costs an encode a frame, so less of it runs ahead. With any
  // video the first chunk is short, so that the clock (the sound) and
  // the picture start soon.
  const hasVideo = !!file.video && !route;
  const chunkSeconds = hasVideo ? 2 : 10, firstChunkSeconds = file.video ? 0.5 : 10;
  const aheadSeconds = hasVideo ? 8 : 30, behindSeconds = hasVideo ? 10 : 20;
  let busy = false, generation = 0, first = true;
  // The last item at or before `time` by decode time; for video, the
  // last key frame showing at or before it.
  const startAt = (items, time, keyOnly) => {
    let lo = 0, hi = items.length - 1;
    while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (items[mid].dts <= time) lo = mid; else hi = mid - 1; }
    if (keyOnly) while (lo > 0 && !(items[lo].key && items[lo].pts <= time)) lo--;
    return lo;
  };
  const bufferedEnd = (buffer) => { const t = element.currentTime, b = buffer.buffered; for (let i = 0; i < b.length; i++) if (b.start(i) <= t + 0.1 && b.end(i) >= t) return b.end(i); return t; };
  const ahead = () => Math.min(...lanes.map((lane) => bufferedEnd(lane.buffer))) - element.currentTime;
  const append = (buffer, bytes) => new Promise((resolve, reject) => {
    const done = () => { buffer.removeEventListener('error', fail); resolve(); };
    const fail = () => { buffer.removeEventListener('updateend', done); reject(new Error('append failed')); };
    buffer.addEventListener('updateend', done, { once: true });
    buffer.addEventListener('error', fail, { once: true });
    try { apply(original.appendBuffer, buffer, [bytes]); } catch (e) { buffer.removeEventListener('updateend', done); buffer.removeEventListener('error', fail); reject(e); }
  });
  const removeBefore = (buffer, time) => new Promise((resolve) => {
    buffer.addEventListener('updateend', resolve, { once: true });
    apply(original.remove, buffer, [0, time]);
  });
  // The items' bytes, from the whole file or one range covering them all.
  async function read(slices) {
    let start = Infinity, end = 0;
    for (const items of slices) for (const p of items) { start = Math.min(start, p.off); end = Math.max(end, p.off + p.size); }
    if (end === 0 || slices.every((items) => !items.length || items[0].data)) return slices;
    const view = (bytes, at) => slices.map((items) => items.map((p) => ({ ...p, data: bytes.subarray(p.off - at, p.off - at + p.size) })));
    if (whole) return view(whole, 0);
    const { bytes, partial } = await fetchRange(url, credentials, start, end);
    if (!partial) { whole = bytes; return view(whole, 0); }
    return view(bytes, start);
  }
  async function feed(lane, items, cancelled) {
    if (!items.length) return;
    let bytes;
    if (lane.placeholder) {
      const parts = [];
      if (!lane.initialized) { parts.push(placeholderInit()); lane.initialized = true; }
      // One placeholder sample a group of pictures, as long as the group:
      // the clock element then decodes and shows one tiny frame a group
      // rather than one a frame. The page never sees this MediaSource.
      const groups = items.filter((s) => lane.groups.has(s)).map((s) => lane.groups.get(s));
      if (groups.length) parts.push(await placeholderSegment(groups.map((g) => ({ pts: g.pts, dur: g.end - g.pts }))));
      bytes = FMP4.concat(parts);
    } else if (lane.video) {
      const result = await lane.stream.transcode(items, cancelled);
      if (cancelled()) return;
      const parts = [];
      if (result.initChanged) parts.push(lane.stream.initSegment());
      if (result.fragment) parts.push(result.fragment);
      bytes = FMP4.concat(parts);
    } else {
      bytes = await lane.stream.decode(items.map((p) => ({ pts: p.pts, dur: p.dur, data: p.data })));
    }
    if (!cancelled() && bytes.length) await append(lane.buffer, bytes);
  }
  async function pump() {
    if (busy || media.readyState === 'closed') return;
    busy = true;
    const mine = generation;
    const cancelled = () => mine !== generation;
    try {
      while (lanes.some((lane) => lane.next < lane.items.length) && ahead() < aheadSeconds && !cancelled()) {
        const open = lanes.filter((lane) => lane.next < lane.items.length);
        const from = Math.min(...open.map((lane) => lane.items[lane.next].dts));
        const endTime = from + (first ? firstChunkSeconds : chunkSeconds);
        const ends = lanes.map((lane) => {
          let last = lane.next;
          while (last < lane.items.length && lane.items[last].dts < endTime) last++;
          return last;
        });
        const slices = await read(lanes.map((lane, i) => (lane.placeholder ? [] : lane.items.slice(lane.next, ends[i]))));
        lanes.forEach((lane, i) => { if (lane.placeholder) slices[i] = lane.items.slice(lane.next, ends[i]); });
        if (cancelled()) break;
        await Promise.all(lanes.map((lane, i) => feed(lane, slices[i], cancelled)));
        if (cancelled()) break;
        lanes.forEach((lane, i) => { lane.next = ends[i]; });
        if (first) { first = false; buffered(); }
        const behind = element.currentTime - behindSeconds;
        for (const lane of lanes) {
          if (behind > 0 && lane.buffer.buffered.length && lane.buffer.buffered.start(0) < behind) await removeBefore(lane.buffer, behind);
        }
      }
      if (!cancelled() && lanes.every((lane) => lane.next >= lane.items.length) && media.readyState === 'open'
        && lanes.every((lane) => !apply(original.updating, lane.buffer, []))) apply(original.endOfStream, media, []);
    } finally { if (mine === generation) busy = false; }
  }
  element.addEventListener('timeupdate', () => { pump().catch(() => {}); });
  element.addEventListener('seeking', () => {
    const t = element.currentTime;
    const inside = (buffer) => { const b = buffer.buffered; for (let i = 0; i < b.length; i++) if (b.start(i) <= t && t < b.end(i) - 0.5) return true; return false; };
    if (lanes.every((lane) => inside(lane.buffer))) return;
    generation++; first = true;
    for (const lane of lanes) {
      lane.next = startAt(lane.items, t, lane.video || lane.placeholder);
      if (!lane.placeholder) lane.stream.restart();
    }
    const restart = () => { busy = false; pump().catch(() => {}); };
    const updating = lanes.find((lane) => apply(original.updating, lane.buffer, []));
    if (updating) updating.buffer.addEventListener('updateend', restart, { once: true }); else restart();
  });
  // Resolves once the first chunk is buffered; the pump goes on.
  let buffered;
  const firstBuffered = new Promise((resolve) => { buffered = resolve; });
  await Promise.race([firstBuffered, pump().then(buffered)]);
}
