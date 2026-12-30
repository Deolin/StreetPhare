// server/src/middleware/rateLimits.js
//
// Limiteurs de débit partagés (routes API, serveur PRIMARY, serveur BACKUP).
//
// Deux niveaux sont appliqués systématiquement :
//
//   1. un quota PAR IDENTITÉ (`userKeyGenerator`) — équitable derrière un
//      NAT / proxy d'événement, où plusieurs citoyens partagent la même IP :
//      chacun dispose de son propre budget (3 signalements / 5 min, …) ;
//
//   2. un plafond PAR IP (`ipKey`) — borne ABSOLUE, toutes identités
//      confondues, qu'un client ne peut pas contourner.
//
// ⚠️ Pourquoi les deux : l'identifiant éphémère (`userId` / `peerId`) est
// FOURNI PAR LE CLIENT. Un quota par identité seul se contourne en tirant un
// identifiant neuf à chaque requête (le compteur repart de zéro) ; un quota
// par IP seul pénaliserait un groupe légitime derrière une même box. Le
// plafond par IP vaut donc `RATE_LIMIT_IP_MULTIPLIER` (défaut ×10) le quota
// par identité : inatteignable par un groupe d'humains, mais il borne un
// script à un volume fini.

const { rateLimit, ipKeyGenerator } = require('express-rate-limit');
const config = require('../config');

/// Multiplicateur du plafond par IP par rapport au quota par identité.
const IP_MULTIPLIER = Math.max(1, config.rateLimitIpMultiplier);

/// Clé de quota PAR UTILISATEUR (identifiant éphémère) avec repli sur l'IP.
///
/// Derrière Caddy ou un NAT d'événement, plusieurs utilisateurs partagent la
/// même IP : un quota par IP ferait qu'un seul « chanceux » épuiserait le
/// budget de tous les autres. On préfère donc l'identifiant éphémère
/// (userId/peerId) transmis dans le corps ou les en-têtes, avec repli sur
/// l'IP normalisée (IPv4/IPv6) quand aucun identifiant n'est fourni.
function userKeyGenerator(req) {
  const body = req.body || {};
  const headers = req.headers || {};
  const uid = body.userId || body.peerId ||
    headers['x-user-id'] || headers['x-peer-id'];
  if (uid && typeof uid === 'string' && uid.trim().length > 0) {
    return `u:${uid.trim()}`;
  }
  return ipKey(req);
}

/// Clé de quota PAR IP (normalisée IPv4/IPv6 par `ipKeyGenerator`).
function ipKey(req) {
  return `ip:${ipKeyGenerator(req.ip)}`;
}

/// Construit un plafond « par IP » : [limit] requêtes par [windowMs], toutes
/// identités confondues.
///
/// Pas d'en-têtes `RateLimit-*` : ceux du quota par identité restent la
/// référence côté client (les deux limiteurs écriraient sinon les mêmes
/// en-têtes, le second écrasant le premier).
///
/// [handler] : surcharge du traitement 429 (journalisation côté serveur).
function createIpCeilingLimiter({ windowMs, limit, message, code, handler }) {
  return rateLimit({
    windowMs,
    limit,
    keyGenerator: ipKey,
    standardHeaders: false,
    legacyHeaders: false,
    message: {
      error: message,
      ...(code ? { code } : {}),
    },
    ...(handler ? { handler } : {}),
  });
}

// ═══════════════════════════════════════════════════════════════════════
// LIMITEURS DÉDIÉS AUX ROUTES ANTI-ABUS (quota par identité + plafond IP)
// ═══════════════════════════════════════════════════════════════════════

/// Quota par identité : 3 signalements / 5 min (un citoyen réel ne déclare pas
/// plus de 3 alertes majeures en 5 minutes).
const REPORT_WINDOW_MS = 5 * 60 * 1000;
const REPORT_LIMIT = 3;
const REPORT_MESSAGE = 'Trop de signalements émis. Veuillez patienter avant de déclarer un nouvel événement.';

const reportLimiter = rateLimit({
  windowMs: REPORT_WINDOW_MS,
  limit: REPORT_LIMIT,
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: REPORT_MESSAGE },
  keyGenerator: userKeyGenerator,
});
const reportIpCeiling = createIpCeilingLimiter({
  windowMs: REPORT_WINDOW_MS,
  limit: REPORT_LIMIT * IP_MULTIPLIER,
  message: REPORT_MESSAGE,
  code: 'IP_RATE_LIMITED',
});

/// Quota par identité : 5 soumissions d'événement / 15 min.
const EVENT_SUBMIT_WINDOW_MS = 15 * 60 * 1000;
const EVENT_SUBMIT_LIMIT = 5;
const EVENT_SUBMIT_MESSAGE = 'Trop de soumissions. Veuillez patienter avant de proposer un nouvel événement.';

const eventSubmitLimiter = rateLimit({
  windowMs: EVENT_SUBMIT_WINDOW_MS,
  limit: EVENT_SUBMIT_LIMIT,
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: EVENT_SUBMIT_MESSAGE },
  keyGenerator: userKeyGenerator,
});
const eventSubmitIpCeiling = createIpCeilingLimiter({
  windowMs: EVENT_SUBMIT_WINDOW_MS,
  limit: EVENT_SUBMIT_LIMIT * IP_MULTIPLIER,
  message: EVENT_SUBMIT_MESSAGE,
  code: 'IP_RATE_LIMITED',
});

/// Quota par identité : 30 requêtes / min (sync-push + flush outbox).
const MESSAGE_WINDOW_MS = 60 * 1000;
const MESSAGE_LIMIT = 30;
const MESSAGE_MESSAGE = 'Vitesse d\'envoi trop élevée. Ralentissez vos messages.';

const messageLimiter = rateLimit({
  windowMs: MESSAGE_WINDOW_MS,
  limit: MESSAGE_LIMIT,
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: MESSAGE_MESSAGE },
  keyGenerator: userKeyGenerator,
});
const messageIpCeiling = createIpCeilingLimiter({
  windowMs: MESSAGE_WINDOW_MS,
  limit: MESSAGE_LIMIT * IP_MULTIPLIER,
  message: MESSAGE_MESSAGE,
  code: 'IP_RATE_LIMITED',
});

module.exports = {
  IP_MULTIPLIER,
  userKeyGenerator,
  ipKey,
  createIpCeilingLimiter,
  reportLimiter,
  reportIpCeiling,
  eventSubmitLimiter,
  eventSubmitIpCeiling,
  messageLimiter,
  messageIpCeiling,
};
