// Names the song in a recording.
//   POST /api/recognize          the recording: WebM, MP4 or WAV, whole from its start
//   POST /api/recognize?last=1   the same, and asks AudD too, whose free answers are few
// Answers {song: {title, artist, duration_ms, art} or null, silent}.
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

/** Any format as 16-bit samples, one channel, RATE per second. */
async function toSamples(file) {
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
    signal: AbortSignal.timeout(8000),
  });
  if (!response.ok) {
    throw new HttpError(502, `${new URL(url).host} returned ${response.status}`);
  }
  return response.json();
}

/** Tells the studio version apart from others of the same name. */
async function lengthOf(isrc) {
  if (!/^\w{12}$/.test(isrc ?? '')) return null;
  const track = await getJson(`https://api.deezer.com/track/isrc:${isrc}`).catch(() => ({}));
  return track.duration ? track.duration * 1000 : null;
}

async function askShazam(samples) {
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
    duration_ms: await lengthOf(track.isrc),
    art: track.images?.coverart?.replace(/\d+x\d+\w*\.jpg$/, '600x600bb.jpg') ?? null,
  };
}

function wavFile(samples) {
  const head = Buffer.alloc(44);
  head.write('RIFF');
  head.writeUInt32LE(36 + samples.byteLength, 4);
  head.write('WAVEfmt ', 8);
  head.writeUInt32LE(16, 16);
  head.writeUInt16LE(1, 20); // Uncompressed.
  head.writeUInt16LE(1, 22); // One channel.
  head.writeUInt32LE(RATE, 24);
  head.writeUInt32LE(RATE * 2, 28);
  head.writeUInt16LE(2, 32);
  head.writeUInt16LE(16, 34);
  head.write('data', 36);
  head.writeUInt32LE(samples.byteLength, 40);
  return new Blob([head, samples]);
}

async function askAudD(samples) {
  const form = new FormData();
  // The public test token names about 10 songs a day.
  form.set('api_token', process.env.AUDD_TOKEN || 'test');
  form.set('return', 'apple_music');
  form.set('file', wavFile(samples), 'a.wav');
  const { error, result } = await getJson('https://api.audd.io/', { method: 'POST', body: form });
  if (error) {
    const spent = [901, 902].includes(error.error_code);
    throw new HttpError(502, spent ? "today's free AudD lookups are used up" : error.error_message);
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

async function recognize(file, last) {
  const samples = await toSamples(file);
  if (!samples.some((s) => Math.abs(s) > 150)) return { song: null, silent: true };
  const answers = await Promise.allSettled([
    askShazam(samples),
    ...(last ? [askAudD(samples)] : []),
  ]);
  const song = answers.map((a) => a.value).find(Boolean) ?? null;
  // One that does not know the song is an answer; it takes all to fail.
  if (!song && answers.every((a) => a.status === 'rejected')) throw answers[0].reason;
  return { song, silent: false };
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
