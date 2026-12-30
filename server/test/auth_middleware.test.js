// server/test/auth_middleware.test.js
//
// Sécurité de l'authentification par jeton :
//   - `authenticateToken` n'accepte le JWT QUE dans l'en-tête
//     `Authorization: Bearer …` ; un jeton passé en query string (`?token=…`)
//     est refusé (il finissait en clair dans les journaux d'accès) ;
//   - le handshake WebSocket (`verifyWsToken`) continue de lire l'URL, un
//     navigateur ne pouvant pas définir d'en-tête lors d'un `upgrade` ;
//   - `redactUrl` / `installHttpLogging` masquent `?token=…` dans les logs.
//
// Lancement : node --test server/test/auth_middleware.test.js

const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const express = require('express');
const jwt = require('jsonwebtoken');
const morgan = require('morgan');

const config = require('../src/config');
const { authenticateToken, verifyWsToken } = require('../src/middleware/auth');
const { redactUrl, installHttpLogging } = require('../src/httpLogger');

/// Construit un JWT HS256 valide signé avec le secret de configuration.
function signAdminToken(overrides = {}) {
  return jwt.sign(
    { role: 'admin', username: 'admin', permissions: [], managedEventCodes: [], ...overrides },
    config.jwtSecret,
    { algorithm: 'HS256', expiresIn: '1h' },
  );
}

/// Exécute un middleware Express avec une requête factice et retourne
/// `{ res, nextCalled }` (le middleware se termine soit par `res.json`,
/// soit en appelant `next()`).
function runMiddleware(mw, req) {
  return new Promise((resolve) => {
    const res = {
      statusCode: null,
      body: null,
      status(code) {
        this.statusCode = code;
        return this;
      },
      json(payload) {
        this.body = payload;
        resolve({ res: this, nextCalled: false });
        return this;
      },
    };
    mw(req, res, () => resolve({ res, nextCalled: true }));
  });
}

/// Requête factice minimale pour `authenticateToken`.
function fakeRequest({ url = '/api/admin/reports', headers = {}, ip = '127.0.0.1' } = {}) {
  return { method: 'GET', originalUrl: url, ip, headers, query: {} };
}

// ── redactUrl ─────────────────────────────────────────────────────────────

test('redactUrl : masque la valeur du paramètre token', () => {
  assert.equal(redactUrl('/admin-ws?token=eyJhbGciOiJIUzI1NiJ9.abc.def'), '/admin-ws?token=***');
});

test('redactUrl : conserve les autres paramètres et l’ordre', () => {
  assert.equal(
    redactUrl('/api/admin/confirm-email?role=admin&token=secret123&lang=fr'),
    '/api/admin/confirm-email?role=admin&token=***&lang=fr',
  );
});

test('redactUrl : masque toutes les occurrences, quelle que soit la casse', () => {
  assert.equal(
    redactUrl('/x?Token=abc&y=1&token=def#frag'),
    '/x?Token=***&y=1&token=***#frag',
  );
});

test('redactUrl : laisse intacte une URL sans jeton', () => {
  assert.equal(redactUrl('/api/alerts?lat=50.4&lng=4.4'), '/api/alerts?lat=50.4&lng=4.4');
  assert.equal(redactUrl(''), '');
  assert.equal(redactUrl(undefined), '');
});

// ── authenticateToken ─────────────────────────────────────────────────────

test('authenticateToken : refuse un jeton passé en query string (?token=…)', async () => {
  const token = signAdminToken();
  const req = fakeRequest({ url: `/api/admin/reports?token=${token}` });
  req.query = { token };

  const { res, nextCalled } = await runMiddleware(authenticateToken, req);

  assert.equal(nextCalled, false, 'le middleware ne doit pas appeler next()');
  assert.equal(res.statusCode, 401);
  assert.equal(req.user, undefined, 'aucun utilisateur ne doit être attaché à la requête');
});

test('authenticateToken : accepte le jeton dans l’en-tête Authorization: Bearer', async () => {
  const token = signAdminToken();
  const req = fakeRequest({ headers: { authorization: `Bearer ${token}` } });

  const { nextCalled } = await runMiddleware(authenticateToken, req);

  assert.equal(nextCalled, true);
  assert.equal(req.user.role, 'admin');
  assert.equal(req.user.username, 'admin');
});

test('authenticateToken : refuse une requête sans jeton', async () => {
  const { res, nextCalled } = await runMiddleware(authenticateToken, fakeRequest());

  assert.equal(nextCalled, false);
  assert.equal(res.statusCode, 401);
});

test('authenticateToken : refuse un jeton signé avec un autre secret', async () => {
  const forged = jwt.sign({ role: 'superadmin' }, 'mauvais-secret', { algorithm: 'HS256' });
  const req = fakeRequest({ headers: { authorization: `Bearer ${forged}` } });

  const { res, nextCalled } = await runMiddleware(authenticateToken, req);

  assert.equal(nextCalled, false);
  assert.equal(res.statusCode, 403);
});

// ── verifyWsToken (handshake WebSocket — compatibilité conservée) ─────────

test('verifyWsToken : accepte toujours ?token=… (handshake navigateur)', () => {
  const token = signAdminToken();
  const decoded = verifyWsToken(`/admin-ws?token=${encodeURIComponent(token)}`);
  assert.equal(decoded.role, 'admin');
});

test('verifyWsToken : refuse une URL sans jeton', () => {
  assert.throws(() => verifyWsToken('/admin-ws'), /Token d'authentification requis/);
});

// ── installHttpLogging ────────────────────────────────────────────────────

test('installHttpLogging : la ligne de log maison masque le jeton', (t) => {
  const middlewares = [];
  installHttpLogging({ use: (fn) => middlewares.push(fn) });
  assert.ok(middlewares.length >= 2, 'logger maison + morgan attendus');

  const logs = [];
  t.mock.method(console, 'log', (...args) => logs.push(args.join(' ')));

  const req = {
    method: 'GET',
    originalUrl: '/admin-ws?token=eyJ.tres.secret&x=1',
    headers: {},
    socket: { remoteAddress: '127.0.0.1' },
  };
  middlewares[0](req, {}, () => {});

  assert.equal(logs.length, 1);
  assert.match(logs[0], /token=\*\*\*/);
  assert.ok(!logs[0].includes('eyJ.tres.secret'), 'le jeton ne doit pas apparaître en clair');
});

test('installHttpLogging : la ligne morgan masque aussi le jeton (bout en bout)', async () => {
  assert.equal(typeof morgan.token('url-safe'), 'function', 'token morgan url-safe attendu');

  const written = [];
  const stream = { write: (line) => { written.push(String(line)); return true; } };

  const app = express();
  installHttpLogging(app, { stream });
  app.get('/admin-ws', (req, res) => res.json({ ok: true }));

  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  await new Promise((resolve, reject) => {
    http.get({ host: '127.0.0.1', port, path: '/admin-ws?token=eyJ.tres.secret&x=1' }, (res) => {
      res.resume();
      res.on('end', resolve);
    }).on('error', reject);
  });
  // Laisse à morgan le temps d'écrire (déclenché sur `finish`).
  await new Promise((resolve) => setImmediate(resolve));
  await new Promise((resolve) => server.close(resolve));

  const morganLine = written.find((line) => line.includes('/admin-ws'));
  assert.ok(morganLine, 'une ligne morgan doit avoir été écrite');
  assert.match(morganLine, /token=\*\*\*/);
  assert.ok(!morganLine.includes('eyJ.tres.secret'), 'le jeton ne doit pas apparaître en clair');
});
