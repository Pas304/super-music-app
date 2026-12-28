// Run with: node --test test/proxy_test.mjs
import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';
import proxy from '../api/proxy.js';

const real = globalThis.fetch;
const file = Buffer.from(Array.from({ length: 30 }, (_, i) => i));

// SoundCloud with one song in three pieces of ten bytes.
globalThis.fetch = async (input, init = {}) => {
  const url = new URL(input);
  if (url.hostname === '127.0.0.1') return real(input, init);
  if (url.pathname === '/discover') return new Response('https://a-v2.sndcdn.com/assets/a.js');
  if (url.pathname === '/assets/a.js') return new Response(`client_id:"${'x'.repeat(32)}"`);
  if (url.pathname === '/tracks/1') {
    const format = { protocol: 'hls', mime_type: 'audio/mp4; codecs="mp4a.40.2"' };
    return Response.json({
      policy: 'MONETIZE',
      media: { transcodings: [{ preset: 'aac_160k', format, url: 'https://api-v2.soundcloud.com/media/1' }] },
    });
  }
  if (url.pathname === '/tracks/2') return Response.json({ policy: 'SNIP' });
  if (url.pathname === '/media/1') return Response.json({ url: 'https://cdn.test/list' });
  if (url.pathname === '/list') {
    return new Response('#EXTM3U\n#EXT-X-MAP:URI="/p0"\n#EXTINF:1,\n/p1\n#EXTINF:1,\n/p2\n');
  }
  const part = file.subarray(url.pathname[2] * 10, url.pathname[2] * 10 + 10);
  if (init.method === 'HEAD') return new Response(null, { headers: { 'content-length': '10' } });
  const [, from, to] = /bytes=(\d+)-(\d+)/.exec(init.headers.Range);
  return new Response(part.subarray(+from, +to + 1), { status: 206 });
};

test('joins the pieces of a song and answers byte ranges', async (t) => {
  const server = http.createServer(proxy).listen(0, '127.0.0.1');
  t.after(() => server.close());
  await new Promise((r) => server.once('listening', r));
  const ask = (query, headers = {}) =>
    fetch(`http://127.0.0.1:${server.address().port}/api/proxy?${query}`, { headers, redirect: 'manual' });
  const bytes = async (r) => [...new Uint8Array(await r.arrayBuffer())];

  const whole = await ask('stream=1');
  assert.equal(whole.status, 200);
  assert.equal(whole.headers.get('access-control-allow-origin'), '*');
  assert.deepEqual(await bytes(whole), [...file]);

  const middle = await ask('stream=1', { Range: 'bytes=8-21' });
  assert.equal(middle.status, 206);
  assert.equal(middle.headers.get('content-range'), 'bytes 8-21/30');
  assert.deepEqual(await bytes(middle), [...file.subarray(8, 22)]);

  assert.deepEqual(await bytes(await ask('stream=1', { Range: 'bytes=-3' })), [27, 28, 29]);
  assert.equal((await ask('stream=1', { Range: 'bytes=30-' })).status, 416);
  assert.equal((await ask('stream=2')).status, 404);
  for (const path of ['me', 'tracks/1/../../me', 'https://example.com/']) {
    assert.equal((await ask(`path=${encodeURIComponent(path)}`)).status, 400);
  }
  // The list can be kept, so it has to name its pieces in full.
  for (const path of ['/stream/1.m3u8', '/api/proxy?hls=1']) {
    const list = await fetch(`http://127.0.0.1:${server.address().port}${path}`);
    assert.equal(list.headers.get('content-type'), 'application/vnd.apple.mpegurl');
    assert.match(list.headers.get('cache-control'), /s-maxage=1800/);
    assert.equal(
      await list.text(),
      '#EXTM3U\n#EXT-X-MAP:URI="https://cdn.test/p0"\n#EXTINF:1,\nhttps://cdn.test/p1\n#EXTINF:1,\nhttps://cdn.test/p2\n',
    );
  }
  const gone = await ask('hls=2');
  assert.equal(gone.status, 404);
  assert.equal(gone.headers.get('cache-control'), null);

  const location = async (agent) =>
    (await ask('stream=1', { 'User-Agent': agent })).headers.get('location');
  assert.equal(await location('AppleWebKit/605 Version/18 Safari/604'), 'https://cdn.test/list');
  assert.equal(await location('AppleWebKit/537 Chrome/150.0 Safari/537'), 'https://cdn.test/list');
  assert.equal(await location('AppleWebKit/537 Chrome/120.0 Safari/537'), null);
  assert.equal(await location('Gecko/20100101 Firefox/140.0'), null);
});

