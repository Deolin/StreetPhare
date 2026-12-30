// server/src/logger.js
//
// Journal applicatif commun (PRIMARY, BACKUP, middleware, routes).
//
// Format unique, historiquement dupliqué dans `primary.js`, `backup.js` et
// `rbac.js` :  [HHMMSS - DD/MM] - [CATEGORIE] message
//
// ⚠️ Ce journal n'est PAS le journal d'accès HTTP (voir `httpLogger.js`, qui
// masque les jetons présents dans les URL). N'écrire ici que des événements
// internes, jamais une URL brute non expurgée.

/// Horodatage court `HHMMSS - DD/MM`.
function shortTimestamp(now = new Date()) {
  return [
    String(now.getHours()).padStart(2, '0'),
    String(now.getMinutes()).padStart(2, '0'),
    String(now.getSeconds()).padStart(2, '0'),
    ' - ',
    String(now.getDate()).padStart(2, '0'),
    '/',
    String(now.getMonth() + 1).padStart(2, '0'),
  ].join('');
}

/// Écrit une ligne de journal applicatif.
/// [category] : étiquette courte (AUTH, RATELIMIT, TILES, STORE…).
function log(category, message) {
  console.log(`[${shortTimestamp()}] - [${category}] ${message}`);
}

/// Crée un journal « de module » : les catégories sont préfixées par le nom
/// du module, ex. `logFor('ADMIN-API')('AUTH', 'msg')` → `[ADMIN-API/AUTH] msg`.
///
/// Remplace les anciennes copies locales qui préfixaient en dur
/// (`[ADMIN-API] [AUTH] …`) tout en dupliquant l'horodatage.
function logFor(module) {
  return (category, message) => log(`${module}/${category}`, message);
}

module.exports = { log, logFor, shortTimestamp };
