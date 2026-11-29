// Media Source Extensions. `addSourceBuffer` for a system type returns a
// genuine SourceBuffer: of type FLAC for audio, VP9 for video, VP9 and
// FLAC for both. `sourceBuffers`, `instanceof` and the buffer's events,
// ranges and tracks are Chromium's own. Only what the page appends to
// such a buffer changes on the way: it is demuxed here, decoded by the
// media service (and video re-encoded), and appended in a single native
// append, so the page sees one updatestart, update and updateend per
// append, as natively. While a decode is pending, the buffer reports
// itself updating and refuses what an updating buffer refuses.
const systemBuffers = new WeakMap(); // native SourceBuffer -> state
const buffersOf = new WeakMap(); // MediaSource -> Set of native SourceBuffers in system mode

const busy = (operation) => new DOMException(
  `Failed to execute '${operation}' on 'SourceBuffer': This SourceBuffer is still processing an 'appendBuffer' or 'remove' operation.`,
  'InvalidStateError');

// The native type a system type is played as.
// `direct`: the video plays through the direct route (presenter.js),
// and the native buffer holds its placeholder track.
function nativeType(kinds, direct) {
  const vp9 = direct ? 'vp09.00.10.08' : 'vp09.00.51.08';
  if (kinds.video && kinds.audio) return `video/mp4; codecs="${vp9},flac"`;
  return kinds.video ? `video/mp4; codecs="${vp9}"` : FLAC;
}
// Video needs WebCodecs' encoder, which every document of this Chromium
// has; a type is only taken over when it is there.
// Whether the shim plays `kinds`; when it does, the media service is
// started then, ahead of the first decode.
const canTakeOver = (kinds) => {
  const yes = !!kinds && (!kinds.video || !!nativeWebCodecs());
  if (yes) prepareService();
  return yes;
};

function systemState(source, type, kinds, route = null, buffer = null) {
  return {
    source, type, kinds, route, buffer, lane: null, pending: false, generation: 0, bytes: new Uint8Array(0), init: null, fragments: { next: {} },
    audioTrack: null, audio: null, videoTrack: null, video: null,
    // A muxed buffer's FLAC track, renumbered to 2, and whether the
    // initialization segment must be appended again.
    audioInit: null, muxDirty: false,
  };
}

const sameConfiguration = (a, b) => !!a && !!b && a.codec === b.codec && String(a.configuration) === String(b.configuration);

// Demuxes what has arrived, decodes the complete fragments, and resolves
// to the bytes to append (possibly empty).
async function demuxAndDecode(state) {
  const top = [...MP4.boxes(state.bytes, 0, state.bytes.length)];
  // An initialization segment (moov) configures the decoders.
  const moov = top.find((b) => b.type === 'moov' && !b.truncated);
  if (moov) {
    const init = MP4.parseInit(state.bytes.subarray(moov.start, moov.end));
    const audioTrack = init && state.kinds.audio ? init.tracks.find((t) => t.handler === 'soun' && t.decoder) : null;
    const videoTrack = init && state.kinds.video ? init.tracks.find((t) => t.handler === 'vide' && t.video) : null;
    if (state.kinds.audio && !audioTrack && !state.kinds.video) throw new Error('no audio track the system decodes');
    if (state.kinds.video && !videoTrack) throw new Error('no video track the system decodes');
    if (audioTrack) {
      const same = state.audioTrack && state.audioTrack.format === audioTrack.format
        && String(state.audioTrack.decoder.configuration) === String(audioTrack.decoder.configuration);
      if (!same) {
        if (state.audio) state.audio.release();
        state.audio = new SystemAudioStream(audioTrack.decoder);
      }
    }
    if (videoTrack && !sameConfiguration(state.videoTrack && state.videoTrack.video, videoTrack.video)) {
      if (state.video) state.video.release();
      if (state.lane) { state.route.lanes = state.route.lanes.filter((l) => l !== state.lane); state.lane.release(); }
      if (state.route) {
        state.lane = new DirectVideoLane(videoTrack.video, async (samples) => samples);
        state.route.lanes.push(state.lane);
        state.video = null; state.directInit = true;
      } else {
        state.video = new SystemVideoStream(videoTrack.video);
      }
    }
    state.audioTrack = audioTrack; state.videoTrack = videoTrack;
    state.init = init; state.fragments = { next: {} };
    state.bytes = state.bytes.slice(moov.end);
  }
  if (!state.init) {
    if (state.bytes.length > 4 << 20) throw new Error('no initialization segment');
    return new Uint8Array(0);
  }
  const { samples, consumed } = MP4.parseFragments(state.bytes, state.init, state.fragments);
  // The samples are views of state.bytes, which this replaces only once
  // they are sent.
  const audioPackets = state.audioTrack
    ? samples.filter((s) => s.track === state.audioTrack.id).map((s) => ({ pts: s.pts, dur: s.dur, data: s.data })) : [];
  const videoSamples = state.videoTrack ? samples.filter((s) => s.track === state.videoTrack.id) : [];
  const generation = state.generation;
  const [audio, video] = await Promise.all([
    audioPackets.length ? state.audio.segments(audioPackets) : [],
    !videoSamples.length ? null : state.lane ? direct(state, videoSamples) : state.video.transcode(videoSamples, () => generation !== state.generation),
  ]);
  if (generation !== state.generation) return new Uint8Array(0);
  state.bytes = state.bytes.slice(consumed);
  if (!state.videoTrack) return FMP4.concat(audio);
  const out = [];
  if (!state.audioTrack) {
    if (video && video.initChanged) out.push(videoInit(state));
    if (video && video.fragment) out.push(video.fragment);
    return FMP4.concat(out);
  }
  // Both in one buffer: one initialization segment with the VP9 track
  // (1) and the service's FLAC track (2); each media segment as it is,
  // the FLAC ones renumbered.
  const media = [];
  for (const segment of audio) {
    if (FMP4.isInit(segment)) { state.audioInit = FMP4.trackOf(FMP4.retrack(segment, 2)); state.muxDirty = true; }
    else media.push(FMP4.retrack(segment, 2));
  }
  if (video && video.initChanged) state.muxDirty = true;
  if (state.muxDirty && (state.lane || state.video.size) && state.audioInit) {
    out.push(videoInit(state, state.audioInit)); state.muxDirty = false;
  }
  if (video && video.fragment) out.push(video.fragment);
  return FMP4.concat(out.concat(media));
}

