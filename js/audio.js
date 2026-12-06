// What makes the visuals move: a built-in, music-like beat (the same animation the Mac app uses
// when it has no audio access). No microphone is used.

export const BAND_COUNT = 64;

const sim = new Float32Array(BAND_COUNT);
let lastT = -1;

function simulated(t, playing) {
  const beat = Math.pow(Math.max(0, Math.sin(t * Math.PI * 2 * 1.02)), 8);       // ~122 bpm kick
  const snare = Math.pow(Math.max(0, Math.sin(t * Math.PI * 2 * 1.02 + Math.PI)), 14);
  for (let b = 0; b < BAND_COUNT; b++) {
    const x = b / BAND_COUNT;
    let target = 0;
    if (playing) {
      const wobble = 0.5 + 0.5 * Math.sin(t * (2.1 + x * 5.3) + b * 1.7) * Math.cos(t * 0.7 + b * 0.31);
      const body = (1 - x) * 0.55 + 0.25;
      target = body * (0.35 + 0.65 * wobble);
      target += beat * Math.max(0, 1 - x * 4) * 0.7;
      target += snare * (x > 0.3 && x < 0.75 ? 0.45 : 0.1);
    }
    const prev = sim[b];
    sim[b] = target > prev ? prev + (target - prev) * 0.5 : prev + (target - prev) * 0.12;
  }
  return sim;
}

/** Band values 0…~1.1 for this frame. */
export function bands(t, playing) {
  if (Math.abs(t - lastT) < 0.006) return sim;
  lastT = t;
  return simulated(t, playing);
}

export function bass(b) { return (b[0] + b[1] + b[2] + b[3] + b[4] + b[5]) / 6; }

/** Detects kick/bass hits. Shared so every visual sees the same beats. */
export const beats = {
  average: 0.2, lastBeat: -10, lastT: 0, lastStrength: 0, count: 0,
  since(t) { return t - this.lastBeat; },
  update(b, t) {
    if (t - this.lastT <= 0.004) return;
    this.lastT = t;
    this.average = this.average * 0.96 + b * 0.04;
    if (b > this.average * 1.35 + 0.08 && t - this.lastBeat > 0.26) {
      this.lastBeat = t; this.lastStrength = b; this.count++;
    }
  },
};
