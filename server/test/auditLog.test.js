// server/test/auditLog.test.js
//
// Tests du journal d'audit des actions d'administration :
//   - normalisation des routes, libellés, expurgation des données sensibles ;
//   - store : ajout, filtres, plafond, persistance, synchro ;
//   - bout en bout HTTP : middleware monté sur un vrai routeur Express,
//     accès à `GET /api/admin/audit-log` réservé au superadmin.

process.env.NODE_ENV = 'test';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

// Isole la persistance dans un fichier temporaire AVANT de charger le store.
const TMP_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'sp-audit-'));
const STORE_PATH = path.join(TMP_DIR, 'store.json');
process.env.STORE_PATH = STORE_PATH;

const store = require('../src/store');
const audit = require('../src/services/auditLog');

function reset() {
  store.auditLog.length = 0;
}

// ── Unités ───────────────────────────────────────────────────────────────

test('normalizeRoute : regroupe les identifiants variables', () => {
  assert.equal(
    audit.normalizeRoute('/api/admin/reports/3f2b8c1e-9a7d-4b6e-8c1f-2d3e4f5a6b7c/validate'),
    '/api/admin/reports/:id/validate',
  );
  assert.equal(audit.normalizeRoute('/api/admin/chat/12345'), '/api/admin/chat/:n');
  assert.equal(audit.normalizeRoute('/api/admin/events/SP2026ABCD'), '/api/admin/events/:code');
  assert.equal(audit.normalizeRoute('/api/admin/config'), '/api/admin/config');
});

test('labelFor : libellés lisibles + repli sur « METHODE route »', () => {
  assert.equal(
    audit.labelFor('POST', '/api/admin/reports/:id/validate'),
    'Validation d\'un signalement',
  );
  assert.equal(audit.labelFor('DELETE', '/api/bug-reports/:id'), 'Suppression d\'un rapport de bug');
  assert.equal(audit.labelFor('PUT', '/api/admin/config'), 'Modification de la configuration (dont kill switch)');
  assert.equal(audit.labelFor('POST', '/api/admin/inconnu'), 'POST /api/admin/inconnu');
});

test('sanitizeBody : expurge mots de passe, jetons et clés', () => {
  const json = audit.sanitizeBody({
    username: 'deolin',
    password: 'SuperSecret123!',
    nested: { token: 'eyJhbGciOi...', apiKey: 'abc', ok: 1 },
  });
  assert.ok(json.includes('"username":"deolin"'));
  assert.ok(json.includes('"password":"***"'));
  assert.ok(json.includes('"token":"***"'));
  assert.ok(json.includes('"apiKey":"***"'));
  assert.ok(!json.includes('SuperSecret123!'));
  assert.ok(!json.includes('eyJhbGciOi'));
});

test('sanitizeBody : tronque les corps volumineux et ignore les corps vides', () => {
  assert.equal(audit.sanitizeBody(null), null);
  assert.equal(audit.sanitizeBody({}), null);
  const many = Object.fromEntries(
    Array.from({ length: 200 }, (_, i) => [`champ${i}`, 'v'.repeat(50)]),
  );
  const big = audit.sanitizeBody(many);
  assert.equal(big.length, 1201, `longueur=${big.length}`);
  assert.ok(big.endsWith('…'));
  // Une longue valeur unitaire est bornée avant sérialisation.
  const long = audit.sanitizeBody({ data: 'x'.repeat(5000) });
  assert.ok(long.length < 400, `longueur=${long.length}`);
});

// ── Store ────────────────────────────────────────────────────────────────

test('addAuditEntry / getAuditLog : filtres acteur, rôle, méthode, texte', () => {
  reset();
  store.addAuditEntry({
    actor: { username: 'deolin', role: 'superadmin' }, method: 'PUT',
    path: '/api/admin/config', route: '/api/admin/config',
    action: 'Modification de la configuration (dont kill switch)', status: 200,
  });
  store.addAuditEntry({
    actor: { username: 'mod1', role: 'moderator' }, method: 'DELETE',
    path: '/api/admin/chat/42', route: '/api/admin/chat/:n',
    action: 'Suppression d\'un message du tchat', status: 200,
  });
  store.addAuditEntry({
    actor: { username: 'mod1', role: 'moderator' }, method: 'POST',
    path: '/api/admin/reports/abc/validate', route: '/api/admin/reports/:id/validate',
    action: 'Validation d\'un signalement', status: 403,
  });

  const all = store.getAuditLog();
  assert.equal(all.total, 3);
  // Le plus récent en premier.
  assert.equal(all.items[0].action, 'Validation d\'un signalement');
  assert.ok(all.items[0].id && all.items[0].at);

  assert.equal(store.getAuditLog({ actor: 'deolin' }).total, 1);
  assert.equal(store.getAuditLog({ role: 'moderator' }).total, 2);
  assert.equal(store.getAuditLog({ method: 'delete' }).total, 1);
  assert.equal(store.getAuditLog({ status: 403 }).total, 1);
  assert.equal(store.getAuditLog({ q: 'configuration' }).total, 1);
  assert.equal(store.getAuditLog({ limit: 2, offset: 1 }).items.length, 2);
  // Période future → aucun résultat.
  assert.equal(store.getAuditLog({ since: '2999-01-01T00:00:00Z' }).total, 0);
});