const videoInit = (state, extra = null) => (state.lane ? placeholderInit(extra) : state.video.initSegment(extra));

// The direct route: the samples go to the lane, at the times the buffer
// will give them (its timestampOffset), and the buffer gets the
// placeholder track.
async function direct(state, samples) {
  const offset = state.buffer ? state.buffer.timestampOffset : 0;
  state.lane.add(samples.map((s) => ({ pts: s.pts + offset, dts: s.dts + offset, dur: s.dur, key: s.key, data: s.data.slice() })));
  const initChanged = !!state.directInit; state.directInit = false;
  return { initChanged, fragment: await placeholderSegment(samples) };
}

function restartStreams(state) {
  if (state.audio) state.audio.restart();
  if (state.video) state.video.restart();
}
function releaseStreams(state) {
  if (state.audio) state.audio.release();
  if (state.video) state.video.release();
  if (state.lane) { state.route.lanes = state.route.lanes.filter((l) => l !== state.lane); state.lane.release(); state.lane = null; }
}

replaceMethod(SourceBuffer.prototype, 'appendBuffer', function appendBuffer(data) {
  const state = systemBuffers.get(this);
  if (!state) return apply(original.appendBuffer, this, [data]);
  if (state.pending) throw busy('appendBuffer');
  // What Chromium refuses at once, it refuses here too, with its words:
  // an updating or removed buffer, a closed source, a value that is not
  // a buffer.
  if (apply(original.updating, this, [])) return apply(original.appendBuffer, this, [data]);
  const source = state.source;
  if (source && (source.readyState === 'closed' || !Array.prototype.includes.call(source.sourceBuffers, this))) {
    throw new DOMException("Failed to execute 'appendBuffer' on 'SourceBuffer': This SourceBuffer has been removed from the parent media source.", 'InvalidStateError');
  }
  if (!(data instanceof ArrayBuffer) && !ArrayBuffer.isView(data)) return apply(original.appendBuffer, this, [data]);
  const bytes = ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) : new Uint8Array(data);  const joined = new Uint8Array(state.bytes.length + bytes.length);
  joined.set(state.bytes); joined.set(bytes, state.bytes.length);
  state.bytes = joined;
  state.pending = true;
  const generation = state.generation;
  demuxAndDecode(state).then((flac) => {
    if (generation !== state.generation) return;
    state.pending = false;
    apply(original.appendBuffer, this, [flac]);
  }, () => {
    if (generation !== state.generation) return;
    state.pending = false; state.bytes = new Uint8Array(0);
    // An empty moov, which Chromium cannot parse: the append fails as a
    // corrupt one does natively, with `error`, `updateend` and a decode error.
    apply(original.appendBuffer, this, [Uint8Array.of(0, 0, 0, 8, 0x6d, 0x6f, 0x6f, 0x76)]);
  });
});

replaceAccessor(SourceBuffer.prototype, 'updating', function () {
  const state = systemBuffers.get(this);
  return (state && state.pending) || apply(original.updating, this, []);
});

replaceMethod(SourceBuffer.prototype, 'remove', function remove(start, end) {
  const state = systemBuffers.get(this);
  if (state && state.pending) throw busy('remove');
  const result = apply(original.remove, this, [start, end]);
  if (state && state.lane) state.lane.remove(start, end);
  return result;
});

