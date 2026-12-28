// Lets the web version reach services that refuse requests from browsers.
//   /api/proxy?path=search/tracks&q=…   the few API calls that the app makes
//   /api/proxy?stream=<track id>        the audio, with byte ranges
//   /stream/<track id>.m3u8             the same as a list of pieces, for players that take one
//   /api/proxy?music=<query>            songs on YouTube Music
//   /api/proxy?youtube=<playlist id>    a public YouTube playlist; &more=<token> for its next page
//   /api/proxy?apple=us/album/<id>      a public Apple Music playlist or album
//   /api/proxy?deezer=artist/1/top      Deezer's public catalogue
//   /api/proxy?lyrics=lrclib/search     lyrics from LRCLIB, NetEase or lyrics.ovh
// It fetches nothing else, so that it cannot be used to reach other sites.
const API = 'https://api-v2.soundcloud.com/';
const PATHS = /^(search\/tracks|tracks\/\d+(\/related)?)$/;
const DEEZER = /^(search(\/artist)?|artist\/\d+\/(top|albums)|album\/\d+\/tracks)$/;
const APPLE = /^[a-z]{2}\/(playlist|album)\/(pl\.[\w-]+|\d+)$/;
const LYRICS = {
  'lrclib/get': 'https://lrclib.net/api/get',
  'lrclib/search': 'https://lrclib.net/api/search',
  'netease/search/get': 'https://music.163.com/api/search/get',
  'netease/song/lyric': 'https://music.163.com/api/song/lyric',
};
const CHUNK = 1 << 20;

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

async function get(url, headers = {}, init = {}) {
  const response = await fetch(url, {
    ...init,
    headers: { 'User-Agent': 'FlutterMusicPlayer/0.1', ...headers },
    signal: AbortSignal.timeout(15000),
  });
  if (!response.ok) {
    throw new HttpError(response.status, `${new URL(url).host} returned ${response.status}`);
  }
  return response;
}

// Kept while Vercel keeps this instance running.
let clientId;
const files = new Map();

