// server/src/routes/identity.js
//
// Routes d'identité citoyenne auto-certifiée (montées sous /api/identity).
//
//   POST /api/identity/register — enregistre la clé publique Ed25519 de
//                                 l'appareil pour un `userId` éphémère.
//   POST /api/identity/token    — délivre un jeton d'identité (HMAC, courte
//                                 durée) contre une signature Ed25519 fraîche.
//
// Aucun compte, aucun e-mail : la clé privée reste dans le keystore de
// l'appareil (voir lib/core/auth/identity_token_service.dart côté client).

const express = require('express');
const identityService = require('../auth/identityService');
const { createIpCeilingLimiter } = require('../middleware/rateLimits');

const router = express.Router();

/// Plafond par IP : ces deux routes sont bon marché, mais elles ne doivent
/// pas permettre l'énumération ou le bourrage en masse.
const identityIpCeiling = createIpCeilingLimiter({
  windowMs: 15 * 60 * 1000,
  limit: 120,
  message: 'Trop de requêtes d\'identité. Veuillez patienter.',
  code: 'IP_RATE_LIMITED',
});

/// POST /api/identity/register — Body: { userId, publicKey }
/// 201 : nouvelle identité ; 200 : déjà enregistrée (idempotent) ;
/// 409 : `userId` déjà lié à une autre clé ; 400 : format invalide.
router.post('/register', identityIpCeiling, (req, res) => {
  const { userId, publicKey } = req.body || {};
  const result = identityService.register(userId, publicKey);
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(result.status).json({ success: true, created: result.created });
});

/// POST /api/identity/token — Body: { userId, ts, signature }
/// Retourne { token, expiresAt }.
router.post('/token', identityIpCeiling, (req, res) => {
  const { userId, ts, signature } = req.body || {};
  const result = identityService.issueToken({ userId, ts, signature });
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.json({ token: result.token, expiresAt: result.expiresAt });
});

module.exports = router;