replaceMethod(SourceBuffer.prototype, 'abort', function abort() {
  const state = systemBuffers.get(this);
  if (state) {
    const wasPending = state.pending;
    state.generation++; state.pending = false;
    state.bytes = new Uint8Array(0); state.fragments = { next: {} };
    restartStreams(state);
    if (wasPending) {
      // An append in progress ends with `abort` and `updateend`, as natively.
      this.dispatchEvent(new Event('abort'));
      this.dispatchEvent(new Event('updateend'));
    }
  }
  return apply(original.abort, this, []);
});

replaceMethod(SourceBuffer.prototype, 'changeType', function changeType(type) {
  const state = systemBuffers.get(this);
  if (state && state.pending) throw busy('changeType');
  const kinds = systemType(type, true);
  if (canTakeOver(kinds)) {
    const route = state && state.source ? routeOfSource.get(state.source) || null : null;
    const direct = !!route && kinds.video;
    apply(original.changeType, this, [nativeType(kinds, direct)]);
    if (state) releaseStreams(state);
    systemBuffers.set(this, systemState(state ? state.source : null, type, kinds, direct ? route : null, this));
    return;
  }
  apply(original.changeType, this, [type]);
  if (state) { releaseStreams(state); systemBuffers.delete(this); }
});

// Setters an updating buffer refuses.
for (const name of ['timestampOffset', 'appendWindowStart', 'mode']) {
  const descriptor = getOwn(SourceBuffer.prototype, name);
  if (!descriptor || !descriptor.set) continue;
  const set = descriptor.set;
  replaceAccessor(SourceBuffer.prototype, name, null, function (value) {
    const state = systemBuffers.get(this);
    if (state && state.pending) {
      throw new DOMException(`Failed to set the '${name}' property on 'SourceBuffer': This SourceBuffer is still processing an 'appendBuffer' or 'remove' operation.`, 'InvalidStateError');
    }
    return apply(set, this, [value]);
  });
}

replaceMethod(MediaSource, 'isTypeSupported', function isTypeSupported(type) {
  noteQuery(type);
  return canTakeOver(systemType(type, true)) || apply(original.isTypeSupported, this, [type]);
});

replaceMethod(MediaSource.prototype, 'addSourceBuffer', function addSourceBuffer(type) {
  const kinds = systemType(type, true);
  const route = routeOfSource.get(this) || null;
  if (!canTakeOver(kinds)) {
    const buffer = apply(original.addSourceBuffer, this, [type]);
    // A video the shim does not decode, in a source the direct route
    // plays: the page's element shows the clock element's picture.
    const parsed = parseType(type);
    if (route && parsed && parsed.mime.startsWith('video/')) route.captureNative();
    return buffer;
  }
  const direct = !!route && kinds.video;
  const buffer = apply(original.addSourceBuffer, this, [nativeType(kinds, direct)]);
  systemBuffers.set(buffer, systemState(this, type, kinds, direct ? route : null, buffer));
  if (!buffersOf.has(this)) buffersOf.set(this, new Set());
  buffersOf.get(this).add(buffer);
  return buffer;
});

replaceMethod(MediaSource.prototype, 'endOfStream', function endOfStream(...args) {
  for (const buffer of buffersOf.get(this) || []) {
    const state = systemBuffers.get(buffer);
    if (state && state.pending) {
      throw new DOMException("Failed to execute 'endOfStream' on 'MediaSource': The 'updating' attribute is true on one or more of this MediaSource's SourceBuffers.", 'InvalidStateError');
    }
  }
  return apply(original.endOfStream, this, args);
});

replaceMethod(HTMLMediaElement.prototype, 'canPlayType', function canPlayType(type) {
  const answer = apply(original.canPlayType, this, [type]);
  if (answer === '' && canTakeOver(systemType(type, false))) return parseType(type).codecs.length ? 'probably' : 'maybe';
  return answer;
});

// Media Capabilities, which players such as Shaka and dash.js ask before
// MediaSource: a system configuration is asked as the native type it
// plays as. Video re-encoded on the processor is never power efficient.
if (original.decodingInfo) {
  replaceMethod(MediaCapabilities.prototype, 'decodingInfo', function decodingInfo(configuration) {
    const audio = configuration && configuration.audio, video = configuration && configuration.video;
    if (video) noteQuery(video.contentType);
    const audioKinds = audio && systemType(audio.contentType, true);
    const videoKinds = video && systemType(video.contentType, true);
    const audioSystem = !!audioKinds && !audioKinds.video && canTakeOver(audioKinds);
    const videoSystem = !!videoKinds && videoKinds.video && !videoKinds.audio && canTakeOver(videoKinds);
    if ((!audioSystem && !videoSystem) || configuration.keySystemConfiguration) {
      return apply(original.decodingInfo, this, [configuration]);
    }
    const rest = { ...configuration };
    if (audioSystem) rest.audio = { ...audio, contentType: FLAC };
    if (videoSystem) rest.video = { ...video, contentType: VP9_TYPE };
    return apply(original.decodingInfo, this, [rest]).then((info) => ({
      ...info, powerEfficient: videoSystem ? false : info.powerEfficient, configuration,
    }));
  });
}
