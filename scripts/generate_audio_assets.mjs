#!/usr/bin/env node
// scripts/generate_audio_assets.mjs
//
// Génère les effets sonores (SFX) de StreetPhare à partir des tonalités
// définies dans `assets/audio/sourceaudio.js` (script Web Audio de référence).
//
// Pourquoi un générateur ?
//   * Les sons d'origine sont synthétisés à la volée par la Web Audio API
//     (oscillateurs + filtres + délais). Flutter n'expose pas cette API sur
//     toutes les plateformes : on rend donc les mêmes graphes HORS-LIGNE, une
//     fois pour toutes, en fichiers WAV embarqués dans l'application.
//   * `assets/audio/sourceaudio.js` reste la source de vérité des tonalités :
//     les fonctions de ce script en sont le portage 1:1 (mêmes fréquences,
//     mêmes enveloppes, mêmes filtres, mêmes filtrages/feedback).
//
// Ce script n'a AUCUNE dépendance npm : il embarque un mini-moteur de rendu
// Web Audio (oscillateurs bande-limitée, biquads RBJ, lignes de retard avec
// feedback, sources de bruit, rampes de paramètres exponentielles).
//
// Usage :
//   node scripts/generate_audio_assets.mjs            # (re)génère les 8 WAV
//   node scripts/generate_audio_assets.mjs --check    # vérifie sans écrire
//
// Sortie : assets/audio/sfx_<son>_<variante>.wav
//   sons      : welcome_long | danger | info | streetphare_alert
//   variantes : neutral (skin « StreetPhare ») | harmonic (skin « Mars Attacks »)
//
// Format : WAV PCM 16 bits mono 44 100 Hz (silence de queue rogné + fondu).
//
// ⚠️ Ne pas éditer les WAV à la main : relancer ce script après toute
// modification des tonalités.

import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const SAMPLE_RATE = 44100;
const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const OUT_DIR = join(ROOT, 'assets', 'audio');

// ============================================================================
// 1. Mini-moteur Web Audio hors-ligne (pull model, une passe par échantillon)
// ============================================================================

/// Paramètre AudioParam : `setValueAtTime` (marche) + rampe exponentielle.
class Param {
  constructor(defaultValue) {
    this.defaultValue = defaultValue;
    /** @type {{t: number, v: number, ramp: boolean}[]} */
    this.events = [];
  }

  setValueAtTime(v, t) {
    this._push({ t, v, ramp: false });
  }

  exponentialRampToValueAtTime(v, t) {
    this._push({ t, v, ramp: true });
  }

  _push(event) {
    this.events.push(event);
    // Tri stable (V8) : deux événements simultanés gardent leur ordre d'ajout.
    this.events.sort((a, b) => a.t - b.t);
  }

  /// Valeur du paramètre à l'instant [t] (secondes).
  valueAt(t) {
    let prevT = 0;
    let prevV = this.defaultValue;
    for (const e of this.events) {
      if (t >= e.t) {
        prevT = e.t;
        prevV = e.v;
        continue;
      }
      if (e.ramp && e.t > prevT) {
        const k = (t - prevT) / (e.t - prevT);
        // Rampe exponentielle (comme la Web Audio API) : interpolation
        // géométrique ; repli linéaire si une borne est nulle/négative.
        if (prevV > 0 && e.v > 0) return prevV * Math.pow(e.v / prevV, k);
        return prevV + (e.v - prevV) * k;
      }
      return prevV;
    }
    return prevV;
  }
}

/// Nœud de graphe : `out[i]` = échantillon produit à la trame [i].
class Node {
  constructor(ctx) {
    this.ctx = ctx;
    this.inputs = [];
    this.out = null;
  }

  /// `a.connect(b)` retourne `b` (chaînage, comme la Web Audio API).
  connect(dest) {
    dest.inputs.push(this);
    return dest;
  }

