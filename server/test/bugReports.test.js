// server/test/bugReports.test.js
//
// Tests des rapports de bug : persistance disque (survie à un redémarrage),
// suppression unitaire / globale, fusion lors de la synchro Primary ↔ Backup,
// et routes HTTP (POST public, GET/DELETE réservés aux admins).

process.env.NODE_ENV = 'test';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

// Isole la persistance dans un fichier temporaire AVANT de charger le store.
const TMP_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'sp-bugs-'));
const STORE_PATH = path.join(TMP_DIR, 'store.json');
process.env.STORE_PATH = STORE_PATH;

const store = require('../src/store');

function reset() {
  store.clearBugReports();
}

test('addBugReport / getBugReports / getBugReportById', () => {
  reset();
  const r1 = store.addBugReport({ message: 'premier', title: 'T1', platform: 'android' });
  const r2 = store.addBugReport({ message: 'second', type: 'crash', appVersion: '0.6.1-alpha' });
  assert.ok(r1.id && r2.id && r1.id !== r2.id);
  assert.ok(r1.receivedAt);

  const page = store.getBugReports({ limit: 10, offset: 0 });
  assert.equal(page.total, 2);
  assert.equal(page.items.length, 2);
  // Le plus récent en premier.
  assert.equal(page.items[0].id, r2.id);
  assert.equal(store.getBugReportById(r1.id).message, 'premier');
  assert.equal(store.countBugReports(), 2);
});

test('removeBugReport : suppression unitaire', () => {
  reset();
  const r1 = store.addBugReport({ message: 'à garder' });
  const r2 = store.addBugReport({ message: 'à supprimer' });

  assert.equal(store.removeBugReport(r2.id), true);
  assert.equal(store.removeBugReport(r2.id), false, 'déjà supprimé → false');
  assert.equal(store.countBugReports(), 1);
  assert.equal(store.getBugReportById(r2.id), null);
  assert.ok(store.getBugReportById(r1.id));
});

test('clearBugReports : purge globale', () => {
  reset();
  store.addBugReport({ message: 'a' });
  store.addBugReport({ message: 'b' });
  assert.equal(store.clearBugReports(), 2);
  assert.equal(store.clearBugReports(), 0, 'déjà vide → 0');
  assert.equal(store.countBugReports(), 0);
});

test('persistance : les rapports survivent à un redémarrage du serveur', () => {
  reset();
  const saved = store.addBugReport({
    message: 'survit au redémarrage', title: 'R', platform: 'windows', appVersion: '0.6.1-alpha',
  });
  store.saveSync(); // écriture immédiate sur disque

  // Le fichier de persistance contient bien les rapports.
  const onDisk = JSON.parse(fs.readFileSync(STORE_PATH, 'utf-8'));
  assert.equal(Array.isArray(onDisk.bugReports), true);
  assert.equal(onDisk.bugReports.length, 1);
  assert.equal(onDisk.bugReports[0].id, saved.id);

  // Simule un redémarrage : nouvelle instance de Store relisant le fichier.
  const storePath = require.resolve('../src/store');
  delete require.cache[storePath];
  const restarted = require('../src/store');

  assert.equal(restarted.countBugReports(), 1, 'le rapport doit être rechargé depuis le disque');
  const reloaded = restarted.getBugReportById(saved.id);
  assert.ok(reloaded);
  assert.equal(reloaded.message, 'survit au redémarrage');
  assert.equal(reloaded.platform, 'windows');

  // Nettoie le cache pour les tests suivants (même singleton que `store`).
  delete require.cache[storePath];
  require('../src/store');
});

test('synchro Primary ↔ Backup : exportAll / importAll fusionnent les rapports', () => {
  reset();
  const r1 = store.addBugReport({ message: 'local' });
  const dump = store.exportAll();
  assert.equal(Array.isArray(dump.bugReports), true);
  assert.equal(dump.bugReports.length, 1);

  // Purge locale puis import du dump (comme un Backup qui reçoit tout).
  store.clearBugReports();
  store.importAll({ alerts: [], events: [], tombstones: [], bugReports: dump.bugReports });
  assert.equal(store.countBugReports(), 1);
  assert.ok(store.getBugReportById(r1.id));

  // Import idempotent : aucun doublon.
  store.importAll({ alerts: [], events: [], tombstones: [], bugReports: dump.bugReports });
  assert.equal(store.countBugReports(), 1);
});