test('addAuditEntry : plafond du journal (2000 entrées max)', () => {
  reset();
  for (let i = 0; i < 2005; i++) {
    store.addAuditEntry({
      actor: { username: 'u', role: 'admin' }, method: 'POST',
      route: '/api/admin/x', action: `Action ${i}`, status: 200,
    });
  }
  assert.equal(store.countAuditEntries(), 2000);
  assert.equal(store.getAuditLog({ q: 'Action 0' }).total, 0, 'les plus anciennes sont évincées');
  assert.equal(store.getAuditLog({ q: 'Action 2004' }).total, 1);
});

test('persistance : le journal d\'audit survit à un redémarrage', () => {
  reset();
  const saved = store.addAuditEntry({
    actor: { username: 'deolin', role: 'superadmin' }, method: 'DELETE',
    path: '/api/admin/geofencing/zone1', route: '/api/admin/geofencing/:id',
    action: 'Suppression d\'une zone de géorepérage', status: 200, details: '{"force":true}',
  });
  store.saveSync();

  const onDisk = JSON.parse(fs.readFileSync(STORE_PATH, 'utf-8'));
  assert.ok(Array.isArray(onDisk.auditLog));
  assert.ok(onDisk.auditLog.some(e => e.id === saved.id));

  // Simule un redémarrage.
  const storePath = require.resolve('../src/store');
  delete require.cache[storePath];
  const restarted = require('../src/store');
  const found = restarted.getAuditLog({ actor: 'deolin' }).items.find(e => e.id === saved.id);
  assert.ok(found, 'entrée rechargée depuis le disque');
  assert.equal(found.action, 'Suppression d\'une zone de géorepérage');
  assert.equal(found.details, '{"force":true}');

  delete require.cache[storePath];
  require('../src/store');
});

test('synchro Primary ↔ Backup : fusion idempotente du journal', () => {
  reset();
  const entry = store.addAuditEntry({
    actor: { username: 'deolin', role: 'superadmin' }, method: 'POST',
    route: '/api/admin/scouts', action: 'Création d\'un éclaireur', status: 201,
  });
  const dump = store.exportAll();
  assert.ok(Array.isArray(dump.auditLog));
  assert.equal(dump.auditLog.length, 1);

  store.auditLog.length = 0;
  store.importAll({ alerts: [], events: [], tombstones: [], auditLog: dump.auditLog });
  assert.equal(store.countAuditEntries(), 1);
  store.importAll({ alerts: [], events: [], tombstones: [], auditLog: dump.auditLog });
  assert.equal(store.countAuditEntries(), 1, 'aucun doublon');
  assert.equal(store.auditLog[0].id, entry.id);
});

// ── Bout en bout HTTP (middleware + routeurs réels) ─────────────────────

const express = require('express');
const jwt = require('jsonwebtoken');

const config = require('../src/config');
const apiRouter = require('../src/routes/api');
const adminRouter = require('../src/routes/admin');

const SUPER_TOKEN = jwt.sign(
  { role: 'superadmin', username: 'deolin' }, config.jwtSecret,
  { algorithm: 'HS256', expiresIn: '1h' },
);
const ADMIN_TOKEN = jwt.sign(
  { role: 'admin', username: 'admin2', permissions: [] }, config.jwtSecret,
  { algorithm: 'HS256', expiresIn: '1h' },
);

let server;
let baseUrl;

