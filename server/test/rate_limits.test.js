// server/test/rate_limits.test.js
//
// Limiteurs de débit (middleware/rateLimits.js) :
//   - le quota « par identité » (`userKeyGenerator`) reste équitable derrière
//     un NAT : chaque `userId` dispose de son propre budget ;
//   - le plafond « par IP » est une borne absolue : faire tourner un
//     identifiant neuf à chaque requête ne le contourne pas (c'était le
//     contournement possible avant ce correctif).
//
// Lancement : node --test server/test/rate_limits.test.js

const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const express = require('express');

const {
  userKeyGenerator,
  ipKey,
  createIpCeilingLimiter,
  reportLimiter,
  reportIpCeiling,
} = require('../src/middleware/rateLimits');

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

/// GET sur [url] avec un identifiant d'utilisateur optionnel.
async function get(url, userId) {
  const headers = userId ? { 'x-user-id': userId } : {};
  const res = await fetch(url, { headers });
  let body = null;
  try {
    body = await res.json();
  } catch (_) {
    body = null;
  }
  return { status: res.status, body };
}

// ── Clés ──────────────────────────────────────────────────────────────────

test('userKeyGenerator : identifiant depuis le corps, les en-têtes, sinon IP', () => {
  assert.equal(userKeyGenerator({ body: { userId: ' u1 ' }, headers: {}, ip: '1.2.3.4' }), 'u:u1');
  assert.equal(userKeyGenerator({ body: { peerId: 'p1' }, headers: {}, ip: '1.2.3.4' }), 'u:p1');
  assert.equal(userKeyGenerator({ body: {}, headers: { 'x-user-id': 'u2' }, ip: '1.2.3.4' }), 'u:u2');
  assert.equal(userKeyGenerator({ body: {}, headers: { 'x-peer-id': 'p2' }, ip: '1.2.3.4' }), 'u:p2');
  // Aucun identifiant → repli sur l'IP normalisée.
  assert.equal(userKeyGenerator({ body: {}, headers: {}, ip: '1.2.3.4' }), 'ip:1.2.3.4');
  // Identifiant vide/espaces → repli IP.
  assert.equal(userKeyGenerator({ body: {}, headers: { 'x-user-id': '   ' }, ip: '1.2.3.4' }), 'ip:1.2.3.4');
});

test('ipKey : préfixe `ip:` et normalise IPv6', () => {
  assert.equal(ipKey({ ip: '203.0.113.7' }), 'ip:203.0.113.7');
  const v6 = ipKey({ ip: '2001:db8:0:0:0:0:0:1' });
  assert.ok(v6.startsWith('ip:'), 'doit rester préfixé par ip:');
  assert.ok(!v6.includes('2001:db8:0:0:0:0:0:1'), 'IPv6 doit être normalisée par ipKeyGenerator');
});

// ── Quota par identité (équité derrière un NAT) ───────────────────────────

test('reportLimiters : le quota par identité reste personnel (3 / 5 min)', async () => {
  const app = express();
  app.get('/report', reportIpCeiling, reportLimiter, (req, res) => res.json({ ok: true }));

  await withServer(app, async (base) => {
    // alice : 3 requêtes autorisées, la 4e est refusée.
    for (let i = 0; i < 3; i += 1) {
      const r = await get(`${base}/report`, 'alice');
      assert.equal(r.status, 200, `requête ${i + 1} d'alice doit passer`);
    }
    const refused = await get(`${base}/report`, 'alice');
    assert.equal(refused.status, 429);
    assert.match(refused.body.error, /Trop de signalements/);

    // bob, même IP : son budget est intact (aucune punition collective).
    const bob = await get(`${base}/report`, 'bob');
    assert.equal(bob.status, 200, 'un autre citoyen derrière la même IP ne doit pas être pénalisé');
  });
});

// ── Plafond par IP (borne absolue) ────────────────────────────────────────

test('createIpCeilingLimiter : renvoie un middleware', () => {
  const mw = createIpCeilingLimiter({
    windowMs: 60_000,
    limit: 1,
    message: 'test',
  });
  assert.equal(typeof mw, 'function');
});

test('plafond IP : changer d’identifiant à chaque requête ne contourne plus la limite', async () => {
  const app = express();
  // Plafond volontairement bas : 3 requêtes / minute, toutes identités confondues.
  const ceiling = createIpCeilingLimiter({
    windowMs: 60_000,
    limit: 3,
    message: 'Trop de requêtes depuis ce réseau.',
    code: 'IP_RATE_LIMITED',
  });
  app.get('/probe', ceiling, (req, res) => res.json({ ok: true }));

  await withServer(app, async (base) => {
    for (let i = 1; i <= 3; i += 1) {
      // Un identifiant NEUF à chaque requête : c'est précisément l'attaque
      // que le quota par identité seul ne bloquait pas.
      const r = await get(`${base}/probe`, `rotating-${i}`);
      assert.equal(r.status, 200, `requête ${i} doit passer sous le plafond`);
    }
    const refused = await get(`${base}/probe`, 'rotating-4');
    assert.equal(refused.status, 429, 'le plafond par IP doit bloquer la 4e requête');
    assert.equal(refused.body.code, 'IP_RATE_LIMITED');
  });
});

