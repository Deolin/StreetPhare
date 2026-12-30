// server/src/middleware/identity.js
//
// Middleware d'IDENTITÉ CITOYENNE (sans compte).
//
// Lit `Authorization: Bearer <jeton d'identité>` (jeton HMAC délivré par
// `POST /api/identity/token`, voir auth/identityService.js) et attache
// `req.identity = { userId }`.
//
// ⚠️ À ne pas confondre avec `middleware/auth.js` (RBAC administrateur,
// jeton JWT de session du dashboard). Un jeton d'identité ne donne AUCUN
// droit d'administration.

const identityService = require('../auth/identityService');

/// Exige un jeton d'identité valide ; 401 sinon.
function requireIdentity(req, res, next) {
  const authHeader = req.headers && req.headers['authorization'];
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    return res.status(401).json({ error: 'Jeton d\'identité requis' });
  }

  const payload = identityService.verifyToken(authHeader.slice(7).trim());
  if (!payload) {
    return res.status(401).json({ error: 'Jeton d\'identité invalide ou expiré' });
  }

  req.identity = {
    userId: payload.sub,
    expiresAt: payload.exp,
  };
  return next();
}

module.exports = { requireIdentity };