  inputSum(i) {
    let s = 0;
    for (const input of this.inputs) s += input.out[i];
    return s;
  }
}

class Destination extends Node {
  processSample(i) {
    return this.inputSum(i);
  }
}

class Gain extends Node {
  constructor(ctx) {
    super(ctx);
    this.gain = new Param(1);
  }

  processSample(i) {
    return this.inputSum(i) * this.gain.valueAt(i / this.ctx.sampleRate);
  }
}

/// Synthèse additive bande-limitée (pas d'aliasing, comme les tables d'ondes
/// de la Web Audio API). [phase] en radians, [freq] en Hz.
function waveSample(type, phase, freq) {
  const nyquist = SAMPLE_RATE / 2;
  if (type === 'sine') return Math.sin(phase);
  const kMax = Math.max(1, Math.min(64, Math.floor(nyquist / freq)));
  let sum = 0;
  if (type === 'square') {
    for (let k = 1; k <= kMax; k += 2) sum += Math.sin(k * phase) / k;
    return (sum * 4) / Math.PI;
  }
  if (type === 'triangle') {
    for (let k = 1, sign = 1; k <= kMax; k += 2, sign = -sign) {
      sum += (sign * Math.sin(k * phase)) / (k * k);
    }
    return (sum * 8) / (Math.PI * Math.PI);
  }
  // 'sawtooth'
  for (let k = 1; k <= kMax; k += 1) {
    sum += (k % 2 === 1 ? 1 : -1) * (Math.sin(k * phase) / k);
  }
  return (sum * 2) / Math.PI;
}

class Oscillator extends Node {
  constructor(ctx) {
    super(ctx);
    this.type = 'sine';
    this.frequency = new Param(440);
    this._start = 0;
    this._stop = Infinity;
    this._phase = 0;
    this._lastFrame = -1;
  }

  start(t) {
    this._start = t;
  }

  stop(t) {
    this._stop = t;
  }

  processSample(i) {
    const t = i / this.ctx.sampleRate;
    if (t < this._start || t >= this._stop) return 0;
    const freq = Math.max(1, this.frequency.valueAt(t));
    // La phase n'avance que sur les trames réellement jouées.
    if (this._lastFrame !== i - 1) this._phase = 0;
    this._lastFrame = i;
    const value = waveSample(this.type, this._phase, freq);
    this._phase += (2 * Math.PI * freq) / this.ctx.sampleRate;
    return value;
  }
}

/// Biquad RBJ (lowpass / bandpass / highpass). Pour lowpass/highpass, la
/// Web Audio API interprète `Q` en dB (résonance) → conversion en Q linéaire.
class BiquadFilter extends Node {
  constructor(ctx) {
    super(ctx);
    this.type = 'lowpass';
    this.frequency = new Param(350);
    this.Q = new Param(1);
    this._b0 = 1;
    this._b1 = 0;
    this._b2 = 0;
    this._a1 = 0;
    this._a2 = 0;
    this._s1 = 0;
    this._s2 = 0;
    this._lastKey = '';
  }

  _update(freq, q) {
    const key = `${this.type}|${freq.toFixed(3)}|${q.toFixed(3)}`;
    if (key === this._lastKey) return;
    this._lastKey = key;
    const w0 =
      (2 * Math.PI * Math.min(Math.max(freq, 10), SAMPLE_RATE * 0.49)) /
      SAMPLE_RATE;
    const cos = Math.cos(w0);
    const sin = Math.sin(w0);
    const linearQ =
      this.type === 'bandpass' ? Math.max(0.0001, q) : Math.pow(10, q / 20);
    const alpha = sin / (2 * linearQ);
    const a0 = 1 + alpha;
    let b0;
    let b1;
    let b2;
    if (this.type === 'bandpass') {
      // Gain de crête 0 dB (comme la Web Audio API).
      b0 = alpha / a0;
      b1 = 0;
      b2 = -alpha / a0;
    } else if (this.type === 'highpass') {
      b0 = ((1 + cos) / 2) / a0;
      b1 = -(1 + cos) / a0;
      b2 = ((1 + cos) / 2) / a0;
    } else {
      b0 = ((1 - cos) / 2) / a0;
      b1 = (1 - cos) / a0;
      b2 = ((1 - cos) / 2) / a0;
    }
    this._b0 = b0;
    this._b1 = b1;
    this._b2 = b2;
    this._a1 = (-2 * cos) / a0;
    this._a2 = (1 - alpha) / a0;
  }

