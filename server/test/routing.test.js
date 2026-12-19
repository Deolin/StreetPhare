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