test.before(() => new Promise((resolve) => {
  const app = express();
  app.use(express.json({ limit: '1mb' }));
  app.use(audit.auditMiddleware());
  app.use('/api', apiRouter);
  app.use('/api/admin', adminRouter);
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

function lastEntry() {
  return store.auditLog[store.auditLog.length - 1];
}

test('une modification admin est journalisée (acteur, rôle, action, statut)', async () => {
  reset();
  const r = await call('POST', '/api/admin/geofencing', {
    token: ADMIN_TOKEN,
    body: { name: 'Zone audit', type: 'safe', lat: 50.4762, lng: 4.5422, radiusMeters: 80 },
  });
  assert.equal(r.status, 201);
  const e = lastEntry();
  assert.equal(e.actor.username, 'admin2');
  assert.equal(e.actor.role, 'admin');
  assert.equal(e.method, 'POST');
  assert.equal(e.route, '/api/admin/geofencing');
  assert.equal(e.action, 'Ajout d\'une zone de géorepérage');
  assert.equal(e.status, 201);
  assert.equal(e.outcome, 'success');
  assert.ok(e.details.includes('Zone audit'));
  // Nettoyage.
  if (r.json.zone && r.json.zone.id) {
    store.removeGeofencingZone(r.json.zone.id);
  }
});

test('un échec (4xx) est journalisé comme tel', async () => {
  reset();
  const r = await call('POST', '/api/admin/reports/11111111-2222-3333-4444-555555555555/validate', { token: ADMIN_TOKEN });
  assert.ok(r.status >= 400 && r.status < 500, `statut=${r.status}`);
  const e = lastEntry();
  assert.equal(e.route, '/api/admin/reports/:id/validate');
  assert.equal(e.outcome, 'failure');
  assert.equal(e.status, r.status);
  assert.equal(e.actor.username, 'admin2');
});

test('les lectures (GET) ne sont pas journalisées', async () => {
  reset();
  await call('GET', '/api/admin/reports', { token: ADMIN_TOKEN });
  await call('GET', '/api/admin/config', { token: SUPER_TOKEN });
  assert.equal(store.countAuditEntries(), 0);
});

test('connexion en échec : tracée avec mot de passe expurgé', async () => {
  reset();
  const r = await call('POST', '/api/auth/login', {
    body: { username: 'deolin', password: 'WrongPassword!' },
  });
  assert.ok(r.status >= 400);
  const e = lastEntry();
  assert.equal(e.action, 'Connexion administrateur');
  assert.equal(e.actor.username, 'deolin');
  assert.equal(e.outcome, 'failure');
  assert.ok(e.details.includes('"password":"***"'));
  assert.ok(!e.details.includes('WrongPassword!'));
});

test('connexion réussie : le rôle renvoyé par la route est capté', async () => {
  reset();
  const app = express();
  app.use(express.json());
  app.use(audit.auditMiddleware({ prefixes: ['/fake'] }));
  app.post('/fake/login', (req, res) => res.json({ success: true, role: 'superadmin' }));
  const srv = await new Promise((resolve) => {
    const s = app.listen(0, '127.0.0.1', () => resolve(s));
  });
  try {
    await fetch(`http://127.0.0.1:${srv.address().port}/fake/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ username: 'root', password: 'TopSecret!' }),
    });
    const e = lastEntry();
    assert.equal(e.actor.username, 'root');
    assert.equal(e.actor.role, 'superadmin');
    assert.equal(e.outcome, 'success');
    assert.ok(!e.details.includes('TopSecret!'));
  } finally {
    await new Promise((resolve) => srv.close(resolve));
  }
});

test('GET /api/admin/audit-log : réservé au superadmin (401 / 403 / 200)', async () => {
  reset();
  await call('POST', '/api/admin/geofencing', {
    token: ADMIN_TOKEN,
    body: { name: 'Zone audit 2', type: 'custom', lat: 50.4762, lng: 4.5422, radiusMeters: 60 },
  });

  const anon = await call('GET', '/api/admin/audit-log');
  assert.equal(anon.status, 401, 'sans token → 401');

  const asAdmin = await call('GET', '/api/admin/audit-log', { token: ADMIN_TOKEN });
  assert.equal(asAdmin.status, 403, 'admin global → 403 (superadmin requis)');

  const asSuper = await call('GET', '/api/admin/audit-log?limit=10', { token: SUPER_TOKEN });
  assert.equal(asSuper.status, 200);
  assert.ok(asSuper.json.total >= 1);
  assert.equal(asSuper.json.items[0].action, 'Ajout d\'une zone de géorepérage');

  const filtered = await call('GET', '/api/admin/audit-log?q=geofencing', { token: SUPER_TOKEN });
  assert.equal(filtered.status, 200);
  assert.ok(filtered.json.items.every(e => e.route.includes('geofencing')));
});
