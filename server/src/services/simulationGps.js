// server/src/services/simulationGps.js
//
// Simulateur de déplacement GPS (« appareil virtuel ») pour les tests de
// bout en bout sans se déplacer physiquement.
//
// Le service fait se déplacer un point virtuel le long d'un trajet
// (polyligne) à une vitesse donnée (km/h), à raison d'un tick par seconde :
//   - position, cap, distance parcourue, progression et ETA sont recalculés ;
//   - les entrées / sorties des zones de géorepérage sont journalisées
//     (utile pour vérifier un scénario d'itinéraire « zone sûre → danger ») ;
//   - l'état est diffusé aux clients d'administration (carte du dashboard)
//     et aux clients mesh/mobiles (`kind: 'sim_gps'`) : une application en
//     mode debug peut alors injecter cette position dans son
//     `GeofencingService` et se croire réellement en mouvement.
//
// Toutes les fonctions sont déterministes (`step(seconds)` avance le temps
// sans timer) : les tests unitaires n'ont ni sleep ni intervalle à attendre.

const store = require('../store');
const { broadcast, broadcastToMesh } = require('./broadcast');

const TICK_MS = 1000;
const DEFAULT_SPEED_KMH = 5;        // allure d'un piéton
const MIN_SPEED_KMH = 0.1;
const MAX_SPEED_KMH = 200;
const MAX_TRAIL_POINTS = 600;
const MAX_EVENTS = 120;
const MIN_POINT_DISTANCE_M = 0.5;   // points plus proches fusionnés
const MAX_SUBSTEPS = 10000;         // garde-fou anti-boucle infinie (mode loop)

const log = (m) => console.log(`[SIM GPS] ${m}`);

// ── Utilitaires géométriques ────────────────────────────────────────────
const EARTH_RADIUS_M = 6371000;
const toRad = (d) => (d * Math.PI) / 180;
const toDeg = (r) => (r * 180) / Math.PI;

/// Distance haversine (mètres) entre deux points { lat, lng }.
function haversineMeters(a, b) {
  const dLat = toRad(b.lat - a.lat);
  const dLng = toRad(b.lng - a.lng);
  const lat1 = toRad(a.lat);
  const lat2 = toRad(b.lat);
  const h = Math.sin(dLat / 2) ** 2 +
    Math.cos(lat1) * Math.cos(lat2) * Math.sin(dLng / 2) ** 2;
  return 2 * EARTH_RADIUS_M * Math.asin(Math.min(1, Math.sqrt(h)));
}

/// Cap (degrés, 0 = nord, sens horaire) du point a vers le point b.
function bearingDeg(a, b) {
  const lat1 = toRad(a.lat);
  const lat2 = toRad(b.lat);
  const dLng = toRad(b.lng - a.lng);
  const y = Math.sin(dLng) * Math.cos(lat2);
  const x = Math.cos(lat1) * Math.sin(lat2) -
    Math.sin(lat1) * Math.cos(lat2) * Math.cos(dLng);
  return (toDeg(Math.atan2(y, x)) + 360) % 360;
}

/// Accepte `[lat, lng]` (format `/api/route`), `{ lat, lng }` ou `{ lat, lon }`.
function normalizePoint(p) {
  if (Array.isArray(p) && p.length >= 2) {
    const lat = Number(p[0]);
    const lng = Number(p[1]);
    return Number.isFinite(lat) && Number.isFinite(lng) ? { lat, lng } : null;
  }
  if (p && typeof p === 'object') {
    const lat = Number(p.lat);
    const lng = Number(p.lng != null ? p.lng : p.lon);
    return Number.isFinite(lat) && Number.isFinite(lng) ? { lat, lng } : null;
  }
  return null;
}

const round6 = (v) => Math.round(v * 1e6) / 1e6;