async function findClientId() {
  const page = await (await get('https://soundcloud.com/discover')).text();
  const scripts = page.match(/https:\/\/a-v2\.sndcdn\.com\/assets\/[\w./-]+\.js/g) ?? [];
  // It has always been in one of the last scripts.
  for (const script of [...new Set(scripts)].reverse()) {
    const id = (await (await get(script)).text()).match(/client_id[:=]"?(\w{32})\b/);
    if (id) return id[1];
  }
  throw new HttpError(502, 'SoundCloud changed its website');
}

async function api(path, query = {}) {
  const ask = async () => {
    clientId ??= findClientId();
    const id = await clientId.catch((error) => {
      clientId = undefined;
      throw error;
    });
    const url = `${API}${path}?${new URLSearchParams({ ...query, client_id: id })}`;
    return (await get(url)).json();
  };
  try {
    return await ask();
  } catch (error) {
    if (error.status !== 401 && error.status !== 403) throw error;
    // The website changes its ID now and then.
    clientId = undefined;
    return ask();
  }
}

/** The address of the best complete, unencrypted stream, as the app picks it. */
async function findStream(id, light) {
  const track = await api(`tracks/${id}`);
  const order = light ? ['aac_96k', 'mp3', 'aac_160k'] : ['aac_160k', 'mp3', 'aac_96k'];
  const rank = (s) => order.findIndex((p) => s.preset.startsWith(p)) >>> 0; // Unknown ones last.
  // A whole file before the same thing in pieces.
  const whole = (s) => (s.format.protocol === 'progressive' ? 0 : 1);
  const clip = track.duration < 60000 && track.full_duration > 90000;
  const [best] = clip || ['SNIP', 'BLOCK'].includes(track.policy)
    ? []
    : (track.media?.transcodings ?? [])
        .filter(
          (s) =>
            !s.snipped &&
            !s.preset.startsWith('abr') &&
            ['hls', 'progressive'].includes(s.format.protocol),
        )
        .sort((a, b) => rank(a) - rank(b) || whole(a) - whole(b));
  if (!best) throw new HttpError(404, 'SoundCloud only offers a preview of it');
  const { url } = await api(new URL(best.url).pathname.slice(1), {
    track_authorization: track.track_authorization,
  });
  return { url, hls: best.format.protocol === 'hls', type: best.format.mime_type.split(';')[0] };
}

/** The list of a song's pieces. It can be kept: they last two hours, SoundCloud's address for it five minutes. */
async function sendPlaylist(res, id, light) {
  const { url, hls } = await findStream(id, light);
  if (!hls) {
    res.setHeader('Cache-Control', 'no-store');
    return res.writeHead(302, { Location: url }).end();
  }
  const absolute = (address) => new URL(address, url).href;
  const list = (await (await get(url)).text())
    .replace(/URI="([^"]+)"/g, (_, address) => `URI="${absolute(address)}"`)
    .replace(/^[^#\s].*$/gm, (address) => absolute(address.trim()));
  res.setHeader('Content-Type', 'application/vnd.apple.mpegurl');
  res.setHeader('Cache-Control', 'public, max-age=1800, s-maxage=1800');
  res.end(list);
}

/** The pieces of an HLS stream with their sizes: together they are one file. */
async function openPieces({ url, type }) {
  const list = await (await get(url)).text();
  if (/#EXT-X-(KEY|STREAM-INF|BYTERANGE)/.test(list)) {
    throw new HttpError(502, 'this kind of stream is not supported');
  }
  const init = list.match(/#EXT-X-MAP:URI="([^"]+)"/);
  const lines = list.split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
  const urls = [...(init ? [init[1]] : []), ...lines].map((u) => new URL(u, url).href);
  const pieces = await Promise.all(
    urls.map(async (u) => {
      const response = await fetch(u, { method: 'HEAD', signal: AbortSignal.timeout(15000) });
      const size = Number(response.headers.get('content-length'));
      if (!response.ok || !size) throw new HttpError(502, 'the stream has a missing piece');
      return { url: u, size };
    }),
  );
  return { type, pieces, size: pieces.reduce((sum, p) => sum + p.size, 0) };
}

/** The bytes from `start` up to and including `end`. */
async function read({ pieces }, start, end) {
  const wanted = [];
  let offset = 0;
  for (const { url, size } of pieces) {
    const from = Math.max(start - offset, 0);
    const to = Math.min(end - offset, size - 1);
    if (from <= to) wanted.push(get(url, { Range: `bytes=${from}-${to}` }).then((r) => r.arrayBuffer()));
    offset += size;
  }
  return Buffer.concat((await Promise.all(wanted)).map((b) => Buffer.from(b)));
}

/** "bytes=a-b", "bytes=a-" or "bytes=-n"; null if it lies outside the file. */
function parseRange(header, size) {
  const match = /^bytes=(\d*)-(\d*)$/.exec(header ?? 'bytes=0-');
  if (!match || (!match[1] && !match[2])) return null;
  const start = match[1] ? Number(match[1]) : Math.max(size - Number(match[2]), 0);
  const end = match[1] && match[2] ? Math.min(Number(match[2]), size - 1) : size - 1;
  return start <= end ? { start, end } : null;
}

async function stream(req, res, id, light) {
  // Safari, Chrome on Android and new Chromes play HLS themselves. That starts
  // sooner and keeps the audio off this server; the others get the joined file.
  const agent = req.headers['user-agent'] ?? '';
  const chrome = /Chrome\/(\d+)/.exec(agent);
  const native =
    /AppleWebKit/.test(agent) && (!chrome || chrome[1] >= 142 || /Android/.test(agent));
  const key = `${id} ${light}`;
  let entry = files.get(key);
  if (native || !entry || entry.until < Date.now()) {
    const open = findStream(id, light).then((found) =>
      // SoundCloud's own servers answer byte ranges: no need to pass those on.
      native || !found.hls ? { redirect: found.url } : openPieces(found),
    );
    entry = { open, until: Date.now() + 30 * 60 * 1000 };
    // Players send several requests at once; the later ones wait for this one.
    if (files.size > 200) files.clear();
    if (!native) files.set(key, entry);
  }
  let file;
  try {
    file = await entry.open;
  } catch (error) {
    files.delete(key);
    throw error;
  }
  if (file.redirect) {
    // These links expire within minutes.
    files.delete(key);
    res.setHeader('Cache-Control', 'no-store');
    res.writeHead(302, { Location: file.redirect }).end();
    return;
  }
  const { size, type } = file;
  const range = parseRange(req.headers.range, size);
  res.setHeader('Accept-Ranges', 'bytes');
  if (!range) {
    res.writeHead(416, { 'Content-Range': `bytes */${size}` }).end();
    return;
  }
  res.setHeader('Content-Type', type);
  if (!req.headers.range) {
    res.writeHead(200, { 'Content-Length': size });
    for (let at = 0; req.method !== 'HEAD' && at < size && !res.destroyed; at += CHUNK) {
      const part = await read(file, at, Math.min(at + CHUNK, size) - 1);
      if (!res.write(part)) {
        await new Promise((resume) => res.once('drain', resume).once('close', resume));
      }
    }
    res.end();
    return;
  }
  // At most one chunk: players ask for the next one, and a paused song does not
  // keep the function running.
  const end = Math.min(range.end, range.start + CHUNK - 1);
  const body = req.method === 'HEAD' ? undefined : await read(file, range.start, end);
  res.writeHead(206, {
    'Content-Range': `bytes ${range.start}-${end}/${size}`,
    'Content-Length': end - range.start + 1,
  });
  res.end(body);
}

async function askMusic(what, question) {
  const body = JSON.stringify({
    context: { client: { clientName: 'WEB_REMIX', clientVersion: '1.20240101.01.00', hl: 'en' } },
    ...question,
  });
  const url = `https://music.youtube.com/youtubei/v1/${what}?prettyPrint=false`;
  return (await get(url, { 'Content-Type': 'application/json' }, { method: 'POST', body })).json();
}

const SONGS = 'EgWKAQIIAWoKEAkQBRAKEAMQBA==';
const ARTISTS = 'EgWKAQIgAWoKEAkQChAFEAMQBA==';

/** An artist's page, or the credits of a song. */
function readAbout(id) {
  if (!/^(UC|MPTC)[\w-]+$/.test(id)) throw new HttpError(400, 'unknown request');
  return askMusic('browse', { browseId: id });
}

function readYouTube(list, more) {
  if (!/^[\w-]+$/.test(list) || !/^[\w%=-]*$/.test(more ?? '')) throw new HttpError(400, 'unknown request');
  return askMusic('browse', more ? { continuation: more } : { browseId: `VL${list}` });
}

async function readApple(path) {
  if (!APPLE.test(path)) throw new HttpError(400, 'unknown request');
  const page = await (await get(`https://music.apple.com/${path}`)).text();
  const data = page.match(/<script[^>]*id="serialized-server-data"[^>]*>(.*?)<\/script>/s);
  if (!data) throw new HttpError(502, 'Apple Music changed its page');
  return JSON.parse(data[1]);
}

async function searchDeezer(path, query) {
  if (!DEEZER.test(path)) throw new HttpError(400, 'unknown request');
  return (await get(`https://api.deezer.com/${path}?${new URLSearchParams(query)}`)).json();
}

async function findLyrics(source, { artist, title, ...query }) {
  if (source === 'ovh' && artist && title) {
    const path = [artist, title].map(encodeURIComponent).join('/');
    return (await get(`https://api.lyrics.ovh/v1/${path}`)).json();
  }
  if (!Object.hasOwn(LYRICS, source)) throw new HttpError(400, 'unknown request');
  return (await get(`${LYRICS[source]}?${new URLSearchParams(query)}`)).json();
}

module.exports = async (req, res) => {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Headers', 'Range');
  res.setHeader('Access-Control-Expose-Headers', 'Content-Length, Content-Range, Accept-Ranges');
  if (req.method === 'OPTIONS') return res.writeHead(204).end();
  const { pathname, searchParams } = new URL(req.url, 'http://localhost');
  const query = Object.fromEntries(searchParams);
  const { path, stream: id, hls = /^\/stream\/(\d+)\.m3u8$/.exec(pathname)?.[1], light, music, artists, about, youtube, more, apple, deezer, lyrics, ...rest } = query;
  try {
    if (!['GET', 'HEAD'].includes(req.method)) throw new HttpError(405, 'only GET is allowed');
    if (/^\d+$/.test(id ?? '')) return await stream(req, res, id, light === '1');
    if (/^\d+$/.test(hls ?? '')) return await sendPlaylist(res, hls, light === '1');
    let answer;
    let keep = 86400;
    if (music) answer = await askMusic('search', { query: music, params: SONGS });
    else if (artists) answer = await askMusic('search', { query: artists, params: ARTISTS });
    else if (about) answer = await readAbout(about);
    else if (youtube || apple) {
      answer = await (youtube ? readYouTube(youtube, more) : readApple(apple));
      keep = 300; // People change their playlists.
    } else if (deezer) answer = await searchDeezer(deezer, rest);
    else if (lyrics) answer = await findLyrics(lyrics, rest);
    else if (PATHS.test(path ?? '')) {
      answer = await api(path, rest);
      keep = 300;
    } else throw new HttpError(400, 'unknown request');
    const body = JSON.stringify(answer);
    res.setHeader('Content-Type', 'application/json; charset=utf-8');
    // Deezer's and NetEase's refusals come as normal answers.
    res.setHeader('Cache-Control', answer.error || (answer.code ?? 200) !== 200 ? 'no-store' : `s-maxage=${keep}`);
    res.end(body);
  } catch (error) {
    if (res.headersSent) return res.destroy();
    const status = error.status ?? 502;
    res.writeHead(status, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ error: error.message }));
  }
};