  processSample(i) {
    const t = i / this.ctx.sampleRate;
    this._update(this.frequency.valueAt(t), this.Q.valueAt(t));
    const x = this.inputSum(i);
    const y = this._b0 * x + this._s1;
    this._s1 = this._b1 * x - this._a1 * y + this._s2;
    this._s2 = this._b2 * x - this._a2 * y;
    return y;
  }
}

/// Ligne de retard (la sortie lit l'historique de l'entrée → casse les cycles
/// de feedback du graphe, comme une DelayNode).
class Delay extends Node {
  constructor(ctx) {
    super(ctx);
    this.delayTime = new Param(0);
    this.history = null;
  }

  processSample(i) {
    const t = i / this.ctx.sampleRate;
    const d = Math.max(
      1,
      Math.round(this.delayTime.valueAt(t) * this.ctx.sampleRate),
    );
    return i >= d ? this.history[i - d] : 0;
  }
}

class BufferSource extends Node {
  constructor(ctx) {
    super(ctx);
    this.buffer = null;
    this._start = 0;
  }

  start(t) {
    this._start = t;
  }

  processSample(i) {
    if (!this.buffer) return 0;
    const first = Math.round(this._start * this.ctx.sampleRate);
    const k = i - first;
    if (k < 0 || k >= this.buffer._data.length) return 0;
    return this.buffer._data[k];
  }
}

/// Contexte hors-ligne : expose le sous-ensemble de l'API `AudioContext`
/// utilisé par `assets/audio/sourceaudio.js` puis rend le graphe complet.
class OfflineContext {
  constructor(seconds) {
    this.sampleRate = SAMPLE_RATE;
    this.currentTime = 0;
    this.frames = Math.ceil(seconds * SAMPLE_RATE);
    this.destination = new Destination(this);
  }

  createGain() {
    return new Gain(this);
  }

  createOscillator() {
    return new Oscillator(this);
  }

  createBiquadFilter() {
    return new BiquadFilter(this);
  }

  createDelay() {
    return new Delay(this);
  }

  createBufferSource() {
    return new BufferSource(this);
  }

  createBuffer(_channels, length, sampleRate) {
    const data = new Float32Array(length);
    return { length, sampleRate, _data: data, getChannelData: () => data };
  }

  /// Ordre de traitement : sources (oscillateurs, bruit, délais) d'abord, puis
  /// consommateurs — un délai est traité comme une source (sa sortie lit son
  /// historique, ce qui casse la boucle de feedback).
  _order() {
    const order = [];
    const seen = new Set();
    const isSource = (n) =>
      n instanceof Oscillator || n instanceof BufferSource || n instanceof Delay;
    const visit = (node) => {
      if (seen.has(node)) return;
      seen.add(node);
      if (!isSource(node)) for (const input of node.inputs) visit(input);
      order.push(node);
    };
    visit(this.destination);
    // Les entrées d'un délai (boucle de feedback) ne sont pas atteignables en
    // suivant les arêtes « entrée → consommateur » : on les parcourt aussi.
    for (let i = 0; i < order.length; i += 1) {
      const node = order[i];
      if (node instanceof Delay) for (const input of node.inputs) visit(input);
    }
    return order;
  }

