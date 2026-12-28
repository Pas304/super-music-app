// Shazam's fingerprint of a sound: where its spectrum peaks, in four bands.
// Undocumented; the layout is the one that the open-source shazamio (MIT) uses.
const zlib = require('node:zlib');

const RATE = 16000;
const SIZE = 2048;
const BINS = SIZE / 2 + 1;
const STEP = 128;

const hann = Float64Array.from(
  { length: SIZE },
  (_, i) => 0.5 - 0.5 * Math.cos((2 * Math.PI * (i + 1)) / (SIZE + 1)),
);
const cos = Float64Array.from({ length: SIZE / 2 }, (_, i) => Math.cos((2 * Math.PI * i) / SIZE));
const sin = Float64Array.from({ length: SIZE / 2 }, (_, i) => Math.sin((2 * Math.PI * i) / SIZE));
const BITS = Math.log2(SIZE);
const reversed = Uint16Array.from({ length: SIZE }, (_, i) => {
  let r = 0;
  for (let b = 0; b < BITS; b++) r |= ((i >> b) & 1) << (BITS - 1 - b);
  return r;
});

/** The power spectrum of the SIZE samples of `pcm` before `end`. */
function spectrum(pcm, end) {
  const re = new Float64Array(SIZE);
  const im = new Float64Array(SIZE);
  for (let i = 0; i < SIZE; i++) re[reversed[i]] = (pcm[end - SIZE + i] ?? 0) * hann[i];
  for (let half = 1; half < SIZE; half *= 2) {
    for (let i = 0; i < SIZE; i += 2 * half) {
      for (let k = 0; k < half; k++) {
        const t = (k * SIZE) / (2 * half);
        const a = i + k;
        const b = a + half;
        const x = re[b] * cos[t] + im[b] * sin[t];
        const y = im[b] * cos[t] - re[b] * sin[t];
        re[b] = re[a] - x;
        im[b] = im[a] - y;
        re[a] += x;
        im[a] += y;
      }
    }
  }
  return Float64Array.from({ length: BINS }, (_, i) =>
    Math.max((re[i] ** 2 + im[i] ** 2) / (1 << 17), 1e-10),
  );
}

// A peak is louder than its neighbours: these bins 49 steps before it, and
// these steps around it.
const NEAR = [-10, -7, -4, -3, 1, 2, 5, 8];
const AROUND = [-91, -84, -77, -70, -63, -56, -53, -45, -42, -35, -28, -21, -14, -7];

const loudness = (power) => Math.log(Math.max(1 / 64, power)) * 1477.3 + 6144;

/** Peaks as [step, loudness, frequency] for each band. */
function findPeaks(pcm) {
  const spectra = [];
  const spread = [];
  const bands = [[], [], [], []];
  for (let end = STEP; end <= pcm.length; end += STEP) {
    const now = spectrum(pcm, end);
    const wide = now.slice();
    for (let b = 0; b < BINS - 2; b++) wide[b] = Math.max(wide[b], wide[b + 1], wide[b + 2]);
    for (let b = 0; b < BINS; b++) {
      let most = wide[b];
      for (const ago of [1, 3, 6]) {
        const before = spread[spread.length - ago];
        if (before) most = before[b] = Math.max(before[b], most);
      }
    }
    spectra.push(now);
    spread.push(wide);
    const step = spread.length - 46;
    const before = spread[step - 3];
    if (!before) continue;
    const at = spectra[step];
    for (let b = 10; b < BINS - 10; b++) {
      const power = at[b];
      if (power < 1 / 64 || power < before[b - 1]) continue;
      if (NEAR.some((n) => before[b + n] >= power)) continue;
      if (AROUND.some((n) => spread[spread.length + n]?.[b - 1] >= power)) continue;
      const [left, peak, right] = [at[b - 1], power, at[b + 1]].map(loudness);
      const bin = b * 64 + ((right - left) * 32) / (peak * 2 - left - right);
      const hz = (bin * RATE) / SIZE / 64;
      const band = [250, 520, 1450, 3500, 5500].findIndex((edge) => hz < edge) - 1;
      if (band >= 0) bands[band].push([step, Math.trunc(peak), Math.trunc(bin)]);
    }
  }
  return bands;
}

/** The fingerprint of `pcm`: 16-bit samples, one channel, RATE per second. */
function fingerprint(pcm) {
  const parts = [];
  findPeaks(pcm).forEach((peaks, band) => {
    if (!peaks.length) return;
    const bytes = [];
    let last = 0;
    for (const [step, loud, bin] of peaks) {
      if (step - last >= 255) {
        bytes.push(255, step & 255, (step >> 8) & 255, (step >> 16) & 255, step >>> 24);
        last = step;
      }
      bytes.push(step - last, loud & 255, loud >> 8, bin & 255, bin >> 8);
      last = step;
    }
    const head = Buffer.alloc(8);
    head.writeUInt32LE(0x60030040 + band, 0);
    head.writeUInt32LE(bytes.length, 4);
    parts.push(head, Buffer.from(bytes), Buffer.alloc(-bytes.length & 3));
  });
  const body = Buffer.concat(parts);
  const head = Buffer.alloc(56);
  head.writeUInt32LE(0xcafe2580, 0);
  head.writeUInt32LE(body.length + 8, 8);
  head.writeUInt32LE(0x94119c00, 12);
  head.writeUInt32LE(3 << 27, 28); // Stands for 16000 samples a second.
  head.writeUInt32LE(Math.trunc(pcm.length + RATE * 0.24), 40);
  head.writeUInt32LE((15 << 19) + 0x40000, 44);
  head.writeUInt32LE(0x40000000, 48);
  head.writeUInt32LE(body.length + 8, 52);
  const all = Buffer.concat([head, body]);
  all.writeUInt32LE(zlib.crc32(all.subarray(8)), 4);
  return all;
}

module.exports = { fingerprint, RATE };
