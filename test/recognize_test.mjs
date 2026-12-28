// Run with: npm test
import assert from 'node:assert/strict';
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
  ['tone.mp4', 'audio/mp4'], // As iPhones record.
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
    });
    assert.deepEqual(asked.map((a) => a.host), ['amp.shazam.com', 'api.deezer.com']);

    const { signature } = JSON.parse(asked[0].body);
    assert.ok(signature.samplems >= 900 && signature.samplems <= 1600, `${signature.samplems} ms`);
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

test('AudD is asked only at the end, and one failure does not hide the other', async (t) => {
  const fake = {
    'amp.shazam.com': () => Response.json({ matches: [] }),
    'api.audd.io': () => Response.json({ status: 'success', result: { title: 'C', artist: 'D' } }),
  };
  const { asked, send } = await serve(t, fake);
  const mp4 = read('tone.mp4');
  assert.equal((await send(mp4, 'audio/mp4')).song, null);
  assert.deepEqual(asked.map((a) => a.host), ['amp.shazam.com']);
  assert.equal((await send(mp4, 'audio/mp4', '?last=1')).song.title, 'C');

  fake['amp.shazam.com'] = undefined;
  assert.equal((await send(mp4, 'audio/mp4', '?last=1')).song.title, 'C');
  assert.equal((await send(mp4, 'audio/mp4')).status, 502);

  fake['amp.shazam.com'] = () => Response.json({ matches: [] });
  fake['api.audd.io'] = () => Response.json({ status: 'error', error: { error_code: 901 } });
  const spent = await send(mp4, 'audio/mp4', '?last=1');
  assert.deepEqual([spent.status, spent.song], [200, null]);
});

test('silence and other files ask nobody', async (t) => {
  const { asked, send } = await serve(t, {});
  const quiet = Buffer.alloc(44 + 32000);
  quiet.write('RIFF');
  quiet.writeUInt32LE(36 + 32000, 4);
  quiet.write('WAVEfmt ', 8);
  for (const [at, value] of [[16, 16], [24, 16000], [28, 32000], [40, 32000]]) quiet.writeUInt32LE(value, at);
  for (const [at, value] of [[20, 1], [22, 1], [32, 2], [34, 16]]) quiet.writeUInt16LE(value, at);
  quiet.write('data', 36);
  assert.deepEqual(await send(quiet, 'audio/wav'), { status: 200, song: null, silent: true });
  assert.equal((await send('<html>', 'audio/mp4')).status, 415);
  assert.equal((await send(Buffer.alloc((4 << 20) + 1), 'audio/webm')).status, 413);
  assert.deepEqual(asked, []);
});