  render() {
    const frames = this.frames;
    const order = this._order();
    for (const node of order) node.out = new Float32Array(frames);
    const delays = order.filter((node) => node instanceof Delay);
    for (const delay of delays) delay.history = new Float32Array(frames);
    const mix = new Float32Array(frames);
    for (let i = 0; i < frames; i += 1) {
      for (const node of order) node.out[i] = node.processSample(i);
      // Historique des délais : alimenté APRÈS le traitement de la trame.
      for (const delay of delays) delay.history[i] = delay.inputSum(i);
      mix[i] = this.destination.out[i];
    }
    return mix;
  }
}

// ============================================================================
// 2. Briques de synthèse — portage 1:1 des helpers de sourceaudio.js
// ============================================================================

/// Enveloppe : attaque exponentielle, maintien éventuel (`rel`), libération.
const envRamp = (g, t, dur, peak, atk = 0.004, rel = 1) => {
  g.gain.setValueAtTime(1e-4, t);
  g.gain.exponentialRampToValueAtTime(peak, t + atk);
  if (rel < 1) g.gain.setValueAtTime(peak * 0.8, t + dur * rel);
  g.gain.exponentialRampToValueAtTime(1e-4, t + dur);
};

/// Oscillateur enveloppé dans [out], avec glissando optionnel f0 → f1.
const playOsc = (c, type, f0, f1, t, dur, out, stopPad = 0.02) => {
  const o = c.createOscillator();
  o.type = type;
  o.frequency.setValueAtTime(f0, t);
  if (f1 != null) {
    o.frequency.exponentialRampToValueAtTime(Math.max(40, f1), t + dur);
  }
  o.connect(out);
  o.start(t);
  o.stop(t + dur + stopPad);
};

/// Transitoire de bruit filtré (passe-haut) — « snap » percussif.
const addSnap = (c, t, dur, hpFreq, str) => {
  const n = (c.sampleRate * dur) | 0;
  const b = c.createBuffer(1, n, c.sampleRate);
  const d = b.getChannelData(0);
  for (let i = 0; i < n; i += 1) {
    d[i] = (Math.random() * 2 - 1) * Math.exp(-i / (n * 0.22));
  }
  const s = c.createBufferSource();
  const hp = c.createBiquadFilter();
  const g = c.createGain();
  s.buffer = b;
  hp.type = 'highpass';
  hp.frequency.setValueAtTime(hpFreq, t);
  g.gain.setValueAtTime(str, t);
  g.gain.exponentialRampToValueAtTime(1e-4, t + dur);
  s.connect(hp).connect(g).connect(c.destination);
  s.start(t);
};

/// Bus de réverbération : délai + feedback + passe-bas, avec voie sèche.
const makeBus = (c, dt, fb, wet, lpFreq = 2800) => {
  const inG = c.createGain();
  const d = c.createDelay(1.2);
  const f = c.createGain();
  const lp = c.createBiquadFilter();
  const w = c.createGain();
  d.delayTime.setValueAtTime(dt, c.currentTime);
  f.gain.setValueAtTime(fb, c.currentTime);
  lp.type = 'lowpass';
  lp.frequency.setValueAtTime(lpFreq, c.currentTime);
  w.gain.setValueAtTime(wet, c.currentTime);
  inG.connect(c.destination);
  inG.connect(d).connect(lp).connect(f).connect(d);
  lp.connect(w).connect(c.destination);
  return inG;
};

// ============================================================================
// 3. Définition des sons — portage 1:1 de sourceaudio.js
//    (mêmes fréquences / durées / gains / filtres : tonalités inchangées)
// ============================================================================

