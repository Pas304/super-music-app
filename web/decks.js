// The page's players. An iPhone lets no page fetch the next song once the last
// one has ended on the lock screen, so what the app takes for one <audio> is two:
// the next song loads in the second one while the first still plays.
const audios = new Set();
/**
 * Stops a player and takes it off the lock screen. An iPhone shows the state of
 * just one <audio>: of those with a song and not muted, the one touched last,
 * even if that one only waits for its turn and another one sounds.
 */
function rest(audio) {
  audio.pause();
  audio.muted = true;
}
/** Only one of them may sound at a time. */
const silence = (...except) => audios.forEach((a) => except.includes(a) || rest(a));
const create = document.createElement;

const FORWARDED = [
  'durationchange', 'error', 'ended', 'timeupdate', 'loadstart', 'waiting', 'stalled', 'canplaythrough', 'progress',
];
/** Starting takes a moment, so the next song is started this long before the end. */
const HEAD_START = 0.25;

/** Whether the browser plays the lists of pieces that /stream/ gives. Chrome says so, but refuses them. */
function playsHls() {
  return navigator.vendor.startsWith('Apple');
}

/** What is played while a song's address is looked up. */
const isSilence = (url) => url.endsWith('/silence.wav');

/**
 * The lock screen follows the player that sounds. The app writes to it as well,
 * but only when something changes there, and it does not notice everything.
 */
const session = globalThis.navigator?.mediaSession;
const card = { said: 'none', at: 0 };
const tellState = session && Object.getOwnPropertyDescriptor(Object.getPrototypeOf(session), 'playbackState');
const tellPosition = session?.setPositionState?.bind(session);

function showState() {
  if (!session) return;
  const state = decks?.sounding ? 'playing' : decks?.ended && card.said !== 'none' ? 'paused' : card.said;
  if (tellState.get.call(session) !== state) tellState.set.call(session, state);
}

/** Returns false if the player has no position to show. */
function showPosition() {
  const { end: duration, currentTime, playbackRate } = decks ?? {};
  if (!tellPosition || isSilence(decks?.src ?? '') || !(duration > 0 && duration < Infinity)) return false;
  card.at = Date.now();
  tellPosition({ duration, playbackRate: playbackRate || 1, position: Math.min(Math.max(currentTime, 0), duration) });
  return true;
}

if (session) {
  Object.defineProperty(session, 'playbackState', {
    configurable: true,
    get: () => tellState.get.call(session),
    set(state) {
      card.said = state;
      showState();
    },
  });
  // Before a song sounds, only the app knows about it.
  session.setPositionState = (state) => {
    if (decks?.sounding && showPosition()) return;
    if (!state || state.position <= state.duration) tellPosition?.(state);
  };
  document.addEventListener('visibilitychange', () => {
    showState();
    if (decks?.sounding) showPosition();
  });
}

/** Has the parts of an <audio> element that just_audio_web uses. */
class Decks extends EventTarget {
  #on = this.#deck();
  #standby = this.#deck();
  #src = '';
  #end = null;
  #next = null; // { url, end, loaded }
  #taken = false;
  #rate = 1;
  #stopped = false; // By the app, not by the phone.

