// server/src/middleware/cors.js
//
// Politique CORS commune aux serveurs PRIMARY et BACKUP : liste blanche
// d'origines (au lieu de `origin: true`, qui reflétait n'importe quelle
// origine avec `credentials: true`).
//
// Rappel : CORS ne protège que les requêtes **de navigateur** — un client
// mobile, un script ou un serveur n'envoie pas d'en-tête `Origin` et n'est
// donc pas bloqué par cette politique (il est borné par l'authentification
// et le rate limiting). L'enjeu ici est d'empêcher un site tiers d'appeler
// l'API avec les identifiants d'un administrateur connecté au dashboard.

const cors = require('cors');
const config = require('../config');

/// Origines locales de développement : http://localhost:<port>,
/// http://127.0.0.1:<port> (dashboard admin lancé sur le poste).
const LOCAL_ORIGIN_RE = /^https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/i;

/// Journalisation par défaut des origines refusées.
function defaultRejectionLogger(origin) {
  console.warn(`[CORS] ⛔ Origine refusée : ${origin}`);
}

/// Construit les options `cors()` à partir de la liste blanche `config`.
///
/// [allowLocalhost] : autorise localhost/127.0.0.1 (vrai par défaut hors
/// production) — pratique pour le dashboard en développement.
/// [onRejected] : callback appelé quand une origine est refusée.
function buildCorsOptions({
  allowLocalhost = process.env.NODE_ENV !== 'production',
  onRejected = defaultRejectionLogger,
} = {}) {
  const allowlist = new Set(config.corsAllowedOrigins);

  return {
    origin(origin, callback) {
      // Aucun en-tête Origin : requête hors navigateur (app Flutter mobile,
      // WebSocket dart:io, serveur→serveur, healthcheck). Rien à négocier.
      if (!origin) return callback(null, true);

      if (allowlist.has(origin)) return callback(null, true);

      if (allowLocalhost && LOCAL_ORIGIN_RE.test(origin)) return callback(null, true);

      // Origine refusée : aucune en-tête CORS n'est ajouté → le navigateur
      // bloque la lecture de la réponse. On ne renvoie pas d'erreur serveur :
      // la requête reste traitée (elle n'a rien de confidentiel côté réponse
      // anonyme), mais elle est journalisée.
      onRejected(origin);
      return callback(null, false);
    },
    credentials: true,
  };
}

module.exports = {
  buildCorsOptions,
  LOCAL_ORIGIN_RE,
};