/// Son de démarrage (la carte apparaît) — variante « harmonic » (Mars Attacks).
function renderWelcomeLongHarmonic(c) {
  const now = c.currentTime;
  const out = makeBus(c, 0.25, 0.36, 0.4);
  const notes = [
    { freq: 293.66, start: 0, dur: 0.48, peak: 0.16, type: 'triangle' },
    { freq: 440, start: 0.11, dur: 0.46, peak: 0.15, type: 'sine' },
    { freq: 587.33, start: 0.23, dur: 0.48, peak: 0.15, type: 'triangle' },
    { freq: 739.99, start: 0.36, dur: 0.56, peak: 0.16, type: 'sine' },
    { freq: 659.25, start: 0.54, dur: 0.85, peak: 0.18, type: 'sine' },
  ];
  notes.forEach(({ freq, start, dur, peak, type }, i) => {
    const t = now + start;
    const env = c.createGain();
    const o = c.createOscillator();
    envRamp(env, t, dur, peak, 0.025);
    o.type = type;
    o.frequency.setValueAtTime(freq * 0.995, t);
    o.frequency.exponentialRampToValueAtTime(freq, t + 0.07);
    if (!i) {
      const sg = c.createGain();
      sg.gain.setValueAtTime(0.35, t);
      playOsc(c, 'sine', freq * 0.5, null, t, dur, sg, 0.05);
      sg.connect(env);
    }
    o.connect(env).connect(out);
    o.start(t);
    o.stop(t + dur + 0.05);
  });
}

/// Son de démarrage — variante « neutral » (skin StreetPhare par défaut).
function renderWelcomeLongNeutral(c) {
  const now = c.currentTime;
  const out = makeBus(c, 0.18, 0.22, 0.25);
  const lp = c.createBiquadFilter();
  lp.type = 'lowpass';
  lp.frequency.setValueAtTime(750, now);
  lp.frequency.exponentialRampToValueAtTime(3600, now + 0.75);
  lp.Q.setValueAtTime(1.1, now);
  lp.connect(out);
  for (const { freq, start, dur, peak } of [
    { freq: 293.66, start: 0, dur: 0.24, peak: 0.16 },
    { freq: 440, start: 0.1, dur: 0.24, peak: 0.16 },
    { freq: 659.25, start: 0.21, dur: 0.26, peak: 0.17 },
    { freq: 880, start: 0.34, dur: 0.3, peak: 0.18 },
    { freq: 783.99, start: 0.52, dur: 0.62, peak: 0.19 },
  ]) {
    const t = now + start;
    const env = c.createGain();
    envRamp(env, t, dur, peak, 0.012);
    for (const det of [-3, 3]) {
      playOsc(c, 'triangle', freq + det, null, t, dur, env, 0.05);
    }
    env.connect(lp);
  }
}

/// Son d'alerte (signalement reçu) — variante « harmonic ».
function renderDangerHarmonic(c) {
  const now = c.currentTime;
  const lp = c.createBiquadFilter();
  lp.type = 'lowpass';
  lp.frequency.setValueAtTime(5200, now);
  lp.Q.setValueAtTime(1.1, now);
  lp.connect(c.destination);
  for (const { freq, endFreq, start, dur, peak } of [
    { freq: 587.33, endFreq: 587.33, start: 0, dur: 0.085, peak: 0.34 },
    { freq: 932.33, endFreq: 932.33, start: 0.095, dur: 0.085, peak: 0.38 },
    { freq: 1174.66, endFreq: 1046.5, start: 0.19, dur: 0.34, peak: 0.42 },
  ]) {
    const t = now + start;
    const env = c.createGain();
    addSnap(c, t, 0.012, 2200, 0.18);
    envRamp(env, t, dur, peak, 0.0015);
    env.connect(lp);
    playOsc(c, 'triangle', freq, endFreq, t, dur, env);
    for (const [mult, gainVal] of [
      [2, 0.45],
      [1.5, 0.22],
    ]) {
      const og = c.createGain();
      og.gain.setValueAtTime(gainVal, t);
      playOsc(c, 'sine', freq * mult, endFreq * mult, t, dur, og);
      og.connect(env);
    }
  }
}