test('exportAll / importAll : un rapport local n\'est pas écrasé par le partenaire', () => {
  reset();
  const local = store.addBugReport({ message: 'local' });
  const remote = { id: 'remote-1', message: 'distant', receivedAt: new Date().toISOString() };

  store.importAll({ alerts: [], events: [], tombstones: [], bugReports: [remote] });
  assert.equal(store.countBugReports(), 2);
  assert.ok(store.getBugReportById(local.id));
  assert.ok(store.getBugReportById('remote-1'));
});

// ── Routes HTTP (montage réel du routeur /api) ──────────────────────────
const express = require('express');
const jwt = require('jsonwebtoken');

const config = require('../src/config');
const apiRouter = require('../src/routes/api');

const TOKEN = jwt.sign({ role: 'admin', username: 'test' }, config.jwtSecret, {
  algorithm: 'HS256',
  expiresIn: '1h',
});

let server;
let baseUrl;

test.before(() => new Promise((resolve) => {
  const app = express();
  app.use(express.json({ limit: '1mb' }));
  app.use('/api', apiRouter);
  server = app.listen(0, '127.0.0.1', () => {
    baseUrl = `http://127.0.0.1:${server.address().port}`;
    resolve();
  });
}));

test.after(() => new Promise((resolve) => { server.close(resolve); }));

async function call(method, url, { token, body } = {}) {
  const res = await fetch(`${baseUrl}${url}`, {
    method,
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const json = await res.json().catch(() => ({}));
  return { status: res.status, json };
}

test('POST /api/bug-report : enregistre le rapport (public)', async () => {
  reset();
  const r = await call('POST', '/api/bug-report', {
    body: { message: 'crash au démarrage', title: 'Crash', category: 'crash', app_version: '0.6.1-alpha', platform: 'android' },
  });
  assert.equal(r.status, 201);
  assert.ok(r.json.id);
  assert.equal(store.countBugReports(), 1);
  const stored = store.getBugReportById(r.json.id);
  assert.equal(stored.message, 'crash au démarrage');
  assert.equal(stored.type, 'crash');
  assert.equal(stored.appVersion, '0.6.1-alpha');
});

test('POST /api/bug-report : 400 sans message', async () => {
  const r = await call('POST', '/api/bug-report', { body: { title: 'sans message' } });
  assert.equal(r.status, 400);
});

test('GET /api/bug-reports : liste réservée aux admins', async () => {
  reset();
  const created = await call('POST', '/api/bug-report', { body: { message: 'un' } });
  await call('POST', '/api/bug-report', { body: { message: 'deux' } });

  const anon = await call('GET', '/api/bug-reports');
  assert.equal(anon.status, 401, 'sans token → 401');

  const list = await call('GET', '/api/bug-reports?limit=10', { token: TOKEN });
  assert.equal(list.status, 200);
  assert.equal(list.json.total, 2);
  assert.equal(list.json.items.length, 2);

  const detail = await call('GET', `/api/bug-reports/${created.json.id}`, { token: TOKEN });
  assert.equal(detail.status, 200);
  assert.equal(detail.json.message, 'un');
});

test('DELETE /api/bug-reports/:id : suppression unitaire (admin) + 404', async () => {
  reset();
  const a = await call('POST', '/api/bug-report', { body: { message: 'A' } });
  const b = await call('POST', '/api/bug-report', { body: { message: 'B' } });

  const anon = await call('DELETE', `/api/bug-reports/${b.json.id}`);
  assert.equal(anon.status, 401, 'sans token → 401');

  const del = await call('DELETE', `/api/bug-reports/${b.json.id}`, { token: TOKEN });
  assert.equal(del.status, 200);
  assert.equal(del.json.deleted, b.json.id);
  assert.equal(del.json.total, 1);
  assert.equal(store.getBugReportById(b.json.id), null);
  assert.ok(store.getBugReportById(a.json.id));

  // Deuxième suppression → 404.
  const again = await call('DELETE', `/api/bug-reports/${b.json.id}`, { token: TOKEN });
  assert.equal(again.status, 404);
});

test('DELETE /api/bug-reports : purge globale avec confirmation obligatoire', async () => {
  reset();
  await call('POST', '/api/bug-report', { body: { message: 'A' } });
  await call('POST', '/api/bug-report', { body: { message: 'B' } });

  const noConfirm = await call('DELETE', '/api/bug-reports', { token: TOKEN });
  assert.equal(noConfirm.status, 400);
  assert.equal(store.countBugReports(), 2, 'aucune suppression sans confirmation');

  const purge = await call('DELETE', '/api/bug-reports?confirm=1', { token: TOKEN });
  assert.equal(purge.status, 200);
  assert.equal(purge.json.removed, 2);
  assert.equal(store.countBugReports(), 0);
});
