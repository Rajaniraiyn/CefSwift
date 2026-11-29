// Fragmented MP4 for VP9, the codec the shim hands Chromium in place of
// H.264 and HEVC: an initialization segment with a `vp09` sample entry,
// and one media segment (moof + mdat) per run of encoded frames. Times
// are in microseconds, WebCodecs' unit, so nothing is rounded. A muxed
// buffer's initialization segment also carries the FLAC track the media
// service wrote, renumbered.
const FMP4 = (() => {
  const u8 = (n) => [n & 255];
  const u16 = (n) => [(n >> 8) & 255, n & 255];
  const u32 = (n) => [(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255];
  const u64 = (n) => u32(Math.floor(n / 4294967296)).concat(u32(n >>> 0));
  const chars = (s) => Array.from(s, (c) => c.charCodeAt(0));
  const concat = (parts) => {
    let size = 0; for (const p of parts) size += p.length;
    const out = new Uint8Array(size); let o = 0;
    for (const p of parts) { out.set(p, o); o += p.length; }
    return out;
  };
  // A box of `type` around `parts` (arrays of bytes or Uint8Arrays).
  const box = (type, ...parts) => {
    const body = concat(parts.map((p) => (p instanceof Uint8Array ? p : Uint8Array.from(p))));
    return concat([Uint8Array.from(u32(body.length + 8).concat(chars(type))), body]);
  };
  const full = (type, version, flags, ...parts) => box(type, [version].concat(u32(flags).slice(1)), ...parts);
  const matrix = [].concat(u32(0x10000), u32(0), u32(0), u32(0), u32(0x10000), u32(0), u32(0), u32(0), u32(0x40000000));
  const timescale = 1000000;

  // `level`: VP9's level times ten. Colour: BT.709, limited range, which
  // is what VideoToolbox's video-range frames are.
  function vp09(width, height, level) {
    const vpcC = full('vpcC', 1, 0, [0, level, (8 << 4) | (1 << 1) | 0, 1, 1, 1], u16(0));
    return box('vp09', [0, 0, 0, 0, 0, 0], u16(1), u16(0), u16(0), u32(0), u32(0), u32(0), u16(width), u16(height),
      u32(0x480000), u32(0x480000), u32(0), u16(1), new Array(32).fill(0), u16(0x18), u16(0xffff), vpcC);
  }

  function videoTrak(width, height, level) {
    const tkhd = full('tkhd', 0, 3, u32(0), u32(0), u32(1), u32(0), u32(0), u32(0), u32(0), u16(0), u16(0), u16(0), u16(0),
      matrix, u32(width << 16), u32(height << 16));
    const mdhd = full('mdhd', 0, 0, u32(0), u32(0), u32(timescale), u32(0), u16(0x55c4), u16(0));
    const hdlr = full('hdlr', 0, 0, u32(0), chars('vide'), u32(0), u32(0), u32(0), chars('VideoHandler'), [0]);
    const dinf = box('dinf', full('dref', 0, 0, u32(1), full('url ', 0, 1)));
    const stbl = box('stbl', full('stsd', 0, 0, u32(1), vp09(width, height, level)), full('stts', 0, 0, u32(0)),
      full('stsc', 0, 0, u32(0)), full('stsz', 0, 0, u32(0), u32(0)), full('stco', 0, 0, u32(0)));
    const minf = box('minf', full('vmhd', 0, 1, u16(0), u16(0), u16(0), u16(0)), dinf, stbl);
    return box('trak', tkhd, box('mdia', mdhd, hdlr, minf));
  }

  // `extra`: {trak, trex} of a second track (id 2), or null.
  function initSegment(width, height, level, extra) {
    const ftyp = box('ftyp', chars('iso6'), u32(0), chars('iso6'), chars('mp41'));
    const mvhd = full('mvhd', 0, 0, u32(0), u32(0), u32(1000), u32(0), u32(0x10000), u16(0x100), u16(0), u32(0), u32(0),
      matrix, new Array(24).fill(0), u32(extra ? 3 : 2));
    const trex = full('trex', 0, 0, u32(1), u32(1), u32(0), u32(0), u32(0));
    const traks = extra ? [videoTrak(width, height, level), extra.trak] : [videoTrak(width, height, level)];
    const mvex = box('mvex', ...(extra ? [trex, extra.trex] : [trex]));
    return concat([ftyp, box('moov', mvhd, ...traks, mvex)]);
  }

  // `chunks`: [{timestamp, duration, key, data}], in order, times in µs.
  function mediaSegment(sequence, chunks) {
    const n = chunks.length;
    const entries = [];
    for (let i = 0; i < n; i++) {
      const c = chunks[i];
      const duration = i + 1 < n ? chunks[i + 1].timestamp - c.timestamp : c.duration || 0;
      entries.push(u32(Math.max(0, duration)), u32(c.data.length), u32(c.key ? 0x02000000 : 0x01010000));
    }
    const trunSize = 8 + 4 + 4 + 4 + n * 12;
    const moofSize = 8 + 16 + 8 + 16 + 20 + trunSize;
    const tfhd = full('tfhd', 0, 0x020000, u32(1));
    const tfdt = full('tfdt', 1, 0, u64(Math.max(0, chunks[0].timestamp)));
    const trun = full('trun', 0, 0x000701, u32(n), u32(moofSize + 8), ...entries);
    const moof = box('moof', full('mfhd', 0, 0, u32(sequence)), box('traf', tfhd, tfdt, trun));
    return concat([moof, box('mdat', ...chunks.map((c) => c.data))]);
  }

  // A copy of `bytes` (an initialization or media segment) with every
  // track number set to `id`.
  function retrack(bytes, id) {
    const out = bytes.slice();
    const view = new DataView(out.buffer);
    const walk = (start, end) => {
      for (const b of MP4.boxes(out, start, end)) {
        if (b.truncated) return;
        if (b.type === 'moov' || b.type === 'trak' || b.type === 'mvex' || b.type === 'moof' || b.type === 'traf') walk(b.body, b.end);
        else if (b.type === 'tkhd') view.setUint32(b.body + (out[b.body] === 1 ? 20 : 12), id);
        else if (b.type === 'trex' || b.type === 'tfhd') view.setUint32(b.body + 4, id);
      }
    };
    walk(0, out.length);
    return out;
  }

  // The trak and trex of a single-track initialization segment.
  function trackOf(init) {
    const moov = [...MP4.boxes(init, 0, init.length)].find((b) => b.type === 'moov');
    if (!moov) return null;
    let trak = null, trex = null;
    for (const b of MP4.boxes(init, moov.body, moov.end)) {
      if (b.type === 'trak') trak = init.slice(b.start, b.end);
      if (b.type === 'mvex') for (const e of MP4.boxes(init, b.body, b.end)) if (e.type === 'trex') trex = init.slice(e.start, e.end);
    }
    return trak && trex ? { trak, trex } : null;
  }

  const isInit = (segment) => segment.length >= 8 && String.fromCharCode(...segment.subarray(4, 8)) === 'ftyp';

  return { initSegment, mediaSegment, retrack, trackOf, isInit, concat };
})();