/// Son d'alerte (signalement reçu) — variante « neutral ».
function renderDangerNeutral(c) {
  const now = c.currentTime;
  for (const { freq, endFreq, start, dur, f0, f1 } of [
    { freq: 659.25, endFreq: 659.25, start: 0, dur: 0.08, f0: 2300, f1: 2800 },
    { freq: 932.33, endFreq: 932.33, start: 0.09, dur: 0.08, f0: 3000, f1: 3800 },
    {
      freq: 1046.5,
      endFreq: 880,
      start: 0.18,
      dur: 0.3,
      f0: 3400,
      f1: 1900,
    },
  ]) {
    const t = now + start;
    const bp = c.createBiquadFilter();
    const env = c.createGain();
    addSnap(c, t, 0.012, 2200, 0.24);
    bp.type = 'bandpass';
    bp.frequency.setValueAtTime(f0, t);
    bp.frequency.exponentialRampToValueAtTime(f1, t + dur);
    bp.Q.setValueAtTime(1.8, t);
    envRamp(env, t, dur, 0.45, 0.0015, 0.55);
    for (const det of [0, 4]) {
      playOsc(c, 'sawtooth', freq + det, endFreq + det, t, dur, bp);
    }
    bp.connect(env).connect(c.destination);
  }
}

/// Son de message (message Hive reçu) — variante « harmonic ».
function renderInfoNoMarioHarmonic(c) {
  const now = c.currentTime;
  const lp = c.createBiquadFilter();
  lp.type = 'lowpass';
  lp.frequency.setValueAtTime(2400, now);
  lp.Q.setValueAtTime(0.8, now);
  lp.connect(c.destination);
  for (const { freq, endFreq, start, dur, peak } of [
    { freq: 783.99, endFreq: 783.99, start: 0, dur: 0.16, peak: 0.2 },
    { freq: 698.46, endFreq: 659.25, start: 0.15, dur: 0.26, peak: 0.22 },
  ]) {
    const t = now + start;
    const env = c.createGain();
    envRamp(env, t, dur, peak, 0.018);
    env.connect(lp);
    for (const det of [-4, 4]) {
      playOsc(c, 'sine', freq + det, endFreq + det, t, dur, env, 0.03);
    }
  }
}

/// Son de message (message Hive reçu) — variante « neutral ».
function renderInfoNoMarioNeutral(c) {
  const now = c.currentTime;
  const bp = c.createBiquadFilter();
  bp.type = 'bandpass';
  bp.frequency.setValueAtTime(1950, now);
  bp.Q.setValueAtTime(2.4, now);
  bp.connect(c.destination);
  for (const { freq, start, dur, peak } of [
    { freq: 1046.5, start: 0, dur: 0.07, peak: 0.16 },
    { freq: 932.33, start: 0.13, dur: 0.14, peak: 0.15 },
  ]) {
    const t = now + start;
    const env = c.createGain();
    envRamp(env, t, dur, peak, 0.006);
    env.connect(bp);
    playOsc(c, 'triangle', freq, null, t, dur, env);
  }
}

/// Son d'alerte panic collective — variante « harmonic ».
function renderStreetPhareAlertHarmonic(c) {
  const now = c.currentTime;
  const lp = c.createBiquadFilter();
  lp.type = 'lowpass';
  lp.frequency.setValueAtTime(3800, now);
  lp.Q.setValueAtTime(0.7, now);
  lp.connect(c.destination);
  for (const { freq, endFreq, start, dur, peak } of [
    { freq: 587.33, endFreq: 587.33, start: 0, dur: 0.11, peak: 0.28 },
    { freq: 880, endFreq: 880, start: 0.13, dur: 0.11, peak: 0.3 },
    { freq: 739.99, endFreq: 587.33, start: 0.26, dur: 0.42, peak: 0.32 },
  ]) {
    const t = now + start;
    const env = c.createGain();
    envRamp(env, t, dur, peak, 0.004);
    env.connect(lp);
    playOsc(c, 'triangle', freq, endFreq, t, dur, env, 0.03);
    for (const [mult, gainVal] of [
      [2, 0.22],
      [1.5, 0.1],
    ]) {
      const og = c.createGain();
      og.gain.setValueAtTime(gainVal, t);
      playOsc(c, 'sine', freq * mult, endFreq * mult, t, dur, og, 0.03);
      og.connect(env);
    }
  }
}

