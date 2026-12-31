let audioCtx, sirenCtx, noMarioCtx, welcomeLongCtx, sirenTimer, activeSkin;
const CYCLE_MS = 2400;
const ctxOf = (ref) => {
  const c = ref() || new (window.AudioContext || window.webkitAudioContext)();
  if (c.state === "suspended") c.resume();
  return c;
};
const getCtx = () => (audioCtx = ctxOf(() => audioCtx));
const getSirenCtx = () => (sirenCtx = ctxOf(() => sirenCtx));
const getNoMarioCtx = () => (noMarioCtx = ctxOf(() => noMarioCtx));
const getWelcomeLongCtx = () => (welcomeLongCtx = ctxOf(() => welcomeLongCtx));
const envRamp = (g, t, dur, peak, atk = .004, rel = 1) => {
  g.gain.setValueAtTime(1e-4, t);
  g.gain.exponentialRampToValueAtTime(peak, t + atk);
  if (rel < 1) g.gain.setValueAtTime(peak * .8, t + dur * rel);
  g.gain.exponentialRampToValueAtTime(1e-4, t + dur);
};
const playOsc = (c, type, f0, f1, t, dur, out, stopPad = .02) => {
  const o = c.createOscillator();
  o.type = type;
  o.frequency.setValueAtTime(f0, t);
  if (f1 != null) o.frequency.exponentialRampToValueAtTime(Math.max(40, f1), t + dur);
  o.connect(out);
  o.start(t);
  o.stop(t + dur + stopPad);
};
const addSnap = (c, t, dur, hpFreq, str) => {
  const n = (c.sampleRate * dur) | 0, b = c.createBuffer(1, n, c.sampleRate), d = b.getChannelData(0);
  for (let i = 0; i < n; i++) d[i] = (Math.random() * 2 - 1) * Math.exp(-i / (n * .22));
  const s = c.createBufferSource(), hp = c.createBiquadFilter(), g = c.createGain();
  s.buffer = b; hp.type = "highpass"; hp.frequency.setValueAtTime(hpFreq, t);
  g.gain.setValueAtTime(str, t); g.gain.exponentialRampToValueAtTime(1e-4, t + dur);
  s.connect(hp).connect(g).connect(c.destination); s.start(t);
};
const addCycleSnap = (c, t, str = .2) => addSnap(c, t, .015, 2000, str);
const makeBus = (c, dt, fb, wet, lpFreq = 2800) => {
  const inG = c.createGain(), d = c.createDelay(1.2), f = c.createGain(), lp = c.createBiquadFilter(), w = c.createGain();
  d.delayTime.setValueAtTime(dt, c.currentTime); f.gain.setValueAtTime(fb, c.currentTime);
  lp.type = "lowpass"; lp.frequency.setValueAtTime(lpFreq, c.currentTime); w.gain.setValueAtTime(wet, c.currentTime);
  inG.connect(c.destination); inG.connect(d).connect(lp).connect(f).connect(d); lp.connect(w).connect(c.destination);
  return inG;
};

