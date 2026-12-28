// Names the song in a recording.
//   POST /api/recognize          the recording: best a WAV of one channel, 16 bits and
//                                16000 Hz; also other WAV, WebM and MP4
//   POST /api/recognize?last=1   the same, and asks AudD's trial, whose answers are few
// Answers {song: {title, artist, duration_ms, art} or null, silent, tried}, where
// `tried` says what became of each service that did not name it.
//
// With ACRCLOUD_HOST, ACRCLOUD_ACCESS_KEY and ACRCLOUD_ACCESS_SECRET, or AUDD_TOKEN,
// in the environment, those services come first, and Shazam only if they fail.
const crypto = require('node:crypto');
const { fingerprint, RATE } = require('./_shazam.js');

const MOST = 4 << 20; // Vercel takes no more than 4.5 MB.
const AGENT = { 'User-Agent': 'FlutterMusicPlayer/0.1' };

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

async function readBody(req) {
  const parts = [];
  let size = 0;
  for await (const part of req) {
    size += part.length;
    if (size > MOST) throw new HttpError(413, 'the recording is too long');
    parts.push(part);
  }
  return Buffer.concat(parts);
}

/** Whether `file` is a WAV like those of `wavFile`, which needs no decoder. */
const isPlain = (file) =>
  file.length > 44 && file.subarray(8, 40).equals(wavHead(0).subarray(8, 40));

/** Any format as 16-bit samples, one channel, RATE per second. */
async function toSamples(file) {
  if (isPlain(file)) return new Int16Array(file.buffer.slice(file.byteOffset + 44, file.byteOffset + (file.length & ~1)));
  const { default: decode } = await import('audio-decode');
  // The bytes tell the format: browsers label it in many ways.
  const sound = await decode(new Uint8Array(file)).catch(() => null);
  const channels = sound?.channelData ?? [];
  if (!channels.length) throw new HttpError(415, 'this recording cannot be read');
  const step = sound.sampleRate / RATE;
  const samples = new Int16Array(Math.floor(channels[0].length / step));
  for (let i = 0; i < samples.length; i++) {
    const from = Math.floor(i * step);
    const to = Math.max(Math.floor((i + 1) * step), from + 1);
    let sum = 0;
    for (const channel of channels) for (let k = from; k < to; k++) sum += channel[k];
    const mean = sum / (to - from) / channels.length;
    samples[i] = Math.max(-1, Math.min(1, mean)) * 32767;
  }
  return samples;
}

async function getJson(url, init = {}) {
  const response = await fetch(url, {
    ...init,
    headers: { ...AGENT, ...init.headers },
    signal: AbortSignal.timeout(5000),
  });
  if (response.status === 429) throw new HttpError(502, 'too many requests, wait a minute');
  if (!response.ok) {
    throw new HttpError(502, `error ${response.status}`);
  }
  return response.json();
}

/** What Deezer knows: the length tells the studio version from others of that name. */
async function releaseOf(isrc) {
  if (!/^\w{12}$/.test(isrc ?? '')) return {};
  const track = await getJson(`https://api.deezer.com/track/isrc:${isrc}`).catch(() => ({}));
  return {
    duration_ms: track.duration ? track.duration * 1000 : null,
    art: track.album?.cover_xl ?? null,
  };
}