// ── État interne ────────────────────────────────────────────────────────
const state = {
  route: [],              // [{ lat, lng }] — polyligne du trajet
  cumulative: [],         // distance cumulée (m) à chaque point de `route`
  totalMeters: 0,
  traveledMeters: 0,
  position: null,         // { lat, lng }
  headingDeg: 0,
  speedKmh: DEFAULT_SPEED_KMH,
  loop: false,
  playing: false,
  finished: false,
  timer: null,
  trail: [],              // [[lat, lng], ...] — trace parcourue
  events: [],             // [{ at, type, message, lat, lng, ... }]
  insideZones: new Set(), // ids des zones de géorepérage actuellement couvertes
  updatedAt: null,
  startedAt: null,
};

module.exports.__state = state; // (debug / tests)

// NB : `module.exports` est réassigné en fin de fichier (liste exhaustive).

function _pushEvent(type, message, extra = {}) {
  const evt = {
    at: new Date().toISOString(),
    type,
    message,
    lat: state.position ? round6(state.position.lat) : null,
    lng: state.position ? round6(state.position.lng) : null,
    ...extra,
  };
  state.events.push(evt);
  if (state.events.length > MAX_EVENTS) state.events.splice(0, state.events.length - MAX_EVENTS);
  broadcast('sim_gps_event', { event: evt });
  log(`${type.toUpperCase()} ${message}`);
  return evt;
}

function _stopTimer() {
  if (state.timer) {
    clearInterval(state.timer);
    state.timer = null;
  }
}

// ── Trajet ──────────────────────────────────────────────────────────────

/// Recalcule les distances cumulées de `state.route`.
function _rebuildCumulative() {
  state.cumulative = [];
  let total = 0;
  for (let i = 0; i < state.route.length; i++) {
    if (i > 0) total += haversineMeters(state.route[i - 1], state.route[i]);
    state.cumulative.push(total);
  }
  state.totalMeters = total;
}

/// Définit un nouveau trajet à partir d'une liste de points.
/// Les points trop proches (< 0,5 m) sont fusionnés (segments nuls interdits).
function setRoute(points) {
  const list = (Array.isArray(points) ? points : []).map(normalizePoint).filter(Boolean);
  const route = [];
  for (const p of list) {
    const last = route[route.length - 1];
    if (!last || haversineMeters(last, p) > MIN_POINT_DISTANCE_M) route.push(p);
  }

  state.route = route;
  _rebuildCumulative();
  state.traveledMeters = 0;
  state.finished = false;
  state.trail = [];
  state.insideZones = new Set();
  state.position = route.length ? { ...route[0] } : null;
  state.headingDeg = route.length > 1 ? bearingDeg(route[0], route[1]) : 0;
  state.updatedAt = new Date().toISOString();
  if (route.length < 2) {
    state.playing = false;
    _stopTimer();
  }
  _pushEvent('route', `Trajet défini : ${route.length} point(s), ${Math.round(state.totalMeters)} m`);
  return getState();
}

/// Ajoute un point à la fin du trajet (construction au clic sur la carte).
function appendPoint(point) {
  const p = normalizePoint(point);
  if (!p) return getState();
  return setRoute(state.route.concat([p]));
}

/// Efface le trajet, la trace et le journal d'événements.
function clearRoute() {
  _stopTimer();
  state.route = [];
  state.cumulative = [];
  state.totalMeters = 0;
  state.traveledMeters = 0;
  state.position = null;
  state.headingDeg = 0;
  state.trail = [];
  state.events = [];
  state.insideZones = new Set();
  state.playing = false;
  state.finished = false;
  state.startedAt = null;
  state.updatedAt = new Date().toISOString();
  _broadcast();
  return getState();
}

// ── Position sur le trajet ──────────────────────────────────────────────