function playStreetPhareAlertNeutral() {
  const c = getCtx(), now = c.currentTime;
  for (const { freq, endFreq, start, dur, filterStart, filterEnd } of [
    { freq: 659.25, endFreq: 659.25, start: 0, dur: .09, filterStart: 1500, filterEnd: 1900 },
    { freq: 987.77, endFreq: 987.77, start: .11, dur: .09, filterStart: 2000, filterEnd: 2400 },
    { freq: 880, endFreq: 587.33, start: .22, dur: .34, filterStart: 2200, filterEnd: 1100 },
  ]) {
    const bp = c.createBiquadFilter(), g = c.createGain(), t = now + start;
    bp.type = "bandpass"; bp.frequency.setValueAtTime(filterStart, t); bp.frequency.exponentialRampToValueAtTime(filterEnd, t + dur); bp.Q.setValueAtTime(1.1, t);
    envRamp(g, t, dur, .38, .003, .65);
    for (const det of [0, 3]) playOsc(c, "sawtooth", freq + det, endFreq + det, t, dur, bp, .03);
    bp.connect(g).connect(c.destination);
  }
}
function playStreetPhareAlertHarmonic() {
  const c = getCtx(), now = c.currentTime, lp = c.createBiquadFilter();
  lp.type = "lowpass"; lp.frequency.setValueAtTime(3800, now); lp.Q.setValueAtTime(.7, now); lp.connect(c.destination);
  for (const { freq, endFreq, start, dur, peak } of [
    { freq: 587.33, endFreq: 587.33, start: 0, dur: .11, peak: .28 },
    { freq: 880, endFreq: 880, start: .13, dur: .11, peak: .3 },
    { freq: 739.99, endFreq: 587.33, start: .26, dur: .42, peak: .32 },
  ]) {
    const env = c.createGain(), t = now + start;
    envRamp(env, t, dur, peak, .004); env.connect(lp);
    playOsc(c, "triangle", freq, endFreq, t, dur, env, .03);
    for (const [mult, gainVal] of [[2, .22], [1.5, .1]]) {
      const og = c.createGain(); og.gain.setValueAtTime(gainVal, t);
      playOsc(c, "sine", freq * mult, endFreq * mult, t, dur, og, .03); og.connect(env);
    }
  }
}
function playDangerHarmonic() {
  const c = getCtx(), now = c.currentTime, lp = c.createBiquadFilter();
  lp.type = "lowpass"; lp.frequency.setValueAtTime(5200, now); lp.Q.setValueAtTime(1.1, now); lp.connect(c.destination);
  for (const { freq, endFreq, start, dur, peak } of [
    { freq: 587.33, endFreq: 587.33, start: 0, dur: .085, peak: .34 },
    { freq: 932.33, endFreq: 932.33, start: .095, dur: .085, peak: .38 },
    { freq: 1174.66, endFreq: 1046.5, start: .19, dur: .34, peak: .42 },
  ]) {
    const t = now + start, env = c.createGain();
    addSnap(c, t, .012, 2200, .18); envRamp(env, t, dur, peak, .0015); env.connect(lp);
    playOsc(c, "triangle", freq, endFreq, t, dur, env);
    for (const [mult, gainVal] of [[2, .45], [1.5, .22]]) {
      const og = c.createGain(); og.gain.setValueAtTime(gainVal, t);
      playOsc(c, "sine", freq * mult, endFreq * mult, t, dur, og); og.connect(env);
    }
  }
}
function playDangerNeutral() {
  const c = getCtx(), now = c.currentTime;
  for (const { freq, endFreq, start, dur, f0, f1 } of [
    { freq: 659.25, endFreq: 659.25, start: 0, dur: .08, f0: 2300, f1: 2800 },
    { freq: 932.33, endFreq: 932.33, start: .09, dur: .08, f0: 3000, f1: 3800 },
    { freq: 1046.5, endFreq: 880, start: .18, dur: .3, f0: 3400, f1: 1900 },
  ]) {
    const t = now + start, bp = c.createBiquadFilter(), env = c.createGain();
    addSnap(c, t, .012, 2200, .24);
    bp.type = "bandpass"; bp.frequency.setValueAtTime(f0, t); bp.frequency.exponentialRampToValueAtTime(f1, t + dur); bp.Q.setValueAtTime(1.8, t);
    envRamp(env, t, dur, .45, .0015, .55);
    for (const det of [0, 4]) playOsc(c, "sawtooth", freq + det, endFreq + det, t, dur, bp);
    bp.connect(env).connect(c.destination);
  }
}
function scheduleHarmonicCycle(c, t) {
  const dur = CYCLE_MS / 1000, lp = c.createBiquadFilter(), env = c.createGain();
  addCycleSnap(c, t, .14);
  lp.type = "lowpass"; lp.frequency.setValueAtTime(2400, t); lp.frequency.exponentialRampToValueAtTime(5600, t + dur * .52); lp.frequency.exponentialRampToValueAtTime(2200, t + dur); lp.Q.setValueAtTime(1.4, t);
  envRamp(env, t, dur, .36, .04, .85); env.connect(lp).connect(c.destination);
  const pts = [[0, 587.33], [.25, 932.33], [.55, 1174.66], [.82, 932.33], [1, 587.33]];
  const mk = (type, mult, gainVal) => {
    const o = c.createOscillator(), g = c.createGain();
    o.type = type;
    pts.forEach(([k, f], i) => (i ? o.frequency.exponentialRampToValueAtTime : o.frequency.setValueAtTime).call(o.frequency, f * mult, t + dur * k));
    if (gainVal != null) { g.gain.setValueAtTime(gainVal, t); o.connect(g).connect(env); } else o.connect(env);
    o.start(t); o.stop(t + dur + .03);
  };
  mk("triangle", 1); mk("sine", 2, .45); mk("sine", 1.5, .22);
}
function scheduleNeutralCycle(c, t) {
  const dur = CYCLE_MS / 1000, bp = c.createBiquadFilter(), env = c.createGain();
  addCycleSnap(c, t, .2);
  bp.type = "bandpass"; bp.frequency.setValueAtTime(1400, t); bp.frequency.exponentialRampToValueAtTime(3600, t + dur * .5); bp.frequency.exponentialRampToValueAtTime(1300, t + dur); bp.Q.setValueAtTime(1.7, t);
  envRamp(env, t, dur, .42, .03, .85);
  for (const det of [0, 4]) {
    const o = c.createOscillator(), f = o.frequency;
    o.type = "sawtooth"; f.setValueAtTime(620 + det, t); f.exponentialRampToValueAtTime(1480 + det, t + dur * .52); f.exponentialRampToValueAtTime(620 + det, t + dur);
    o.connect(bp); o.start(t); o.stop(t + dur + .03);
  }
  bp.connect(env).connect(c.destination);
}
const stopSirenLoop = () => (activeSkin = null, clearTimeout(sirenTimer), sirenTimer = null);
function startSirenLoop(skin) {
  stopSirenLoop(); activeSkin = skin; const c = getSirenCtx();
  const tick = () => { if (!activeSkin) return; (activeSkin === "harmonic" ? scheduleHarmonicCycle : scheduleNeutralCycle)(c, c.currentTime + .02); sirenTimer = setTimeout(tick, CYCLE_MS); };
  tick();
}
function playInfoNoMarioHarmonic() {
  const c = getNoMarioCtx(), now = c.currentTime, lp = c.createBiquadFilter();
  lp.type = "lowpass"; lp.frequency.setValueAtTime(2400, now); lp.Q.setValueAtTime(.8, now); lp.connect(c.destination);
  for (const { freq, endFreq, start, dur, peak } of [
    { freq: 783.99, endFreq: 783.99, start: 0, dur: .16, peak: .2 },
    { freq: 698.46, endFreq: 659.25, start: .15, dur: .26, peak: .22 },
  ]) {
    const t = now + start, env = c.createGain();
    envRamp(env, t, dur, peak, .018); env.connect(lp);
    for (const det of [-4, 4]) playOsc(c, "sine", freq + det, endFreq + det, t, dur, env, .03);
  }
}
function playInfoNoMarioNeutral() {
  const c = getNoMarioCtx(), now = c.currentTime, bp = c.createBiquadFilter();
  bp.type = "bandpass"; bp.frequency.setValueAtTime(1950, now); bp.Q.setValueAtTime(2.4, now); bp.connect(c.destination);
  for (const { freq, start, dur, peak } of [
    { freq: 1046.5, start: 0, dur: .07, peak: .16 },
    { freq: 932.33, start: .13, dur: .14, peak: .15 },
  ]) {
    const t = now + start, env = c.createGain();
    envRamp(env, t, dur, peak, .006); env.connect(bp); playOsc(c, "triangle", freq, null, t, dur, env);
  }
}
function playWelcomeLongHarmonic() {
  const c = getWelcomeLongCtx(), now = c.currentTime, out = makeBus(c, .25, .36, .4);
  const notes = [
    { freq: 293.66, start: 0, dur: .48, peak: .16, type: "triangle" },
    { freq: 440, start: .11, dur: .46, peak: .15, type: "sine" },
    { freq: 587.33, start: .23, dur: .48, peak: .15, type: "triangle" },
    { freq: 739.99, start: .36, dur: .56, peak: .16, type: "sine" },
    { freq: 659.25, start: .54, dur: .85, peak: .18, type: "sine" },
  ];
  notes.forEach(({ freq, start, dur, peak, type }, i) => {
    const t = now + start, env = c.createGain(), o = c.createOscillator();
    envRamp(env, t, dur, peak, .025); o.type = type; o.frequency.setValueAtTime(freq * .995, t); o.frequency.exponentialRampToValueAtTime(freq, t + .07);
    if (!i) { const sg = c.createGain(); sg.gain.setValueAtTime(.35, t); playOsc(c, "sine", freq * .5, null, t, dur, sg, .05); sg.connect(env); }
    o.connect(env).connect(out); o.start(t); o.stop(t + dur + .05);
  });
}
function playWelcomeLongNeutral() {
  const c = getWelcomeLongCtx(), now = c.currentTime, out = makeBus(c, .18, .22, .25), lp = c.createBiquadFilter();
  lp.type = "lowpass"; lp.frequency.setValueAtTime(750, now); lp.frequency.exponentialRampToValueAtTime(3600, now + .75); lp.Q.setValueAtTime(1.1, now); lp.connect(out);
  for (const { freq, start, dur, peak } of [
    { freq: 293.66, start: 0, dur: .24, peak: .16 }, { freq: 440, start: .1, dur: .24, peak: .16 },
    { freq: 659.25, start: .21, dur: .26, peak: .17 }, { freq: 880, start: .34, dur: .3, peak: .18 },
    { freq: 783.99, start: .52, dur: .62, peak: .19 },
  ]) {
    const t = now + start, env = c.createGain();
    envRamp(env, t, dur, peak, .012);
    for (const det of [-3, 3]) playOsc(c, "triangle", freq + det, null, t, dur, env, .05);
    env.connect(lp);
  }
}

for (const [id, fn] of [
  ["btn-welcome-long-h", playWelcomeLongHarmonic], ["btn-welcome-long-n", playWelcomeLongNeutral],
  ["btn-info-no-mario-h", playInfoNoMarioHarmonic], ["btn-info-no-mario-n", playInfoNoMarioNeutral],
  ["btn-siren-harmonic", () => startSirenLoop("harmonic")], ["btn-siren-neutral", () => startSirenLoop("neutral")],
  ["btn-siren-stop", stopSirenLoop], ["test-btn4", playStreetPhareAlertHarmonic],
  ["test-btn3", playStreetPhareAlertNeutral], ["btn-harmonic", playDangerHarmonic], ["btn-neutral", playDangerNeutral],
]) document.getElementById(id)?.addEventListener("click", fn);