async function askShazam(samples) {
  // Tried with many songs: it never knows shorter ones, and counts them all the same.
  if (samples.length < RATE * 2.4) throw new HttpError(502, 'needs 2.5 seconds of sound');
  const id = () => crypto.randomUUID().toUpperCase();
  const query = 'sync=true&webv3=true&sampling=true&connected=&shazamapiversion=v3&sharehub=true&video=v3';
  const { track } = await getJson(
    `https://amp.shazam.com/discovery/v5/en/US/web/-/tag/${id()}/${id()}?${query}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        timezone: 'UTC',
        signature: {
          uri: `data:audio/vnd.shazam.sig;base64,${fingerprint(samples).toString('base64')}`,
          samplems: Math.round((samples.length / RATE) * 1000),
        },
        timestamp: Date.now(),
        context: {},
        geolocation: {},
      }),
    },
  );
  if (!track?.title) return null;
  return {
    title: track.title,
    artist: track.subtitle,
    duration_ms: (await releaseOf(track.isrc)).duration_ms,
    art: track.images?.coverart?.replace(/\d+x\d+\w*\.jpg$/, '600x600bb.jpg') ?? null,
  };
}

function wavHead(size) {
  const head = Buffer.alloc(44);
  head.write('RIFF');
  head.writeUInt32LE(36 + size, 4);
  head.write('WAVEfmt ', 8);
  head.writeUInt32LE(16, 16);
  head.writeUInt16LE(1, 20); // Uncompressed.
  head.writeUInt16LE(1, 22); // One channel.
  head.writeUInt32LE(RATE, 24);
  head.writeUInt32LE(RATE * 2, 28);
  head.writeUInt16LE(2, 32);
  head.writeUInt16LE(16, 34);
  head.write('data', 36);
  head.writeUInt32LE(size, 40);
  return head;
}

const wavFile = (samples) => new Blob([wavHead(samples.byteLength), samples]);

async function askAudD(samples) {
  const form = new FormData();
  // The public test token names about 10 songs a day.
  form.set('api_token', process.env.AUDD_TOKEN || 'test');
  form.set('return', 'apple_music');
  form.set('file', wavFile(samples), 'a.wav');
  const { error, result } = await getJson('https://api.audd.io/', { method: 'POST', body: form });
  if (error) {
    const spent = [901, 902].includes(error.error_code);
    throw new HttpError(502, spent ? "today's lookups are used up" : error.error_message);
  }
  if (!result) return null;
  const apple = result.apple_music;
  return {
    title: result.title,
    artist: result.artist,
    duration_ms: apple?.durationInMillis ?? null,
    art: apple?.artwork?.url.replace('{w}x{h}', '600x600') ?? null,
  };
}

async function askACRCloud(samples) {
  const { ACRCLOUD_HOST, ACRCLOUD_ACCESS_KEY, ACRCLOUD_ACCESS_SECRET } = process.env;
  const time = String(Math.floor(Date.now() / 1000));
  const signed = ['POST', '/v1/identify', ACRCLOUD_ACCESS_KEY, 'audio', '1', time].join('\n');
  const file = wavFile(samples);
  const form = new FormData();
  form.set('access_key', ACRCLOUD_ACCESS_KEY);
  form.set('data_type', 'audio');
  form.set('signature_version', '1');
  form.set('timestamp', time);
  form.set('signature', crypto.createHmac('sha1', ACRCLOUD_ACCESS_SECRET).update(signed).digest('base64'));
  form.set('sample_bytes', String(file.size));
  form.set('sample', file, 'a.wav');
  const { status, metadata } = await getJson(`https://${ACRCLOUD_HOST}/v1/identify`, {
    method: 'POST',
    body: form,
  });
  if (status.code === 1001) return null;
  if (status.code !== 0) throw new HttpError(502, status.msg);
  const track = metadata?.music?.[0];
  if (!track) return null;
  const release = await releaseOf(track.external_ids?.isrc);
  return {
    title: track.title,
    artist: track.artists.map((a) => a.name).join(', '),
    duration_ms: track.duration_ms ?? release.duration_ms ?? null,
    art: release.art ?? null,
  };
}

/** The first song that one of `services` names, without waiting for the others. */
const firstMatch = (services, samples, tried) =>
  Promise.any(
    services.map(async ([name, ask]) => {
      let outcome = 'no match';
      const song = await ask(samples).catch((error) => {
        outcome = error.name === 'TimeoutError' ? 'no answer' : error.message;
      });
      if (song) return song;
      tried.push(`${name}: ${outcome}`);
      throw outcome;
    }),
  ).catch(() => null);

async function recognize(file, last) {
  let samples = await toSamples(file);
  // A whole video that the app could not read: only its middle.
  const spare = samples.length - RATE * 15;
  if (spare > 0) samples = samples.slice(spare >> 1, (spare >> 1) + RATE * 6);
  // Without automatic gain, a microphone may be very quiet.
  if (!samples.some((s) => Math.abs(s) > 30)) return { song: null, silent: true, tried: [] };
  const { ACRCLOUD_HOST, ACRCLOUD_ACCESS_KEY, ACRCLOUD_ACCESS_SECRET, AUDD_TOKEN } = process.env;
  const own = [];
  if (ACRCLOUD_HOST && ACRCLOUD_ACCESS_KEY && ACRCLOUD_ACCESS_SECRET) own.push(['ACRCloud', askACRCloud]);
  if (AUDD_TOKEN) own.push(['AudD', askAudD]);
  const free = [['Shazam', askShazam]];
  if (last && !AUDD_TOKEN) free.push(['AudD', askAudD]);
  const tried = [];
  const song =
    (await firstMatch(own, samples, tried)) ?? (await firstMatch(free, samples, tried));
  return { song, silent: false, tried };
}

module.exports = async (req, res) => {
  const reply = (status, body) => {
    res.writeHead(status, {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
    });
    res.end(JSON.stringify(body));
  };
  try {
    if (req.method !== 'POST') throw new HttpError(405, 'only POST is allowed');
    const last = new URL(req.url, 'http://localhost').searchParams.get('last') === '1';
    reply(200, await recognize(await readBody(req), last));
  } catch (error) {
    reply(error.status ?? 502, { error: error.message });
  }
};