/// Position interpolée à `dist` mètres du départ (et cap du segment courant).
function _positionAtDistance(dist) {
  if (state.route.length === 0) return null;
  if (state.route.length === 1 || state.totalMeters <= 0) {
    return { lat: state.route[0].lat, lng: state.route[0].lng, headingDeg: 0 };
  }
  const d = Math.min(Math.max(dist, 0), state.totalMeters);
  let i = 1;
  while (i < state.cumulative.length && state.cumulative[i] < d) i++;
  const a = state.route[i - 1];
  const b = state.route[i] || state.route[state.route.length - 1];
  const segStart = state.cumulative[i - 1];
  const segLen = state.cumulative[i] - segStart;
  const t = segLen > 0 ? (d - segStart) / segLen : 0;
  return {
    lat: a.lat + (b.lat - a.lat) * t,
    lng: a.lng + (b.lng - a.lng) * t,
    headingDeg: bearingDeg(a, b),
  };
}

function _appendTrail(pos) {
  const last = state.trail[state.trail.length - 1];
  const pt = [round6(pos.lat), round6(pos.lng)];
  if (last && last[0] === pt[0] && last[1] === pt[1]) return;
  state.trail.push(pt);
  if (state.trail.length > MAX_TRAIL_POINTS) {
    state.trail.splice(0, state.trail.length - MAX_TRAIL_POINTS);
  }
}

/// Détecte les entrées / sorties de zones de géorepérage.
function _detectZones() {
  if (!state.position) return;
  const zones = (typeof store.getGeofencingZones === 'function' && store.getGeofencingZones()) || [];
  const nowInside = new Set();
  for (const z of zones) {
    const radius = Number(z.radiusMeters) || 0;
    if (radius <= 0 || z.lat == null || z.lng == null) continue;
    const d = haversineMeters(state.position, { lat: Number(z.lat), lng: Number(z.lng) });
    if (d <= radius) {
      nowInside.add(z.id);
      if (!state.insideZones.has(z.id)) {
        _pushEvent('zone_enter', `Entrée dans la zone « ${z.name || z.id} » (rayon ${Math.round(radius)} m)`,
          { zoneId: z.id, zoneName: z.name || z.id, distanceMeters: Math.round(d) });
      }
    } else if (state.insideZones.has(z.id)) {
      _pushEvent('zone_exit', `Sortie de la zone « ${z.name || z.id} »`,
        { zoneId: z.id, zoneName: z.name || z.id, distanceMeters: Math.round(d) });
    }
  }
  state.insideZones = nowInside;
}

/// Avance le curseur du trajet de `dtSeconds` secondes à la vitesse courante.
function _advance(dtSeconds) {
  if (!state.position) return;
  if (state.route.length < 2) {
    _detectZones();
    state.updatedAt = new Date().toISOString();
    return;
  }
  const speedMps = (state.speedKmh * 1000) / 3600;
  let remaining = speedMps * dtSeconds;
  let guard = 0;

  while (remaining > 0.001 && guard++ < MAX_SUBSTEPS) {
    const left = state.totalMeters - state.traveledMeters;
    if (left <= 0.001) {
      if (state.loop) {
        state.traveledMeters = 0;
        state.trail = [];
        _pushEvent('loop', 'Boucle : retour au point de départ');
        continue;
      }
      state.finished = true;
      state.playing = false;
      _stopTimer();
      _pushEvent('finished', `Trajet terminé (${Math.round(state.totalMeters)} m parcourus)`);
      break;
    }
    const stepM = Math.min(remaining, left);
    state.traveledMeters += stepM;
    remaining -= stepM;
  }

  const pos = _positionAtDistance(state.traveledMeters);
  state.position = { lat: pos.lat, lng: pos.lng };
  state.headingDeg = pos.headingDeg;
  state.updatedAt = new Date().toISOString();
  _appendTrail(pos);
  _detectZones();
}

// ── Pilotage ────────────────────────────────────────────────────────────

function play() {
  if (state.route.length < 2) return getState();
  if (state.finished || state.traveledMeters >= state.totalMeters) {
    state.traveledMeters = 0;
    state.trail = [];
    state.finished = false;
  }
  state.playing = true;
  state.startedAt = state.startedAt || new Date().toISOString();
  if (!state.timer) state.timer = setInterval(_tick, TICK_MS);
  _pushEvent('play', `Lecture démarrée (${state.speedKmh} km/h${state.loop ? ', boucle' : ''})`);
  _broadcast();
  return getState();
}

