// Run with: node --test test/decks_test.mjs
import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

/** As much of an <audio> element as the decks use; loads and starts at once. */
class Audio extends EventTarget {
  src = '';
  paused = true;
  muted = false;
  ended = false;
  readyState = 0;
  currentTime = 0;
  duration = NaN;
  volume = 1;
  playbackRate = 1;
  error = null;
  log = [];
  fire = (type) => this.dispatchEvent(new Event(type));
  load() {
    this.log.push(`load ${this.src}`);
    Object.assign(this, { currentTime: 0, playbackRate: 1, readyState: 0, duration: NaN });
  }
  loaded(seconds = 100) {
    Object.assign(this, { readyState: 4, duration: seconds });
    this.fire('durationchange');
    this.fire('canplaythrough');
  }
  async play() {
    if (!this.paused) return;
    this.paused = false;
    this.ended = false;
    this.fire('play');
  }
  sounds = () => this.fire('playing');
  pause = () => void (this.paused = true);
  at(seconds) {
    this.currentTime = seconds;
    this.fire('timeupdate');
  }
}

/** As much of the browser's MediaSession as is used; as strict as Safari. */
class Session {
  #state = 'none';
  positions = [];
  get playbackState() {
    return this.#state;
  }
  set playbackState(state) {
    this.#state = state;
  }
  setPositionState(state) {
    if (!(state.duration > 0) || state.position < 0 || state.position > state.duration) throw new RangeError();
    this.positions.push({ ...state });
  }
}

function open() {
  const made = [];
  const touched = [];
  const session = new Session();
  const page = new EventTarget();
  page.createElement = () => (made.push(new Audio()), made.at(-1));
  const clock = { now: 0 };
  const context = vm.createContext({
    EventTarget,
    Event,
    addEventListener: (_, listener) => touched.push(listener),
    navigator: { mediaSession: session, vendor: '' },
    Date: { now: () => (clock.now += 300) },
    document: page,
  });
  vm.runInContext(fs.readFileSync(new URL('../web/decks.js', import.meta.url), 'utf8'), context);
  // The first tap reaches both before the app asks for them.
  touched.forEach((listener) => listener());
  assert.equal(made.length, 2);
  assert.ok(made.every((a) => a.log.splice(0).length === 1));
  const decks = context.document.createElement('audio');
  const heard = [];
  for (const type of ['ended', 'durationchange', 'error']) decks.addEventListener(type, () => heard.push(type));
  /** Starts a song as just_audio does. */
  const start = async (url) => {
    if (decks.src !== url && !decks.take(url)) {
      decks.src = url;
      decks.load();
      made.find((a) => a.src === url).loaded();
    }
    decks.currentTime = 0;
    await decks.play();
    made.find((a) => a.src === url && !a.paused)?.sounds();
  };
  return { decks, a: made[0], b: made[1], heard, start, session, page };
}

test('the lock screen follows the sound, not only the app', async () => {
  const { decks, a, b, session, page, start } = open();
  session.playbackState = 'playing'; // The app does so at the tap.
  await start('one');
  // It is wrong now, or the page is hidden: the sound decides.
  for (const wrong of ['paused', 'none']) {
    session.playbackState = wrong;
    assert.equal(session.playbackState, 'playing');
  }
  page.dispatchEvent(new Event('visibilitychange'));
  assert.equal(session.playbackState, 'playing');

  session.positions.length = 0;
  for (let i = 0; i < 40; i++) {
    a.at(i / 4);
    assert.equal(session.playbackState, 'playing');
  }
  const at = session.positions.map((p) => p.position);
  assert.ok(at.length >= 8 && at.length < 20, 'about once a second');
  assert.deepEqual(at, at.toSorted((x, y) => x - y));
  assert.ok(session.positions.every((p) => p.duration === 100 && p.playbackRate === 1));

  // Past the end, or without a known length, nothing throws.
  decks.arm(null, null, 50);
  a.at(70);
  page.dispatchEvent(new Event('visibilitychange'));
  assert.deepEqual(session.positions.at(-1), { duration: 50, playbackRate: 1, position: 50 });
  const { length } = session.positions;
  decks.arm(null, null, null);
  for (a.duration of [NaN, 0, Infinity]) page.dispatchEvent(new Event('visibilitychange'));
  assert.equal(session.positions.length, length);
  a.duration = 100;

  // The next song goes on without a break.
  decks.arm('two', null, null);
  b.loaded(60);
  Object.assign(a, { paused: true, ended: true });
  a.fire('pause');
  assert.equal(session.playbackState, 'playing');
  a.fire('ended');
  b.sounds();
  assert.equal(session.playbackState, 'playing');
  assert.equal(session.positions.at(-1).duration, 60);

  // The phone takes a call, then the listener goes on and pauses.
  b.pause();
  b.fire('pause');
  assert.equal(session.playbackState, 'paused');
  await decks.play();
  assert.equal(session.playbackState, 'playing');
  session.playbackState = 'paused';
  decks.pause();
  b.fire('pause');
  assert.equal(session.playbackState, 'paused');

  // Nothing comes next.
  await decks.play();
  session.playbackState = 'playing';
  Object.assign(b, { paused: true, ended: true });
  b.fire('ended');
  assert.equal(session.playbackState, 'paused');
});