test('relays only the catalogue lookups that the app makes', async (t) => {
  const songcloud = globalThis.fetch;
  const asked = [];
  globalThis.fetch = async (input, init = {}) => {
    const url = new URL(input);
    if (url.hostname === '127.0.0.1') return real(input, init);
    asked.push([init.method ?? 'GET', url.hostname + url.pathname + url.search, init.body]);
    if (url.hostname === 'music.apple.com') {
      return new Response('<p><script type="application/json" id="serialized-server-data">{"data":[1]}</script>');
    }
    return Response.json(url.pathname.endsWith('/top') ? { error: { code: 4 } } : { data: [] });
  };
  const server = http.createServer(proxy).listen(0, '127.0.0.1');
  t.after(() => {
    server.close();
    globalThis.fetch = songcloud;
  });
  await new Promise((r) => server.once('listening', r));
  const ask = (query) => fetch(`http://127.0.0.1:${server.address().port}/api/proxy?${query}`);

  const search = await ask('deezer=search/artist&q=a%26b&limit=10');
  assert.equal(search.headers.get('cache-control'), 's-maxage=86400');
  assert.equal(asked[0][1], 'api.deezer.com/search/artist?q=a%26b&limit=10');
  assert.equal((await ask('deezer=artist/1/top')).headers.get('cache-control'), 'no-store');
  await ask('music=loser');
  assert.equal(asked[2][0], 'POST');
  assert.equal(JSON.parse(asked[2][2]).query, 'loser');

  const before = asked.length;
  assert.equal((await ask('youtube=PL-1_a')).headers.get('cache-control'), 's-maxage=300');
  assert.equal(asked.at(-1)[1], 'music.youtube.com/youtubei/v1/browse?prettyPrint=false');
  assert.equal(JSON.parse(asked.at(-1)[2]).browseId, 'VLPL-1_a');
  await ask('youtube=PL-1_a&more=4qmF%253D');
  assert.equal(JSON.parse(asked.at(-1)[2]).continuation, '4qmF%3D');
  assert.deepEqual(await (await ask('apple=us/playlist/pl.u-1a')).json(), { data: [1] });
  assert.equal(asked.at(-1)[1], 'music.apple.com/us/playlist/pl.u-1a');
  for (const bad of ['youtube=a/b', 'youtube=a&more=%22', 'apple=us/artist/1', 'apple=us/album/../1', 'apple=//example.com']) {
    assert.equal((await ask(bad)).status, 400, bad);
  }
  assert.equal(asked.splice(before).length, 3);
  for (const path of ['user/me', 'artist/1/../../user/me', '//example.com/search']) {
    assert.equal((await ask(`deezer=${encodeURIComponent(path)}`)).status, 400);
  }
  assert.equal(asked.length, 3);

  await ask('artists=AC%2FDC');
  await ask('about=MPTCa_-1');
  const [artists, about] = asked.splice(3).map((a) => JSON.parse(a[2]));
  assert.equal(artists.query, 'AC/DC');
  assert.equal(about.browseId, 'MPTCa_-1');
  assert.equal((await ask('about=FEmusic_home')).status, 400);

  await ask('lyrics=lrclib/search&track_name=a%26b&artist_name=c');
  await ask('lyrics=netease/song/lyric&id=1&lv=1');
  await ask('lyrics=ovh&artist=AC%2FDC&title=T.N.T.');
  assert.deepEqual(asked.slice(3).map((a) => a[1]), [
    'lrclib.net/api/search?track_name=a%26b&artist_name=c',
    'music.163.com/api/song/lyric?id=1&lv=1',
    'api.lyrics.ovh/v1/AC%2FDC/T.N.T.',
  ]);
  for (const source of ['lrclib/publish', 'netease/../x', 'constructor', 'ovh']) {
    assert.equal((await ask(`lyrics=${encodeURIComponent(source)}`)).status, 400);
  }
  assert.equal(asked.length, 6);
});