function pause() {
  state.playing = false;
  _stopTimer();
  _pushEvent('pause', 'Lecture en pause');
  _broadcast();
  return getState();
}

/// Arrête la lecture et remet l'appareil au départ du trajet.
function stop() {
  _stopTimer();
  state.playing = false;
  state.finished = false;
  state.traveledMeters = 0;
  state.trail = [];
  state.insideZones = new Set();
  state.position = state.route.length ? { ...state.route[0] } : null;
  state.headingDeg = state.route.length > 1 ? bearingDeg(state.route[0], state.route[1]) : 0;
  state.updatedAt = new Date().toISOString();
  _pushEvent('stop', 'Lecture arrêtée (retour au départ)');
  _broadcast();
  return getState();
}

function setSpeed(kmh) {
  const v = Number(kmh);
  if (!Number.isFinite(v)) return getState();
  state.speedKmh = Math.min(MAX_SPEED_KMH, Math.max(MIN_SPEED_KMH, Math.round(v * 10) / 10));
  state.updatedAt = new Date().toISOString();
  _broadcast();
  return getState();
}

function setLoop(loop) {
  state.loop = !!loop;
  state.updatedAt = new Date().toISOString();
  _broadcast();
  return getState();
}

/// Déplace instantanément l'appareil à `(lat, lng)`.
/// Si un trajet existe, le curseur est recalé au point du trajet le plus proche.
function teleport(lat, lng) {
  const target = normalizePoint({ lat, lng });
  if (!target) return getState();
  state.position = target;

  if (state.route.length > 1) {
    // Point du trajet le plus proche (projection en mètres locaux).
    let best = { d: Infinity, traveled: 0, heading: state.headingDeg };
    for (let i = 1; i < state.route.length; i++) {
      const a = state.route[i - 1];
      const b = state.route[i];
      const segLen = state.cumulative[i] - state.cumulative[i - 1];
      const cosLat = Math.cos(toRad(a.lat));
      const bx = (b.lng - a.lng) * 111320 * cosLat;
      const by = (b.lat - a.lat) * 110540;
      const px = (target.lng - a.lng) * 111320 * cosLat;
      const py = (target.lat - a.lat) * 110540;
      const len2 = bx * bx + by * by;
      let t = len2 > 0 ? (px * bx + py * by) / len2 : 0;
      t = Math.min(1, Math.max(0, t));
      const dx = px - bx * t;
      const dy = py - by * t;
      const d = Math.sqrt(dx * dx + dy * dy);
      if (d < best.d) {
        best = {
          d,
          traveled: state.cumulative[i - 1] + segLen * t,
          heading: bearingDeg(a, b),
        };
      }
    }
    state.traveledMeters = best.traveled;
    state.headingDeg = best.heading;
    state.finished = false;
  }

  state.insideZones = new Set();
  state.updatedAt = new Date().toISOString();
  _appendTrail(state.position);
  _detectZones();
  _pushEvent('teleport', `Téléportation en ${target.lat.toFixed(5)}, ${target.lng.toFixed(5)}`);
  _broadcast();
  return getState();
}

/// Avance manuellement de `seconds` secondes (pas-à-pas, sans lecture).
function step(seconds = 1) {
  const dt = Number(seconds);
  if (!Number.isFinite(dt) || dt <= 0) return getState();
  if (state.finished) return getState();
  _advance(Math.min(dt, 3600));
  _broadcast();
  return getState();
}

// ── Tick temps réel ─────────────────────────────────────────────────────

function _tick() {
  try {
    if (!state.playing) return;
    _advance(TICK_MS / 1000);
    _broadcast();
  } catch (err) {
    // Blindage : une erreur dans le tick ne doit jamais faire planter le
    // processus (callback de setInterval, hors contexte Express).
    log(`Erreur tick : ${err.message}`);
  }
}

