// What the app and the system tell each other: the card on the lock screen, and
// links that were shared with the app. Loaded after `audios` in index.html.

// The audio_service plugin names one picture and calls it 512x512. This makes
// that true, and lets the system pick a size.
if (window.MediaMetadata) {
  const Metadata = window.MediaMetadata;
  const sized = (src, size) =>
    src
      .replace(/\/\d+x\d+-(?=[^/]*$)/, `/${size}x${size}-`) // Deezer
      .replace(/\d+x\d+bb(?=[^/]*$)/, `${size}x${size}bb`) // Apple
      .replace(/=w\d+-h\d+/, `=w${size}-h${size}`); // Google
  window.MediaMetadata = function (init = {}) {
    const art = init.artwork?.length ? init.artwork : [{ src: 'icons/Icon-512.png', sizes: '512x512' }];
    const artwork = art.flatMap((image) =>
      sized(image.src, 1) === image.src
        ? [image]
        : [96, 256, 512].map((size) => ({
            src: sized(image.src, size),
            sizes: `${size}x${size}`,
          })),
    );
    return new Metadata({ title: init.title, artist: init.artist, album: init.album, artwork });
  };
}

/** Whether the app runs from its own icon and not in a browser tab. */
function isInstalled() {
  return navigator.standalone === true || matchMedia('(display-mode: standalone)').matches;
}

/** Whether nothing sounds: a phone pauses a page without telling the app. */
function isSilenced() {
  return audios.size > 0 && [...audios].every((audio) => audio.paused);
}

/** The link, or else the words, that `href` was opened with. See manifest.json. */
function sharedIn(href) {
  const query = new URL(href).searchParams;
  let link = query.get('link')?.replace(/^web\+supermusic:(\/\/)?/, '');
  try {
    link = link && decodeURIComponent(link);
  } catch {
    // Not encoded, but with a percent sign.
  }
  const parts = [link, query.get('url'), query.get('text'), query.get('title')].filter(Boolean);
  return parts.join(' ').match(/https?:\/\/\S+/)?.[0] ?? parts[0];
}

let waiting = sharedIn(location.href);
let tell = null;
// Or else every reload would open it again.
if (waiting) history.replaceState(null, '', location.pathname + location.hash);

/** Calls `listener` with everything that is shared from now on, or was before. */
function onShared(listener) {
  tell = listener;
  if (waiting) tell(waiting);
  waiting = null;
}

// Another launch comes here instead of loading the page anew, which would stop
// the music. The first one is in the address already.
let launches = 0;
window.launchQueue?.setConsumer(({ targetURL }) => {
  window.focus();
  const text = launches++ > 0 && targetURL && sharedIn(targetURL);
  if (text) tell ? tell(text) : (waiting = text);
});
document.addEventListener('visibilitychange', () => document.hidden || window.focus());
