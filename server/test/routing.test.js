// server/test/routing.test.js
//
// Tests du moteur de routage serveur (Dijkstra en mémoire, graphe Fleurus).
// Lancement : node --test server/test/routing.test.js

const test = require('node:test');
const assert = require('node:assert/strict');
const { routingEngine } = require('../src/services/routing.js');

// Points dans Fleurus (zone couverte par le graphe).
const FLEURUS_A = { lat: 50.4716, lon: 4.546 };
const FLEURUS_B = { lat: 50.4704, lon: 4.5418 };

// Points hors zone couverte (Charleroi ~7 km du graphe, Gembloux ~20 km).
const CHARLEROI = { lat: 50.4108, lon: 4.4446 };
const CHARLEROI_2 = { lat: 50.4118, lon: 4.4466 };
const GEMBLOUX = { lat: 50.56, lon: 4.69 };

test('piéton dans Fleurus : itinéraire routable', () => {
  const r = routingEngine.route(
    FLEURUS_A.lat, FLEURUS_A.lon,
    FLEURUS_B.lat, FLEURUS_B.lon,
    [], 'foot',
  );
  assert.ok(r, 'une route doit être trouvée dans Fleurus');
  assert.ok(r.distanceMeters > 100);
  assert.ok(r.points.length > 2, 'la route doit suivre la voirie');
});

test('voiture dans Fleurus : profil carrossable distinct du piéton', () => {
  const foot = routingEngine.route(
    FLEURUS_A.lat, FLEURUS_A.lon,
    FLEURUS_B.lat, FLEURUS_B.lon,
    [], 'foot',
  );
  const car = routingEngine.route(
    FLEURUS_A.lat, FLEURUS_A.lon,
    FLEURUS_B.lat, FLEURUS_B.lon,
    [], 'car',
  );
  assert.ok(car, 'une route voiture doit être trouvée dans Fleurus');
  assert.notEqual(
    car.distanceMeters,
    foot.distanceMeters,
    'le graphe voiture ne doit pas être le graphe piéton',
  );
});

test('hors zone (Charleroi) : refus, pas de ligne droite de 2 points', () => {
  for (const profile of ['foot', 'car']) {
    const r = routingEngine.route(
      CHARLEROI.lat, CHARLEROI.lon,
      CHARLEROI_2.lat, CHARLEROI_2.lon,
      [], profile,
    );
    assert.equal(r, null, `profil ${profile} : hors zone → null (HTTP 404)`);
  }
});

test('hors zone (Charleroi → Gembloux) : refus, pas de tracé « téléporté »', () => {
  for (const profile of ['foot', 'car']) {
    const r = routingEngine.route(
      CHARLEROI.lat, CHARLEROI.lon,
      GEMBLOUX.lat, GEMBLOUX.lon,
      [], profile,
    );
    assert.equal(r, null, `profil ${profile} : hors zone → null (HTTP 404)`);
  }
});

test('deux points très proches dans Fleurus : trajet trivial accepté', () => {
  // ~25 m au nord-est du centre : les deux points aimantent le même nœud.
  const r = routingEngine.route(
    FLEURUS_A.lat, FLEURUS_A.lon,
    FLEURUS_A.lat + 0.0002, FLEURUS_A.lon + 0.0002,
    [], 'foot',
  );
  assert.ok(r, 'un déplacement de quelques mètres doit être routé');
  assert.ok(r.points.length >= 2);
  assert.ok(r.distanceMeters >= 0);
});

// ── Évitement des zones de danger : détection « traverse encore un danger » ──

const {
  routeCrossesAvoid,
  minDistancePointToPolyline,
} = require('../src/services/routing.js');

test('routeCrossesAvoid : détecte un tracé qui passe dans le rayon d\'un danger', () => {
  const route = { points: [[50.48, 4.54], [50.4836, 4.54]] };
  // Danger à ~14 m du tracé → dans le rayon 25 m.
  assert.equal(
    routeCrossesAvoid(route, [{ lat: 50.48, lon: 4.5402, radius: 25 }]),
    true,
  );
  // Danger à ~350 m du tracé → hors rayon.
  assert.equal(
    routeCrossesAvoid(route, [{ lat: 50.482, lon: 4.545, radius: 25 }]),
    false,
  );
  // Sans zone à éviter → jamais de traversée.
  assert.equal(routeCrossesAvoid(route, []), false);
});

test('minDistancePointToPolyline : distance point → segment correcte', () => {
  // Le point est à ~55 m au nord de l'extrémité du segment.
  const d = minDistancePointToPolyline(
    50.0005, 4.0, [[50.0, 4.0], [50.0, 4.0016]],
  );
  assert.ok(d > 45 && d < 65, `distance attendue ~55 m, obtenu ${Math.round(d)} m`);
});

test('voiture : danger sur un point de coupure du graphe Fleurus → traversée détectée', () => {
  // Cas réel reproduit : le nœud (50.48263, 4.53903) est un point de coupure
  // du graphe voiture de l'extrait Fleurus (aucun détour possible). Le moteur
  // renvoie la route directe, qui traverse la zone : le serveur doit alors
  // tenter les tuiles OSM dynamiques (voir /api/route).
  const avoid = [{ lat: 50.48263, lon: 4.53903, radius: 25, weight: 1e6 }];
  const r = routingEngine.route(
    50.47557, 4.53191, 50.47998, 4.54110, avoid, 'car',
  );
  assert.ok(r, 'une route voiture doit exister');
  assert.equal(routeCrossesAvoid(r, avoid), true);
});

test('voiture : danger évitable → aucun tracé ne traverse la zone', () => {
  const from = [50.4716, 4.5460];
  const to = [50.4880, 4.5300];
  const direct = routingEngine.route(from[0], from[1], to[0], to[1], [], 'car');
  assert.ok(direct);
  const mid = direct.points[Math.floor(direct.points.length / 2)];
  const avoid = [{ lat: mid[0], lon: mid[1], radius: 25, weight: 1e6 }];
  const r = routingEngine.route(from[0], from[1], to[0], to[1], avoid, 'car');
  assert.ok(r);
  assert.equal(
    routeCrossesAvoid(r, avoid),
    false,
    'le détour voiture doit rester hors de la zone de danger',
  );
});

