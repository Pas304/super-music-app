// Run with: npm test
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import test from 'node:test';
import zlib from 'node:zlib';
import recognize from '../api/recognize.js';

const real = globalThis.fetch;
const read = (name) => fs.readFileSync(new URL(`fixtures/${name}`, import.meta.url));

/** Answers as `fake` says, by host, and keeps what was asked. */
async function serve(t, fake) {
  const asked = [];
  globalThis.fetch = async (input, init = {}) => {
    const url = new URL(input);
    if (url.hostname === '127.0.0.1') return real(input, init);
    asked.push({ host: url.hostname, body: init.body });
    return fake[url.hostname]?.() ?? new Response(null, { status: 500 });
  };
  const server = http.createServer(recognize).listen(0, '127.0.0.1');
  t.after(() => {
    server.close();
    globalThis.fetch = real;
  });
  await new Promise((r) => server.once('listening', r));
  const send = async (body, type, query = '') => {
    const url = `http://127.0.0.1:${server.address().port}/api/recognize${query}`;
    const response = await fetch(url, { method: 'POST', body, headers: { 'Content-Type': type } });
    return { status: response.status, ...(await response.json()) };
  };
  return { asked, send };
}

const shazam = () =>
  Response.json({
    track: {
      title: 'A',
      subtitle: 'B',
      isrc: 'GBUM71403885',
      images: { coverart: 'https://x.mzstatic.com/a.jpg/400x400cc.jpg' },
    },
  });

// Browser recordings of a 1000 Hz tone, cut off while still recording.
for (const [name, type] of [
  ['tone.mp4', 'audio/mp4'],
  ['tone.webm', 'audio/webm;codecs=opus'],
]) {
  test(`${type} is fingerprinted and named`, async (t) => {
    const { asked, send } = await serve(t, {
      'amp.shazam.com': shazam,
      'api.deezer.com': () => Response.json({ duration: 200 }),
    });
    assert.deepEqual(await send(read(name), type), {
      status: 200,
      song: { title: 'A', artist: 'B', duration_ms: 200000, art: 'https://x.mzstatic.com/a.jpg/600x600bb.jpg' },
      silent: false,
      tried: [],
    });
    assert.deepEqual(asked.map((a) => a.host), ['amp.shazam.com', 'api.deezer.com']);

    const { signature } = JSON.parse(asked[0].body);
    assert.ok(signature.samplems >= 2400 && signature.samplems <= 3700, `${signature.samplems} ms`);
    const print = Buffer.from(signature.uri.split(',')[1], 'base64');
    assert.equal(print.readUInt32LE(4), zlib.crc32(print.subarray(8)));
    assert.equal(print.readUInt32LE(8), print.length - 48);
    // The first peaks are of the band around 1000 Hz, at that frequency.
    const bands = [];
    for (let at = 56; at < print.length; ) {
      const size = print.readUInt32LE(at + 4);
      bands.push([print.readUInt32LE(at) - 0x60030040, print.subarray(at + 8, at + 8 + size)]);
      at += 8 + size + (-size & 3);
    }
    const peaks = bands.find(([band]) => band === 1)[1];
    const hz = Array.from({ length: peaks.length / 5 }, (_, i) => (peaks.readUInt16LE(i * 5 + 3) * 16000) / 2048 / 64);
    assert.ok(hz.some((f) => Math.abs(f - 1000) < 5), `${hz}`);
  });
}

/** A tone as the app sends it: a WAV file of one channel, 16 bits and 16000 Hz. */
function wav(seconds, loud = 16000) {
  const file = Buffer.alloc(44 + seconds * 32000);
  file.write('RIFF');
  file.writeUInt32LE(file.length - 8, 4);
  file.write('WAVEfmt ', 8);
  for (const [at, value] of [[16, 16], [24, 16000], [28, 32000], [40, file.length - 44]]) file.writeUInt32LE(value, at);
  for (const [at, value] of [[20, 1], [22, 1], [32, 2], [34, 16]]) file.writeUInt16LE(value, at);
  file.write('data', 36);
  for (let i = 44; i < file.length; i += 2) file.writeInt16LE(Math.round(loud * Math.sin(i * 0.2)), i);
  return file;
}