test('an iPhone shows the player that sounds, not the one that waits', async () => {
  const { decks, a, b, start } = open();
  // As WebKit picks it: with a song, not muted, the last one touched first.
  const shown = () => [b, a].find((x) => x.src && !x.muted);
  await start('one');
  decks.arm('two', null, null);
  b.loaded();
  assert.equal(b.src, 'two');
  assert.equal(shown(), a);

  // On to the next song, then to the one after, with no touch in between.
  a.at(99.9);
  assert.equal(a.muted, false, 'still plays its last moment');
  assert.equal(b.muted, false);
  b.sounds();
  assert.equal(shown(), b);
  decks.arm('three', null, null);
  a.loaded();
  assert.equal(a.src, 'three');
  assert.equal(shown(), b);
  b.at(99.9);
  a.sounds();
  assert.equal(shown(), a);

  // A skip while paused.
  decks.arm('four', null, null);
  b.loaded();
  decks.pause();
  assert.equal(shown(), a);
  decks.take('four');
  assert.equal(shown(), b);
});

test('while the next song is looked up, the app has the word', async () => {
  const { decks, a, session, start } = open();
  await start('one');
  session.playbackState = 'playing';
  decks.pause();
  a.fire('pause');
  assert.equal(session.playbackState, 'playing', 'a new song was picked');
  session.setPositionState({ duration: 200, playbackRate: 1, position: 0 });
  assert.equal(session.positions.at(-1).duration, 200);

  await start('https://app/silence.wav');
  session.positions.length = 0;
  a.at(3);
  assert.deepEqual(session.positions, []);
  session.setPositionState({ duration: 180, playbackRate: 1, position: 0 });
  assert.equal(session.positions.at(-1).duration, 180);
});

test('the next song loads while this one plays, and starts within its end', async () => {
  const { decks, a, b, heard, start } = open();
  decks.src = 'one';
  decks.load();
  decks.arm('two', null, null);
  assert.deepEqual(b.log, [], 'not before the first one plays');
  a.loaded();
  await decks.play();
  a.sounds();
  assert.deepEqual(b.log, ['load two']);
  b.loaded(50);
  heard.length = 0;

  // The app moves on inside the event, before the browser can halt the page.
  let inside;
  decks.addEventListener('ended', () => {
    inside = { sounding: !b.paused, src: decks.src, duration: decks.duration };
  });
  a.paused = true;
  a.fire('ended');
  assert.deepEqual(inside, { sounding: true, src: 'two', duration: 50 });
  assert.deepEqual(heard, ['ended']);

  // just_audio's own start of it neither loads nor rewinds it.
  b.currentTime = 0.2;
  await start('two');
  assert.equal(b.currentTime, 0.2);
  assert.deepEqual(b.log, ['load two']);

  // And the first element is the next one's turn.
  decks.arm('three', null, null);
  assert.equal(a.log.at(-1), 'load three');
});

test('it starts just before the end, and the old one stops once it sounds', async () => {
  const { decks, a, b, heard, start } = open();
  await start('one');
  decks.arm('two', null, null);
  a.at(99.8);
  assert.deepEqual(heard.filter((t) => t === 'ended'), [], 'not while the next one is not ready');
  b.loaded();
  a.at(99);
  assert.equal(b.paused, true);
  a.at(99.8);
  assert.equal(heard.at(-1), 'ended');
  assert.equal(b.paused, false);
  assert.equal(a.paused, false);
  decks.arm('three', null, null);
  assert.equal(a.src, 'one', 'still plays its last moment');
  b.sounds();
  assert.equal(a.paused, true);
  assert.equal(a.src, 'three');
  a.fire('ended');
  assert.equal(heard.filter((t) => t === 'ended').length, 1);
});

test('songs end where the app says, not in the silence after it', async () => {
  const { decks, a, b, heard, start } = open();
  await start('one');
  decks.arm('two', 30, 50);
  b.loaded();
  a.at(49.9);
  assert.equal(decks.src, 'two');
  b.sounds();
  decks.arm('three', null, 30);
  a.loaded();
  b.at(29.9);
  assert.equal(decks.src, 'three');
  assert.equal(heard.filter((t) => t === 'ended').length, 2);
});

test('nothing takes over without a next song, or with one that failed', async () => {
  const { decks, a, b, heard, start } = open();
  await start('one');
  decks.arm(null, null, null);
  a.at(99.9);
  a.fire('ended');
  assert.equal(b.paused, true);
  assert.equal(heard.at(-1), 'ended');

  await start('one');
  decks.arm('two', null, null);
  b.error = { code: 4 };
  b.fire('error');
  assert.ok(!heard.includes('error'), 'not the current song');
  a.fire('ended');
  assert.equal(b.paused, true);
  assert.equal(decks.src, 'one', 'left to the app');
});

test('a skip uses what is loaded, and a pause stops both', async () => {
  const { decks, a, b, start } = open();
  await start('one');
  decks.playbackRate = 1.5;
  decks.arm('two', null, null);
  b.loaded();
  assert.equal(decks.take('other'), false);
  assert.equal(decks.take('two'), true);
  assert.equal(a.paused, true);
  assert.equal(b.playbackRate, 1.5);
  await decks.play();
  decks.pause();
  assert.equal(a.paused && b.paused, true);
});
