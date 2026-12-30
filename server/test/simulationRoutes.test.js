// server/test/simulationRoutes.test.js
//
// Test d'intégration HTTP des routes du GPS virtuel
// (`/api/admin/simulation/gps/*`) : montage Express réel + JWT admin.
//
// Vérifie le câblage complet : définition d'un trajet, lecture, pas-à-pas,
// téléportation, vitesse, boucle, purge — et les erreurs 400 attendues.

process.env.NODE_ENV = 'test';

const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const jwt = require('jsonwebtoken');

const config = require('../src/config');
const simulationRouter = require('../src/routes/simulation');
const gps = require('../src/services/simulationGps');
const store = require('../src/store');

const TOKEN = jwt.sign({ role: 'admin', username: 'test' }, config.jwtSecret, {
  algorithm: 'HS256',
  expiresIn: '1h',
});

const A = { lat: 50.4762, lng: 4.5422 };
const B = { lat: 50.4782, lng: 4.5422 };

let server;
let baseUrl;

test.before(() => new Promise((resolve) => {
  const app = express();
  app.use(express.json());
  app.use('/api/admin/simulation', simulationRouter);
  server = app.listen(0, '127.0.0.1', () => {
    baseUrl = `http://127.0.0.1:${server.address().port}`;
    resolve();
  });
}));

test.after(() => new Promise((resolve) => { server.close(resolve); }));

async function api(method, path, body) {
  const res = await fetch(`${baseUrl}/api/admin/simulation${path}`, {
    method,
    headers: { Authorization: `Bearer ${TOKEN}`, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  const json = await res.json().catch(() => ({}));
  return { status: res.status, json };
}

test('GET /gps : état initial conforme', async () => {
  gps.purge();
  const { status, json } = await api('GET', '/gps');
  assert.equal(status, 200);
  assert.deepEqual(json.route, []);
  assert.equal(json.playing, false);
  assert.equal(json.position, null);
  assert.equal(json.speedKmh, gps.DEFAULT_SPEED_KMH);
});

test('POST /gps/route : définit un trajet puis /gps/play le met en lecture', async () => {
  gps.purge();
  const route = await api('POST', '/gps/route', { points: [[A.lat, A.lng], [B.lat, B.lng]] });
  assert.equal(route.status, 201);
  assert.equal(route.json.route.length, 2);
  assert.ok(route.json.totalMeters > 200);

  const play = await api('POST', '/gps/play', {});
  assert.equal(play.status, 200);
  assert.equal(play.json.playing, true);

  const pause = await api('POST', '/gps/pause', {});
  assert.equal(pause.json.playing, false);
  gps.purge();
});

test('POST /gps/route : refuse un trajet vide ou un seul point', async () => {
  const empty = await api('POST', '/gps/route', { points: [] });
  assert.equal(empty.status, 400);
  const single = await api('POST', '/gps/route', { points: [[A.lat, A.lng]] });
  assert.equal(single.status, 400);
  const identical = await api('POST', '/gps/route', { points: [[A.lat, A.lng], [A.lat, A.lng]] });
  assert.equal(identical.status, 400);
});

test('POST /gps/play : 400 sans trajet', async () => {
  gps.purge();
  const r = await api('POST', '/gps/play', {});
  assert.equal(r.status, 400);
  assert.match(r.json.error, /trajet/i);
});

test('POST /gps/point : ajoute des points un par un (tracé au clic)', async () => {
  gps.purge();
  await api('POST', '/gps/point', { lat: A.lat, lng: A.lng });
  const r = await api('POST', '/gps/point', { lat: B.lat, lng: B.lng });
  assert.equal(r.status, 201);
  assert.equal(r.json.route.length, 2);
  gps.purge();
});

test('POST /gps/step : avance le curseur, /gps/stop revient au départ', async () => {
  gps.purge();
  await api('POST', '/gps/route', { points: [A, B] });
  await api('POST', '/gps/speed', { kmh: 36 }); // 10 m/s
  const step = await api('POST', '/gps/step', { seconds: 3 });
  assert.equal(step.status, 200);
  assert.ok(Math.abs(step.json.traveledMeters - 30) <= 1, `parcouru=${step.json.traveledMeters}`);
  assert.ok(step.json.position.lat > A.lat);

  const stop = await api('POST', '/gps/stop', {});
  assert.equal(stop.json.traveledMeters, 0);
  assert.equal(stop.json.position.lat, A.lat);
  assert.equal(stop.json.position.lng, A.lng);
  gps.purge();
});

test('POST /gps/teleport + /gps/loop + /gps/speed', async () => {
  gps.purge();
  await api('POST', '/gps/route', { points: [A, B] });
  const teleport = await api('POST', '/gps/teleport', { lat: B.lat, lng: B.lng });
  assert.equal(teleport.status, 200);
  assert.ok(teleport.json.traveledMeters >= teleport.json.totalMeters - 2);

  const loop = await api('POST', '/gps/loop', { loop: true });
  assert.equal(loop.json.loop, true);

  const speed = await api('POST', '/gps/speed', { kmh: 12 });
  assert.equal(speed.status, 200);
  assert.equal(speed.json.speedKmh, 12);

  const bad = await api('POST', '/gps/speed', { kmh: 'rapide' });
  assert.equal(bad.status, 400);
  gps.purge();
});

test('POST /gps/clear : vide trajet, trace et journal', async () => {
  gps.purge();
  await api('POST', '/gps/route', { points: [A, B] });
  const cleared = await api('POST', '/gps/clear', {});
  assert.equal(cleared.status, 200);
  assert.equal(cleared.json.route.length, 0);
  assert.equal(cleared.json.events.length, 0);
});

test('POST /purge : purge aussi le GPS virtuel', async () => {
  gps.purge();
  await api('POST', '/gps/route', { points: [A, B] });
  store.addGeofencingZone({ name: 'Z', type: 'safe', lat: A.lat, lng: A.lng, radiusMeters: 50, simulated: true });
  const purged = await api('POST', '/purge', {});
  assert.equal(purged.status, 200);
  const state = gps.getState();
  assert.equal(state.route.length, 0);
  assert.equal(state.position, null);
});