/// Son d'alerte panic collective — variante « neutral ».
function renderStreetPhareAlertNeutral(c) {
  const now = c.currentTime;
  for (const { freq, endFreq, start, dur, filterStart, filterEnd } of [
    {
      freq: 659.25,
      endFreq: 659.25,
      start: 0,
      dur: 0.09,
      filterStart: 1500,
      filterEnd: 1900,
    },
    {
      freq: 987.77,
      endFreq: 987.77,
      start: 0.11,
      dur: 0.09,
      filterStart: 2000,
      filterEnd: 2400,
    },
    {
      freq: 880,
      endFreq: 587.33,
      start: 0.22,
      dur: 0.34,
      filterStart: 2200,
      filterEnd: 1100,
    },
  ]) {
    const bp = c.createBiquadFilter();
    const g = c.createGain();
    const t = now + start;
    bp.type = 'bandpass';
    bp.frequency.setValueAtTime(filterStart, t);
    bp.frequency.exponentialRampToValueAtTime(filterEnd, t + dur);
    bp.Q.setValueAtTime(1.1, t);
    envRamp(g, t, dur, 0.38, 0.003, 0.65);
    for (const det of [0, 3]) {
      playOsc(c, 'sawtooth', freq + det, endFreq + det, t, dur, bp, 0.03);
    }
    bp.connect(g).connect(c.destination);
  }
}

// ============================================================================
// 4. Pipeline de rendu : mixage → rognage → WAV PCM 16 bits
// ============================================================================

/// Graine fixe par son : le bruit des transitoires (`addSnap`, qui utilise
/// `Math.random()` dans le script d'origine) reste ainsi reproductible d'un
/// build à l'autre.
const SOUNDS = [
  {
    key: 'welcome_long',
    variant: 'harmonic',
    seconds: 3.2,
    seed: 0x51a7c1,
    render: renderWelcomeLongHarmonic,
  },
  {
    key: 'welcome_long',
    variant: 'neutral',
    seconds: 2.2,
    seed: 0x51a7c2,
    render: renderWelcomeLongNeutral,
  },
  {
    key: 'danger',
    variant: 'harmonic',
    seconds: 0.9,
    seed: 0xda4e01,
    render: renderDangerHarmonic,
  },
  {
    key: 'danger',
    variant: 'neutral',
    seconds: 0.8,
    seed: 0xda4e02,
    render: renderDangerNeutral,
  },
  {
    key: 'info',
    variant: 'harmonic',
    seconds: 0.6,
    seed: 0x1af001,
    render: renderInfoNoMarioHarmonic,
  },
  {
    key: 'info',
    variant: 'neutral',
    seconds: 0.5,
    seed: 0x1af002,
    render: renderInfoNoMarioNeutral,
  },
  {
    key: 'streetphare_alert',
    variant: 'harmonic',
    seconds: 0.9,
    seed: 0xa1e701,
    render: renderStreetPhareAlertHarmonic,
  },
  {
    key: 'streetphare_alert',
    variant: 'neutral',
    seconds: 0.8,
    seed: 0xa1e702,
    render: renderStreetPhareAlertNeutral,
  },
];

/// Exécute [fn] avec un générateur pseudo-aléatoire déterministe.
function withSeededRandom(seed, fn) {
  const original = Math.random;
  let state = seed >>> 0;
  Math.random = () => {
    state = (state * 1664525 + 1013904223) >>> 0;
    return state / 4294967296;
  };
  try {
    return fn();
  } finally {
    Math.random = original;
  }
}

