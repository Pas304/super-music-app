// Asks Spotify itself, so not part of `npm test`. Run with: node test/live_spotify.mjs [playlist/<id> or album/<id>]
import assert from 'node:assert/strict';
import http from 'node:http';
import proxy from '../api/proxy.js';

const server = http.createServer(proxy).listen(0, '127.0.0.1', async () => {
  try {
    // "Rock Classics", which has had 200 songs for years.
    const path = process.argv[2] ?? 'playlist/37i9dQZF1DWXRqgorJj26U';
    const started = Date.now();
    const answer = await (await fetch(`http://127.0.0.1:${server.address().port}/api/proxy?spotify=${path}`)).json();
    assert.equal(answer.error, undefined);
    const { name, total, tracks } = answer;
    console.log(`${name}: ${tracks.length} of ${total} songs in ${Date.now() - started} ms`);
    console.log('last:', tracks.at(-1));
    assert.equal(tracks.length, total);
    if (!process.argv[2]) assert.ok(total >= 150);
    assert.ok(tracks.every((t) => t.title && typeof t.artist === 'string'));
    console.log('without a length:', tracks.filter((t) => !t.durationMs).length);
  } finally {
    server.close();
  }
});
