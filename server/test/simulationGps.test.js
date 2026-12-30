// server/test/simulationGps.test.js
//
// Tests du traceur GPS virtuel (`services/simulationGps`) : interpolation le
// long d'une polyligne, vitesse, boucle, pas-à-pas, téléportation et
// détection des zones de géorepérage.
//
// Aucun timer réel n'est attendu : tout passe par `step(seconds)`.

const test = require('node:test');
const assert = require('node:assert/strict');

const gps = require('../src/services/simulationGps');
const store = require('../src/store');

// Trajet de référence : 2 points distants d'environ 222 m (0,002° de latitude).
const A = { lat: 50.4762, lng: 4.5422 };
const B = { lat: 50.4782, lng: 4.5422 };

function reset() {
  gps.purge();
  store.geofencingZones.length = 0;
}

test('haversineMeters : 0,002° de latitude ≈ 222 m', () => {
  const d = gps.haversineMeters(A, B);
  assert.ok(d > 215 && d < 230, `distance inattendue : ${d}`);
});

test('bearingDeg : plein nord = 0°, plein est = 90°', () => {
  assert.ok(Math.abs(gps.bearingDeg(A, B) - 0) < 0.5);
  const east = gps.bearingDeg(A, { lat: A.lat, lng: A.lng + 0.002 });
  assert.ok(Math.abs(east - 90) < 0.5, `cap est inattendu : ${east}`);
});

test('setRoute : distances cumulées, position initiale et cap', () => {
  reset();
  const s = gps.setRoute([A, B]);
  assert.equal(s.route.length, 2);
  assert.ok(Math.abs(s.totalMeters - gps.haversineMeters(A, B)) <= 1);
  assert.equal(s.traveledMeters, 0);
  assert.deepEqual(s.position, { lat: A.lat, lng: A.lng });
  assert.ok(Math.abs(s.headingDeg) <= 1);
  assert.equal(s.playing, false);
});

test('setRoute : accepte [lat,lng] et [{lat,lng}], fusionne les points identiques', () => {
  reset();
  const s = gps.setRoute([[50.4762, 4.5422], { lat: 50.4762, lng: 4.5422 }, [50.4782, 4.5422]]);
  assert.equal(s.route.length, 2, 'le doublon à moins de 0,5 m doit être fusionné');
});

test('step : avance à la vitesse demandée (10 km/h ≈ 2,78 m/s)', () => {
  reset();
  gps.setRoute([A, B]);
  gps.setSpeed(10);
  // `getState()` arrondit les distances au mètre : tolérance de 0,5 m.
  const s1 = gps.step(1);
  assert.ok(Math.abs(s1.traveledMeters - 2.78) <= 0.5, `parcouru=${s1.traveledMeters}`);
  const s10 = gps.step(9);
  assert.ok(Math.abs(s10.traveledMeters - 27.8) <= 0.5, `parcouru=${s10.traveledMeters}`);
  assert.ok(s10.trail.length >= 2, 'la trace doit contenir les positions intermédiaires');
  // Le cap reste plein nord et la position progresse vers B.
  assert.ok(s10.position.lat > A.lat && s10.position.lat < B.lat);
});

test('step : arrivée en fin de trajet → finished, plus d\'avance', () => {
  reset();
  gps.setRoute([A, B]);
  gps.setSpeed(100); // 27,8 m/s → ~8 s pour 222 m
  const s = gps.step(20);
  assert.equal(s.finished, true);
  assert.equal(s.playing, false);
  assert.equal(s.progressPct, 100);
  assert.equal(s.remainingMeters, 0);
  assert.deepEqual(s.position, { lat: B.lat, lng: B.lng });
  assert.ok(s.events.some(e => e.type === 'finished'));
  // Un nouveau step ne dépasse pas l'arrivée.
  const s2 = gps.step(5);
  assert.equal(s2.traveledMeters, s.totalMeters);
});

test('loop : repart au départ au lieu de terminer', () => {
  reset();
  gps.setRoute([A, B]);
  gps.setLoop(true);
  gps.setSpeed(100);
  const s = gps.step(20); // > durée totale → boucle
  assert.equal(s.finished, false);
  assert.equal(s.loop, true);
  assert.ok(s.events.some(e => e.type === 'loop'));
  assert.ok(s.traveledMeters >= 0 && s.traveledMeters <= s.totalMeters);
});

test('play / pause / stop : la lecture n\'avance que si playing', () => {
  reset();
  gps.setRoute([A, B]);
  gps.setSpeed(10);
  const playing = gps.play();
  assert.equal(playing.playing, true);
  const paused = gps.pause();
  assert.equal(paused.playing, false);
  const stopped = gps.stop();
  assert.equal(stopped.traveledMeters, 0);
  assert.deepEqual(stopped.position, { lat: A.lat, lng: A.lng });
  assert.equal(stopped.trail.length, 0);
  gps.purge(); // libère le timer éventuel
});

test('play sans trajet : reste inactif (aucun timer lancé)', () => {
  reset();
  const s = gps.play();
  assert.equal(s.playing, false);
  assert.equal(gps.__state.timer, null);
});

test('teleport : recale le curseur sur le point du trajet le plus proche', () => {
  reset();
  gps.setRoute([A, B]);
  // Point à mi-chemin, légèrement décalé à l'est (≈ 7 m).
  const mid = { lat: (A.lat + B.lat) / 2, lng: A.lng + 0.0001 };
  const s = gps.teleport(mid.lat, mid.lng);
  const half = s.totalMeters / 2;
  assert.ok(Math.abs(s.traveledMeters - half) < 15, `curseur=${s.traveledMeters} / moitié=${half}`);
  assert.ok(s.events.some(e => e.type === 'teleport'));
});

test('zones de géorepérage : entrée puis sortie journalisées', () => {
  reset();
  store.addGeofencingZone({
    name: 'Zone test', type: 'safe', lat: A.lat, lng: A.lng, radiusMeters: 30, simulated: true,
  });
  gps.setRoute([A, B]);
  gps.setSpeed(20); // 5,56 m/s

  // Départ dans la zone → entrée détectée au premier pas.
  let s = gps.step(1);
  assert.ok(s.events.some(e => e.type === 'zone_enter' && e.zoneName === 'Zone test'), JSON.stringify(s.events));

  // Après ~40 s (≈ 222 m) on est sorti de la zone (rayon 30 m).
  s = gps.step(40);
  assert.ok(s.events.some(e => e.type === 'zone_exit' && e.zoneName === 'Zone test'), JSON.stringify(s.events));
  assert.equal(s.zoneInside.length, 0);
});

test('clearRoute / purge : remise à zéro complète', () => {
  reset();
  gps.setRoute([A, B]);
  gps.setSpeed(30);
  gps.step(2);
  const cleared = gps.clearRoute();
  assert.equal(cleared.route.length, 0);
  assert.equal(cleared.totalMeters, 0);
  assert.equal(cleared.position, null);
  assert.equal(cleared.trail.length, 0);
  assert.equal(cleared.events.length, 0);
  assert.equal(cleared.speedKmh, 30, 'clearRoute ne change pas la vitesse');
  gps.purge();
  assert.equal(gps.getState().speedKmh, gps.DEFAULT_SPEED_KMH);
});

test('setSpeed : bornes respectées et arrondi au dixième', () => {
  reset();
  assert.equal(gps.setSpeed(999).speedKmh, gps.MAX_SPEED_KMH);
  assert.equal(gps.setSpeed(-4).speedKmh, gps.MIN_SPEED_KMH);
  assert.equal(gps.setSpeed(12.34).speedKmh, 12.3);
  gps.purge();
});
