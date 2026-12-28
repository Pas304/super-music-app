// The page's players. An iPhone lets no page fetch the next song once the last
// one has ended on the lock screen, so what the app takes for one <audio> is two:
// the next song loads in the second one while the first still plays.
const audios = new Set();
/** Only one of them, or a YouTube video, may sound at a time. */
const silence = (...except) => audios.forEach((a) => except.includes(a) || a.pause());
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

/** Has the parts of an <audio> element that just_audio_web uses. */
class Decks extends EventTarget {
  #on = this.#deck();
  #standby = this.#deck();
  #src = '';
  #end = null;
  #next = null; // { url, end, loaded }
  #taken = false;
  #rate = 1;

  #deck() {
    const deck = create.call(document, 'audio');
    audios.add(deck);
    // An iPhone only lets a player start by itself, as for the next song on the
    // lock screen, once a touch has reached it. Loading it empty is enough.
    addEventListener('touchend', () => deck.src || deck.load(), { once: true });
    deck.addEventListener('play', () => {
      silence(this.#on, this.#standby);
      stopYouTube();
    });
    deck.addEventListener('playing', () => {
      if (deck !== this.#on) return;
      this.#standby.pause(); // It may still play its last moment.
      this.#prepare();
    });
    for (const type of FORWARDED) {
      deck.addEventListener(type, () => deck === this.#on && this.#tell(type));
    }
    return deck;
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
    this.#on.pause();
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
    return this.#on.play();
  }
  pause() {
    this.#on.pause();
    this.#standby.pause();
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