// ── Diffusion ───────────────────────────────────────────────────────────

function _broadcast() {
  const speedMps = (state.speedKmh * 1000) / 3600;
  const remaining = Math.max(0, state.totalMeters - state.traveledMeters);
  broadcast('sim_gps_update', {
    position: state.position,
    headingDeg: Math.round(state.headingDeg),
    speedKmh: state.speedKmh,
    traveledMeters: Math.round(state.traveledMeters),
    totalMeters: Math.round(state.totalMeters),
    remainingMeters: Math.round(remaining),
    etaSeconds: speedMps > 0 ? Math.round(remaining / speedMps) : null,
    progressPct: state.totalMeters > 0
      ? Math.round((state.traveledMeters / state.totalMeters) * 100)
      : 0,
    playing: state.playing,
    finished: state.finished,
    loop: state.loop,
    trail: state.trail,
    zoneInside: [...state.insideZones],
    ts: new Date().toISOString(),
  });

  // Clients mesh/mobiles : une application en mode debug peut injecter cette
  // position dans son GeofencingService (test de bout en bout sans GPS réel).
  if (state.position) {
    broadcastToMesh('sim_gps', {
      lat: round6(state.position.lat),
      lng: round6(state.position.lng),
      heading: Math.round(state.headingDeg),
      speedMps: Math.round(speedMps * 100) / 100,
      accuracy: 8,
      playing: state.playing,
      sim: true,
      ts: new Date().toISOString(),
    });
  }
}

// ── Lecture de l'état ───────────────────────────────────────────────────

function getState() {
  const speedMps = (state.speedKmh * 1000) / 3600;
  const remaining = Math.max(0, state.totalMeters - state.traveledMeters);
  return {
    route: state.route,
    totalMeters: Math.round(state.totalMeters),
    traveledMeters: Math.round(state.traveledMeters),
    remainingMeters: Math.round(remaining),
    etaSeconds: speedMps > 0 ? Math.round(remaining / speedMps) : null,
    progressPct: state.totalMeters > 0
      ? Math.round((state.traveledMeters / state.totalMeters) * 100)
      : 0,
    position: state.position
      ? { lat: round6(state.position.lat), lng: round6(state.position.lng) }
      : null,
    headingDeg: Math.round(state.headingDeg),
    speedKmh: state.speedKmh,
    loop: state.loop,
    playing: state.playing,
    finished: state.finished,
    trail: state.trail,
    events: state.events,
    zoneInside: [...state.insideZones],
    updatedAt: state.updatedAt,
  };
}

/// Arrête tout et remet le simulateur GPS à zéro (utilisé par la purge).
function purge() {
  _stopTimer();
  state.route = [];
  state.cumulative = [];
  state.totalMeters = 0;
  state.traveledMeters = 0;
  state.position = null;
  state.headingDeg = 0;
  state.trail = [];
  state.events = [];
  state.insideZones = new Set();
  state.playing = false;
  state.finished = false;
  state.startedAt = null;
  state.speedKmh = DEFAULT_SPEED_KMH;
  state.loop = false;
  state.updatedAt = new Date().toISOString();
  broadcast('sim_gps_update', {
    position: null,
    trail: [],
    playing: false,
    finished: false,
    totalMeters: 0,
    traveledMeters: 0,
    remainingMeters: 0,
    progressPct: 0,
    purged: true,
    ts: new Date().toISOString(),
  });
  return { purged: true };
}

module.exports = {
  DEFAULT_SPEED_KMH,
  MIN_SPEED_KMH,
  MAX_SPEED_KMH,
  __state: state, // (debug / tests)
  haversineMeters,
  bearingDeg,
  setRoute,
  appendPoint,
  clearRoute,
  play,
  pause,
  stop,
  setSpeed,
  setLoop,
  teleport,
  step,
  getState,
  purge,
};
