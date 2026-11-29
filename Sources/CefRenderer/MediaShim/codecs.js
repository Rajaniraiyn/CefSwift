// The types the shim takes over: MP4 audio and video whose codecs
// Chromium's own build lacks and the media service decodes, as far as the
// app turned them on (`native.audio`, `native.video`). A type mixing such
// a codec with one Chromium plays, or naming more than one video and one
// audio codec, stays Chromium's.
const FLAC = 'audio/mp4; codecs="flac"';
const systemCodec = /^(mp4a\.40\.(2|02|5|05|29|42)|mp4a\.67|alac|ac-3|ec-3)$/i;
const systemVideoCodec = /^((avc1|avc3)\.[0-9a-f]{6}|(hvc1|hev1)(\.[0-9a-z]+)+)$/i;
const audioMimeTypes = ['audio/mp4', 'audio/x-m4a', 'audio/aac', 'audio/mp4a-latm'];
const videoMimeTypes = ['video/mp4', 'video/x-m4v', 'video/quicktime'];
const audioOn = !!native.audio, videoOn = !!native.video;

// `type` as {mime, codecs: [string]}, or null.
function parseType(type) {
  const match = /^\s*([^;\s]+)\s*(?:;(.*))?$/.exec(String(type));
  if (!match) return null;
  const mime = match[1].toLowerCase();
  const codecs = /codecs\s*=\s*"?([^";]*)"?/i.exec(match[2] || '');
  return { mime, codecs: codecs ? codecs[1].split(',').map((c) => c.trim()).filter(Boolean) : [] };
}

// What the shim plays of `type`: {audio, video}, whether it has a system
// audio and a system video codec, or null for a type that stays
// Chromium's. MediaSource needs the codecs named; canPlayType answers
// "maybe" for a bare MIME type, as Chrome does.
function systemType(type, requireCodecs) {
  const parsed = parseType(type);
  if (!parsed) return null;
  const isVideo = videoMimeTypes.includes(parsed.mime);
  if (!audioMimeTypes.includes(parsed.mime) && !isVideo) return null;
  if (parsed.codecs.length === 0) {
    if (requireCodecs) return null;
    if (isVideo) return videoOn ? { audio: audioOn, video: true } : null;
    return audioOn ? { audio: true, video: false } : null;
  }
  let audio = 0, video = 0;
  for (const codec of parsed.codecs) {
    if (audioOn && systemCodec.test(codec)) audio++;
    else if (videoOn && isVideo && systemVideoCodec.test(codec)) video++;
    else return null;
  }
  if (audio > 1 && video) return null;
  if (video > 1) return null;
  return { audio: audio > 0, video: video > 0 };
}