  #deck() {
    const deck = create.call(document, 'audio');
    audios.add(deck);
    // An iPhone only lets a player start by itself, as for the next song on the
    // lock screen, once a touch has reached it. Loading it empty is enough.
    addEventListener('touchend', () => deck.src || deck.load(), { once: true });
    deck.addEventListener('play', () => silence(this.#on, this.#standby));
    deck.addEventListener('playing', () => {
      if (deck !== this.#on) return;
      rest(this.#standby); // It may still play its last moment.
      this.#prepare();
    });
    for (const type of FORWARDED) {
      deck.addEventListener(type, () => deck === this.#on && this.#tell(type));
    }
    // After the above, which may have gone on to the next song.
    for (const type of ['play', 'playing', 'timeupdate', 'pause', 'ended', 'loadedmetadata', 'seeked']) {
      deck.addEventListener(type, () => deck === this.#on && this === decks && this.#show(type));
    }
    return deck;
  }

  #show(type) {
    // Such as for a call. At its end a song pauses too, but the next one may follow.
    if (type === 'pause' && !this.#stopped && !this.ended) card.said = 'paused';
    if (type !== 'pause' || !this.ended) showState();
    if (type === 'timeupdate' && Date.now() - card.at < 1000) return;
    if (this.sounding || type === 'seeked') showPosition();
  }

  #tell(type) {
    const over = type === 'ended';
    // At the end anything loaded will do; before it, only what starts at once.
    if ((over || (type === 'timeupdate' && this.#isEnding())) && this.#ready(over ? 1 : 3)) {
      this.#swap();
      this.#on.play().catch(() => {});
      type = 'ended';
    }
    this.dispatchEvent(new Event(type));
  }

  #isEnding() {
    const end = Math.min(this.#end ?? Infinity, this.#on.duration || Infinity);
    return !this.#on.paused && end - this.#on.currentTime <= HEAD_START;
  }

  #ready = (state) =>
    !!this.#next?.loaded && !this.#standby.error && this.#standby.readyState >= state;

  #swap() {
    [this.#on, this.#standby] = [this.#standby, this.#on];
    this.#src = this.#next.url;
    this.#end = this.#next.end;
    this.#next = null;
    this.#on.playbackRate = this.#rate;
    this.#on.volume = this.#standby.volume;
    this.#on.muted = false;
  }

  /** Loads the next song once this one plays, so as not to slow its start. */
  #prepare() {
    if (!this.#next || this.#next.loaded || !this.#standby.paused) return;
    if (this.#on.paused || this.#on.readyState < 3) return;
    this.#next.loaded = true;
    this.#standby.preload = 'auto';
    this.#standby.src = this.#next.url;
    this.#standby.load();
  }

  /** Says what comes next, if anything, and where the songs end if not at the end of their files. */
  arm(url, nextEnd, end) {
    this.#end = end;
    if (this.#next?.url === url) this.#next.end = nextEnd;
    else this.#next = url ? { url, end: nextEnd, loaded: false } : null;
    this.#prepare();
  }

  /** Goes on with `url` if it is loaded already. */
  take(url, state = 1) {
    if (this.#next?.url !== url || !this.#ready(state)) return false;
    rest(this.#on);
    this.#swap();
    return true;
  }

  get src() {
    return this.#src;
  }
  set src(url) {
    // Still loading: no need to start over.
    this.#taken = this.take(url, 0);
    if (this.#taken) return;
    this.#on.src = this.#src = url;
    this.#end = null;
  }
  load() {
    if (!this.#taken) this.#on.load();
    this.#taken = false;
  }
  removeAttribute(name) {
    for (const deck of [this.#on, this.#standby]) deck.removeAttribute(name);
    this.#src = '';
    this.#next = null;
  }

  play() {
    this.#stopped = false;
    this.#on.muted = false;
    return this.#on.play();
  }
  pause() {
    this.#stopped = true;
    this.#on.pause();
    this.#standby.pause();
  }
  get sounding() {
    return !this.#on.paused && !this.#on.ended;
  }
  get ended() {
    return this.#on.ended;
  }
  /** Where the song ends, which may be before its file does. */
  get end() {
    return Math.min(this.#end ?? Infinity, this.#on.duration);
  }
  get paused() {
    return this.#on.paused;
  }

  get currentTime() {
    return this.#on.currentTime;
  }
  set currentTime(seconds) {
    // just_audio rewinds every song that it starts; this one may sound already.
    if (seconds || this.#on.currentTime > 0.5) this.#on.currentTime = seconds;
  }

  get duration() {
    return this.#on.duration;
  }
  get buffered() {
    return this.#on.buffered;
  }
  get error() {
    return this.#on.error;
  }
  get volume() {
    return this.#on.volume;
  }
  set volume(value) {
    this.#on.volume = this.#standby.volume = value;
  }
  get playbackRate() {
    return this.#rate;
  }
  set playbackRate(value) {
    this.#on.playbackRate = this.#rate = value;
  }
  set preload(value) {
    this.#on.preload = value;
  }
  set crossOrigin(value) {
    this.#on.crossOrigin = this.#standby.crossOrigin = value;
  }
  setSinkId(id) {
    return Promise.all([this.#on.setSinkId(id), this.#standby.setSinkId(id)]);
  }
}

// The app asks for a player at the first tap, and for another one after an error.
// By then a touch has to have reached it, so one is always made ahead.
let decks;
let spare = new Decks();
document.createElement = function (tag) {
  if (tag !== 'audio') return create.apply(this, arguments);
  decks = spare;
  spare = new Decks();
  return decks;
};
/** The pair that the app asked for last. */
function currentDecks() {
  return decks;
}
