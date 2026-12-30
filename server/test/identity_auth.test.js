// server/test/identity_auth.test.js
//
// Identité citoyenne auto-certifiée + protection des routes street-medic :
//   - enregistrement de la clé publique Ed25519 d'un `userId` éphémère ;
//   - délivrance d'un jeton d'identité (HMAC, courte durée) contre une
//     signature Ed25519 fraîche ;
//   - `requireIdentity` : 401 sans jeton valide, `req.identity` sinon ;
//   - `/api/streetmedic/*` : 401 sans jeton, 403 si le `userId` du corps ne
//     correspond pas à l'identité du jeton.
//
// Le fichier d'identités est redirigé vers un fichier temporaire : les tests
// n'écrivent JAMAIS dans `server/data/identities.json`.
//
// Lancement : node --test server/test/identity_auth.test.js

const os = require('node:os');
const path = require('node:path');
const fs = require('node:fs');

// ⚠️ AVANT le require du service (le chemin est lu au chargement du module).
const TMP_IDENTITIES = path.join(os.tmpdir(), `streetphare-identities-test-${process.pid}.json`);
process.env.IDENTITIES_FILE = TMP_IDENTITIES;

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const http = require('node:http');

const express = require('express');

const identityService = require('../src/auth/identityService');
const { requireIdentity } = require('../src/middleware/identity');
const identityRoutes = require('../src/routes/identity');
const streetmedicRoutes = require('../src/routes/streetmedic');

test.after(() => {
  try { fs.unlinkSync(TMP_IDENTITIES); } catch (_) { /* déjà absent */ }
});

/// Paire de clés Ed25519 de test + signature du message de demande de jeton.
function makeKeyPair() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
  const publicKeyB64 = publicKey.export({ format: 'jwk' }).x;
  const sign = (userId, ts) => crypto
    .sign(null, Buffer.from(`streetphare-identity:${userId}:${ts}`, 'utf8'), privateKey)
    .toString('base64url');
  return { publicKeyB64, sign };
}

let seq = 0;
function freshUserId() {
  seq += 1;
  return `idtest_${process.pid}_${seq}`;
}