/// Rogne le silence de queue, applique un fondu de sortie et évite l'écrêtage.
function finish(mix) {
  const threshold = 1e-3; // -60 dBFS
  let last = mix.length - 1;
  while (last > 0 && Math.abs(mix[last]) < threshold) last -= 1;
  const end = Math.min(mix.length, last + Math.round(0.05 * SAMPLE_RATE));
  const out = mix.slice(0, end);

  // Fondu de sortie (40 ms) : dernier échantillon à 0, remontée douce.
  const fade = Math.min(out.length, Math.round(0.04 * SAMPLE_RATE));
  for (let i = 0; i < fade; i += 1) {
    out[out.length - 1 - i] *= i / fade;
  }

  // Marge de sécurité : si la somme des voix dépasse 0 dBFS, on normalise.
  let peak = 0;
  for (const s of out) peak = Math.max(peak, Math.abs(s));
  if (peak > 0.99) {
    const scale = 0.99 / peak;
    for (let i = 0; i < out.length; i += 1) out[i] *= scale;
    peak = 0.99;
  }
  return { samples: out, peak };
}

/// Encode un signal mono flottant [-1, 1] en WAV PCM 16 bits.
function encodeWav(samples) {
  const dataSize = samples.length * 2;
  const buffer = Buffer.alloc(44 + dataSize);
  buffer.write('RIFF', 0, 'ascii');
  buffer.writeUInt32LE(36 + dataSize, 4);
  buffer.write('WAVE', 8, 'ascii');
  buffer.write('fmt ', 12, 'ascii');
  buffer.writeUInt32LE(16, 16);
  buffer.writeUInt16LE(1, 20); // PCM entier
  buffer.writeUInt16LE(1, 22); // mono
  buffer.writeUInt32LE(SAMPLE_RATE, 24);
  buffer.writeUInt32LE(SAMPLE_RATE * 2, 28); // byteRate
  buffer.writeUInt16LE(2, 32); // blockAlign
  buffer.writeUInt16LE(16, 34); // bitsPerSample
  buffer.write('data', 36, 'ascii');
  buffer.writeUInt32LE(dataSize, 40);
  for (let i = 0; i < samples.length; i += 1) {
    const s = Math.max(-1, Math.min(1, samples[i]));
    buffer.writeInt16LE(Math.round(s * 32767), 44 + i * 2);
  }
  return buffer;
}

function renderSound(sound) {
  return withSeededRandom(sound.seed, () => {
    const ctx = new OfflineContext(sound.seconds);
    sound.render(ctx);
    return finish(ctx.render());
  });
}

function main() {
  const checkOnly = process.argv.includes('--check');
  mkdirSync(OUT_DIR, { recursive: true });
  let stale = 0;

  for (const sound of SOUNDS) {
    const { samples, peak } = renderSound(sound);
    const wav = encodeWav(samples);
    const name = `sfx_${sound.key}_${sound.variant}.wav`;
    const file = join(OUT_DIR, name);
    const digest = createHash('sha1').update(wav).digest('hex').slice(0, 12);
    const info =
      `${name.padEnd(34)} ${(samples.length / SAMPLE_RATE).toFixed(2)} s  ` +
      `${String(Math.round(wav.length / 1024)).padStart(4)} Ko  ` +
      `crête ${(20 * Math.log10(peak)).toFixed(1)} dBFS  sha1:${digest}`;

    if (checkOnly) {
      const existing = existsSync(file) ? readFileSync(file) : null;
      const upToDate = existing !== null && existing.equals(wav);
      if (!upToDate) stale += 1;
      console.log(`${upToDate ? '✓' : '✗'} ${info}`);
    } else {
      writeFileSync(file, wav);
      console.log(`✓ ${info}`);
    }
  }

  if (checkOnly && stale > 0) {
    console.error(
      `\n${stale} fichier(s) obsolète(s) — relancer : ` +
        'node scripts/generate_audio_assets.mjs',
    );
    process.exitCode = 1;
  }
}

main();