test('without keys: Shazam from 2.5 seconds on, and AudD at the end', async (t) => {
  const none = () => Response.json({ matches: [] });
  const fake = {
    'amp.shazam.com': none,
    'api.audd.io': () => Response.json({ status: 'success', result: { title: 'C', artist: 'D' } }),
  };
  const { asked, send } = await serve(t, fake);
  assert.deepEqual((await send(wav(1.5), 'audio/wav')).tried, ['Shazam: needs 2.5 seconds of sound']);
  assert.deepEqual(asked, []);
  assert.deepEqual((await send(wav(3), 'audio/wav')).tried, ['Shazam: no match']);
  assert.equal(JSON.parse(asked[0].body).signature.samplems, 3000);
  assert.deepEqual(asked.map((a) => a.host), ['amp.shazam.com']);
  await send(wav(40), 'audio/wav');
  assert.equal(JSON.parse(asked[1].body).signature.samplems, 6000);
  assert.equal((await send(wav(3), 'audio/wav', '?last=1')).song.title, 'C');

  // One that fails does not hide the other.
  fake['amp.shazam.com'] = () => new Response(null, { status: 429 });
  assert.equal((await send(wav(3), 'audio/wav', '?last=1')).song.title, 'C');
  fake['api.audd.io'] = () => Response.json({ status: 'error', error: { error_code: 901 } });
  const spent = await send(wav(3), 'audio/wav', '?last=1');
  assert.equal(spent.song, null);
  assert.deepEqual(spent.tried.sort(), [
    "AudD: today's lookups are used up",
    'Shazam: too many requests, wait a minute',
  ]);
});

test('with keys: ACRCloud and AudD first, Shazam if they fail', async (t) => {
  Object.assign(process.env, {
    ACRCLOUD_HOST: 'acr.example',
    ACRCLOUD_ACCESS_KEY: 'key',
    ACRCLOUD_ACCESS_SECRET: 'secret',
    AUDD_TOKEN: 'token',
  });
  t.after(() => {
    for (const name of Object.keys(process.env)) if (/^(ACRCLOUD|AUDD)_/.test(name)) delete process.env[name];
  });
  const found = () =>
    Response.json({
      status: { code: 0, msg: 'Success' },
      metadata: {
        music: [{ title: 'E', artists: [{ name: 'F' }, { name: 'G' }], duration_ms: 5, external_ids: { isrc: 'GBUM71403885' } }],
      },
    });
  const fake = {
    'acr.example': found,
    'api.audd.io': () => Response.json({ status: 'success', result: null }),
    'api.deezer.com': () => Response.json({ duration: 200, album: { cover_xl: 'https://x/a.jpg' } }),
    'amp.shazam.com': shazam,
  };
  const { asked, send } = await serve(t, fake);
  assert.deepEqual((await send(wav(1.5), 'audio/wav')).song, {
    title: 'E',
    artist: 'F, G',
    duration_ms: 5,
    art: 'https://x/a.jpg',
  });
  assert.deepEqual(asked.map((a) => a.host).sort(), ['acr.example', 'api.audd.io', 'api.deezer.com']);
  const form = asked.find((a) => a.host === 'acr.example').body;
  const signed = `POST\n/v1/identify\nkey\naudio\n1\n${form.get('timestamp')}`;
  assert.equal(form.get('signature'), crypto.createHmac('sha1', 'secret').update(signed).digest('base64'));
  assert.equal(form.get('sample').size, 48044);
  assert.equal(form.get('sample_bytes'), '48044');
  assert.equal(asked.find((a) => a.host === 'api.audd.io').body.get('api_token'), 'token');

  fake['acr.example'] = () => Response.json({ status: { code: 3001, msg: 'Missing/Invalid Access Key' } });
  assert.equal((await send(wav(3), 'audio/wav')).song.title, 'A');
  fake['amp.shazam.com'] = undefined;
  assert.deepEqual((await send(wav(3), 'audio/wav')).tried.sort(), [
    'ACRCloud: Missing/Invalid Access Key',
    'AudD: no match',
    'Shazam: error 500',
  ]);
});

test('silence and other files ask nobody', async (t) => {
  const { asked, send } = await serve(t, {});
  assert.deepEqual(await send(wav(1.5, 20), 'audio/wav'), { status: 200, song: null, silent: true, tried: [] });
  assert.equal((await send('<html>', 'audio/mp4')).status, 415);
  assert.equal((await send(Buffer.alloc((4 << 20) + 1), 'audio/webm')).status, 413);
  assert.deepEqual(asked, []);
});
