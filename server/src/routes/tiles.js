// server/src/routes/tiles.js
//
// Proxy de tuiles OSM : les clients téléchargent les cartes via StreetPhare,
// jamais directement sur tile.openstreetmap.org.
//
// Deux protections :
//   - `parseTileCoords` : valide `z`/`x`/`y` AVANT toute construction d'URL
//     amont (les paramètres venaient auparavant tels quels dans
//     `https://tile.openstreetmap.org/${z}/${x}/${y}.png` — une valeur
//     `..` ou un segment encodé permettait de sortir du schéma de tuiles) ;
//   - limiteurs dédiés (quota par identité + plafond par IP), isolés du
//     quota API global car le trafic de tuiles est volumineux.

const express = require('express');
const { rateLimit } = require('express-rate-limit');

const config = require('../config');
const { log } = require('../logger');
const { redactUrl } = require('../httpLogger');
const {
  userKeyGenerator,
  createIpCeilingLimiter,
  IP_MULTIPLIER,
} = require('../middleware/rateLimits');

const router = express.Router();

/// Zoom maximal servi par les tuiles OSM.
const MAX_ZOOM = 19;

/// Message unique pour les deux limiteurs (le client reconnaît `code`).
const TILE_LIMIT_MESSAGE = 'Limite de tuiles atteinte. Patientez avant de charger de nouvelles zones de la carte.';

/// Valide les coordonnées d'une tuile (schéma XYZ « slippy map »).
///
/// Retourne `{ z, x, y }` (nombres) si valide, `null` sinon :
///   - `z` entier de 0 à [MAX_ZOOM] ;
///   - `x`, `y` entiers tels que `0 <= x, y < 2^z`.
///
/// La validation est STRICTE (chiffres uniquement) : `1e2`, `+3`, ` 5` ou
/// `../x` sont refusés.
function parseTileCoords(zRaw, xRaw, yRaw) {
  const zs = String(zRaw ?? '');
  const xs = String(xRaw ?? '');
  const ys = String(yRaw ?? '');

  if (!/^\d{1,2}$/.test(zs) || !/^\d{1,7}$/.test(xs) || !/^\d{1,7}$/.test(ys)) {
    return null;
  }

  const z = Number(zs);
  const x = Number(xs);
  const y = Number(ys);

  if (z < 0 || z > MAX_ZOOM) return null;

  const size = 2 ** z; // nombre de tuiles par côté à ce zoom
  if (x < 0 || x >= size || y < 0 || y >= size) return null;

  return { z, x, y };
}

/// Quota par identité (budget propre à chaque utilisateur derrière un NAT).
const tileLimiter = rateLimit({
  windowMs: config.rateLimitWindowMs,
  max: config.tileRateLimitMax,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: userKeyGenerator,
  message: { error: TILE_LIMIT_MESSAGE, code: 'TILE_RATE_LIMITED' },
  handler: (req, res, _next, options) => {
    const retryAfterSec = Math.ceil(options.windowMs / 1000);
    log('RATELIMIT', `⛔ Limite TUILLES atteinte — IP: ${req.ip} — ${req.method} ${redactUrl(req.originalUrl)}`);
    res.set('Retry-After', String(retryAfterSec));
    res.status(429).json({
      error: options.message.error,
      code: options.message.code,
      retryAfterMs: options.windowMs,
    });
  },
});

/// Plafond par IP : borne absolue (×`RATE_LIMIT_IP_MULTIPLIER`).
const tileIpCeiling = createIpCeilingLimiter({
  windowMs: config.rateLimitWindowMs,
  limit: config.tileRateLimitMax * IP_MULTIPLIER,
  message: TILE_LIMIT_MESSAGE,
  code: 'TILE_RATE_LIMITED',
  handler: (req, res, _next, options) => {
    const retryAfterSec = Math.ceil(options.windowMs / 1000);
    log('RATELIMIT', `⛔ Plafond IP tuiles atteint — IP: ${req.ip} — ${req.method} ${redactUrl(req.originalUrl)}`);
    res.set('Retry-After', String(retryAfterSec));
    res.status(429).json({
      error: options.message.error,
      code: options.message.code,
      retryAfterMs: options.windowMs,
    });
  },
});

/// GET /tiles/:z/:x/:y.png — relaie la tuile OSM correspondante.
router.get('/:z/:x/:y.png', tileIpCeiling, tileLimiter, async (req, res) => {
  const coords = parseTileCoords(req.params.z, req.params.x, req.params.y);
  if (!coords) {
    return res.status(400).json({ error: 'Coordonnées de tuile invalides' });
  }

  const { z, x, y } = coords;
  const tileUrl = `https://tile.openstreetmap.org/${z}/${x}/${y}.png`;
  try {
    const r = await fetch(tileUrl, {
      headers: { 'User-Agent': 'StreetPhare/3.0 (proxy tuiles OSM)' },
    });
    if (!r.ok) return res.status(r.status).end();
    const buf = Buffer.from(await r.arrayBuffer());
    res.set('Content-Type', 'image/png');
    res.set('Cache-Control', 'public, max-age=86400');
    res.send(buf);
  } catch (e) {
    res.status(502).json({ error: 'Proxy tuiles indisponible' });
  }
});

module.exports = router;
module.exports.parseTileCoords = parseTileCoords;
module.exports.MAX_ZOOM = MAX_ZOOM;
module.exports.tileLimiter = tileLimiter;
module.exports.tileIpCeiling = tileIpCeiling;