test('reads every song of a Spotify playlist, not only the 100 on its page', async (t) => {
  const before = globalThis.fetch;
  const id = (i) => `${i}`.padStart(22, '0');
  const uri = (i) => `spotify:track:${id(i)}`;
  const page = (state) => new Response(`<script id="__NEXT_DATA__" type="application/json">${JSON.stringify({ props: { pageProps: { state } } })}</script>`);
  const settings = { session: { accessToken: 'visitor' } };
  let named = true;
  let listed = true;
  let busy = 0;
  let most = 0;
  globalThis.fetch = async (input, init = {}) => {
    const url = new URL(input);
    if (url.hostname === '127.0.0.1') return real(input, init);
    if (url.hostname === 'open.spotify.com') {
      const [, , kind, of] = url.pathname.split('/');
      if (kind === 'track') return page({ data: { entity: { title: `T${+of}`, artists: [{ name: 'A' }, { name: 'B' }], duration: 5 } } });
      if (+of === 404) return page(undefined);
      const rows = kind === 'album' ? 2 : 100;
      const trackList = Array.from({ length: rows }, (_, i) => ({ uri: uri(i), title: `T${i}`, subtitle: 'A,\u00a0B', duration: 5 }));
      return page({ settings, data: { entity: { name: 'Long', coverArt: { sources: [{ url: 'cover' }] }, trackList } } });
    }
    assert.equal(init.headers.Authorization, 'Bearer visitor');
    if (url.hostname === 'spclient.wg.spotify.com') {
      if (!listed) return new Response('', { status: 429 });
      const items = Array.from({ length: 1030 }, (_, i) => ({ uri: uri(i) }));
      items.push({ uri: 'spotify:episode:x' }, { uri: 'spotify:local:Me+%26+You::Own%3A+file:61' }, { uri: uri(0) });
      return Response.json({ contents: { items } });
    }
    assert.equal(url.hostname, 'api-partner.spotify.com');
    const { uris, offset } = JSON.parse(url.searchParams.get('variables'));
    if (url.searchParams.get('operationName') === 'queryAlbum') {
      const items = Array.from({ length: Math.min(300, 350 - offset) }, (_, i) => ({ track: { uri: uri(offset + i) } }));
      return Response.json({ data: { albumUnion: { tracksV2: { totalCount: 350, items } } } });
    }
    if (!named) return Response.json({ errors: [{ message: 'PersistedQueryNotFound' }] });
    assert.ok(uris.length <= 50);
    most = Math.max(most, ++busy);
    await new Promise((r) => setTimeout(r, 1));
    busy--;
    const tracks = uris.map((u) => {
      const i = +u.split(':')[2];
      const sources = [{ url: 'small', width: 64 }, { url: `art${i}`, width: 640 }];
      return {
        name: `T${i}`,
        artists: { items: [{ profile: { name: 'A' } }, { profile: { name: 'B' } }] },
        albumOfTrack: { name: 'Record', coverArt: { sources } },
        duration: { totalMilliseconds: 1000 + i },
      };
    });
    return Response.json({ data: { tracks } });
  };
  const server = http.createServer(proxy).listen(0, '127.0.0.1');
  t.after(() => {
    server.close();
    globalThis.fetch = before;
  });
  await new Promise((r) => server.once('listening', r));
  const ask = (path) => fetch(`http://127.0.0.1:${server.address().port}/api/proxy?spotify=${path}`);

  const all = await (await ask(`playlist/${id(1)}`)).json();
  assert.equal(all.name, 'Long');
  assert.equal(all.total, 1031);
  assert.deepEqual(all.tracks.slice(0, 1030).map((s) => s.title), Array.from({ length: 1030 }, (_, i) => `T${i}`));
  assert.deepEqual(all.tracks[150], { title: 'T150', artist: 'A, B', album: 'Record', durationMs: 1150, artworkUrl: 'art150' });
  assert.deepEqual(all.tracks[1030], { title: 'Own: file', artist: 'Me & You', album: null, durationMs: 61000, artworkUrl: null });
  assert.equal(most, 4);
  assert.equal((await (await ask(`album/${id(1)}`)).json()).tracks.length, 350);

  // Without the names of the web player's questions, one page per song.
  named = false;
  const slow = await (await ask(`playlist/${id(1)}`)).json();
  assert.equal(slow.tracks.length, 1031);
  assert.equal(slow.tracks[500].title, 'T500');

  // An error rather than the first 100 songs as if they were all.
  listed = false;
  assert.equal((await ask(`playlist/${id(1)}`)).status, 429);
  assert.equal((await ask(`playlist/${id(404)}`)).status, 404);
  for (const bad of ['playlist/x', `track/${id(1)}`, `playlist/${id(1)}/../x`]) assert.equal((await ask(bad)).status, 400, bad);
});