/// Lance [app] sur un port éphémère, exécute [fn(baseUrl)] puis ferme.
async function withServer(app, fn) {
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  try {
    return await fn(`http://127.0.0.1:${port}`);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

// ── Enregistrement de la clé publique ────────────────────────────────────

test('register : refuse un userId ou une clé publique mal formés', () => {
  const { publicKeyB64 } = makeKeyPair();
  assert.equal(identityService.register('court', publicKeyB64).status, 400);
  assert.equal(identityService.register('a'.repeat(70), publicKeyB64).status, 400);
  assert.equal(identityService.register('id_test_valide_1', 'trop-court').status, 400);
  assert.equal(identityService.register('id_test_valide_1', `${publicKeyB64}xx`).status, 400);
});

test('register : crée l’identité, est idempotent, puis refuse une autre clé', () => {
  const userId = freshUserId();
  const { publicKeyB64 } = makeKeyPair();
  const other = makeKeyPair();

  const first = identityService.register(userId, publicKeyB64);
  assert.equal(first.status, 201);
  assert.equal(first.created, true);

  // Même clé → 200 (idempotent).
  const again = identityService.register(userId, publicKeyB64);
  assert.equal(again.status, 200);
  assert.equal(again.created, false);

  // Autre clé pour le même userId → 409 (tentative d'usurpation).
  const conflict = identityService.register(userId, other.publicKeyB64);
  assert.equal(conflict.status, 409);
  assert.equal(conflict.ok, false);
});

// ── Délivrance du jeton d'identité ───────────────────────────────────────

test('issueToken : identité inconnue → 404', () => {
  const { sign } = makeKeyPair();
  const userId = freshUserId();
  const ts = Date.now();
  assert.equal(identityService.issueToken({ userId, ts, signature: sign(userId, ts) }).status, 404);
});

test('issueToken : horodatage hors fenêtre → 401, signature invalide → 401', () => {
  const userId = freshUserId();
  const { publicKeyB64, sign } = makeKeyPair();
  identityService.register(userId, publicKeyB64);

  const stale = Date.now() - 10 * 60 * 1000; // au-delà des ±5 min
  assert.equal(identityService.issueToken({ userId, ts: stale, signature: sign(userId, stale) }).status, 401);

  const ts = Date.now();
  assert.equal(identityService.issueToken({ userId, ts, signature: sign('autre_user', ts) }).status, 401);
  assert.equal(identityService.issueToken({ userId, ts, signature: 'AAAA' }).status, 401);
});

test('issueToken : signature valide → jeton vérifiable portant le userId', () => {
  const userId = freshUserId();
  const { publicKeyB64, sign } = makeKeyPair();
  identityService.register(userId, publicKeyB64);

  const ts = Date.now();
  const res = identityService.issueToken({ userId, ts, signature: sign(userId, ts) });
  assert.equal(res.ok, true);
  assert.equal(res.status, 200);
  assert.ok(res.token.includes('.'));
  assert.ok(Date.parse(res.expiresAt) > Date.now());

  const payload = identityService.verifyToken(res.token);
  assert.equal(payload.sub, userId);
});

// ── Vérification du jeton ────────────────────────────────────────────────

test('verifyToken : rejette un jeton altéré ou mal formé', () => {
  assert.equal(identityService.verifyToken('nimporte-quoi'), null);
  assert.equal(identityService.verifyToken('a.b.c'), null);
  assert.equal(identityService.verifyToken(''), null);
  assert.equal(identityService.verifyToken(undefined), null);

  const userId = freshUserId();
  const { publicKeyB64, sign } = makeKeyPair();
  identityService.register(userId, publicKeyB64);
  const ts = Date.now();
  const { token } = identityService.issueToken({ userId, ts, signature: sign(userId, ts) });

  // Payload modifié → signature HMAC invalide.
  const mac = token.split('.')[1];
  const forgedPayload = Buffer.from(JSON.stringify({
    sub: 'autre_utilisateur', iat: Date.now(), exp: Date.now() + 60000,
  })).toString('base64url');
  assert.equal(identityService.verifyToken(`${forgedPayload}.${mac}`), null);
  assert.equal(identityService.verifyToken(`${token.slice(0, -2)}xx`), null);
});

test('verifyToken : rejette un jeton expiré', () => {
  const userId = freshUserId();
  const { publicKeyB64, sign } = makeKeyPair();
  identityService.register(userId, publicKeyB64);
  const ts = Date.now();
  const { token } = identityService.issueToken({ userId, ts, signature: sign(userId, ts) });

  const realNow = Date.now;
  try {
    Date.now = () => realNow() + 10 * 60 * 60 * 1000; // +10 h
    assert.equal(identityService.verifyToken(token), null);
  } finally {
    Date.now = realNow;
  }
  // Toujours valide avec l'horloge réelle.
  assert.equal(identityService.verifyToken(token).sub, userId);
});

// ── Middleware requireIdentity ───────────────────────────────────────────

test('requireIdentity : 401 sans en-tête ou avec un jeton invalide', async () => {
  const run = (headers) => new Promise((resolve) => {
    const res = {
      statusCode: null,
      status(code) { this.statusCode = code; return this; },
      json(payload) { resolve({ statusCode: this.statusCode, payload, nextCalled: false }); return this; },
    };
    requireIdentity({ headers }, res, () => resolve({ nextCalled: true }));
  });

  const none = await run({});
  assert.equal(none.statusCode, 401);
  assert.equal(none.nextCalled, false);

  assert.equal((await run({ authorization: 'Bearer pas-un-jeton' })).statusCode, 401);
  assert.equal((await run({ authorization: 'Basic abc' })).statusCode, 401);
});

test('requireIdentity : attache req.identity avec un jeton valide', async () => {
  const userId = freshUserId();
  const { publicKeyB64, sign } = makeKeyPair();
  identityService.register(userId, publicKeyB64);
  const ts = Date.now();
  const { token } = identityService.issueToken({ userId, ts, signature: sign(userId, ts) });

  const req = { headers: { authorization: `Bearer ${token}` } };
  const outcome = await new Promise((resolve) => {
    requireIdentity(req, {}, () => resolve({ nextCalled: true }));
  });
  assert.equal(outcome.nextCalled, true);
  assert.equal(req.identity.userId, userId);
  assert.ok(req.identity.expiresAt > Date.now());
});

// ── Intégration HTTP : register → token → routes street-medic ────────────

/// Enregistre l'identité puis obtient un jeton via les routes HTTP.
async function registerAndGetToken(base, userId, publicKeyB64, sign) {
  const reg = await fetch(`${base}/api/identity/register`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ userId, publicKey: publicKeyB64 }),
  });
  assert.equal(reg.status, 201, 'enregistrement attendu en 201');

  const ts = Date.now();
  const tok = await fetch(`${base}/api/identity/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ userId, ts, signature: sign(userId, ts) }),
  });
  assert.equal(tok.status, 200, 'jeton attendu en 200');
  const data = await tok.json();
  assert.ok(data.token);
  return data.token;
}

test('HTTP : register → token → /api/streetmedic/active authentifié, 401 sans jeton', async () => {
  const userId = freshUserId();
  const { publicKeyB64, sign } = makeKeyPair();

  const app = express();
  app.use(express.json());
  app.use('/api/identity', identityRoutes);
  app.use('/api/streetmedic', streetmedicRoutes);

  await withServer(app, async (base) => {
    // Sans jeton : refusé.
    assert.equal((await fetch(`${base}/api/streetmedic/active`)).status, 401);

    const token = await registerAndGetToken(base, userId, publicKeyB64, sign);

    const auth = await fetch(`${base}/api/streetmedic/active`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    assert.equal(auth.status, 200);
    const body = await auth.json();
    assert.ok(Array.isArray(body.streetmedics));
    // Aucune donnée de contact ne doit sortir dans la liste des actifs.
    for (const sm of body.streetmedics) {
      assert.equal(sm.contactMessage, undefined);
      assert.equal(sm.contactCipher, undefined);
    }
  });
});

test('HTTP : un userId étranger dans le corps ou la query est refusé (403)', async () => {
  const userId = freshUserId();
  const autre = freshUserId();
  const { publicKeyB64, sign } = makeKeyPair();

  const app = express();
  app.use(express.json());
  app.use('/api/identity', identityRoutes);
  app.use('/api/streetmedic', streetmedicRoutes);

  await withServer(app, async (base) => {
    const token = await registerAndGetToken(base, userId, publicKeyB64, sign);
    const headers = { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` };

    // Corps : tentative d'agir au nom d'un autre.
    const viaBody = await fetch(`${base}/api/streetmedic/request`, {
      method: 'POST',
      headers,
      body: JSON.stringify({ userId: autre }),
    });
    assert.equal(viaBody.status, 403);

    // Query : idem sur /me.
    const viaQuery = await fetch(`${base}/api/streetmedic/me?userId=${autre}`, { headers });
    assert.equal(viaQuery.status, 403);

    // Sans userId dans la requête : l'identité du jeton est utilisée.
    const own = await fetch(`${base}/api/streetmedic/me`, { headers });
    assert.equal(own.status, 200);
    assert.equal((await own.json()).streetmedic, null);
  });
});
