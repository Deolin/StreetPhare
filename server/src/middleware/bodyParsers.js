// server/src/middleware/bodyParsers.js
//
// Parsing du corps des requêtes, avec une limite de taille adaptée par route.
//
// La limite par défaut est volontairement BASSE (256 Ko) : aucune route
// courante n'a besoin de plus, et un serveur Node mono-processus
// (`instances: 1`) sature vite si on lui envoie des POST de plusieurs Mo.
// Seules les routes listées ci-dessous disposent d'un plafond élargi (1 Mo),
// et le dépassement renvoie un 413 JSON explicite au lieu d'une page HTML.

const express = require('express');

/// Limite par défaut (toutes routes).
const DEFAULT_BODY_LIMIT = '256kb';

/// Limite élargie pour les routes listées dans [LARGE_BODY_PATHS].
const LARGE_BODY_LIMIT = '1mb';

/// Routes qui reçoivent légitimement un corps plus volumineux :
///   - `/api/sync-push`   : lot de rattrapage hors-ligne (le client pousse
///     jusqu'à 200 alertes par cycle, cf. `SyncService.maxPushBatchSize`) ;
///   - `/api/sync/full`   : réconciliation complète après reconnexion ;
///   - `/api/bug-reports` : rapport de bug accompagné du journal applicatif.
const LARGE_BODY_PATHS = ['/api/sync-push', '/api/sync/full', '/api/bug-reports'];

/// Vrai si la requête cible une route à corps élargi.
///
/// Comparaison sur `req.path` (chemin sans query string), par préfixe de
/// segment : `/api/bug-reports` accepte `/api/bug-reports/123`.
function isLargeBodyPath(req, largePaths = LARGE_BODY_PATHS) {
  const p = req.path || '';
  return largePaths.some((prefix) => p === prefix || p.startsWith(`${prefix}/`));
}

/// Installe les parseurs JSON + urlencoded avec leurs limites, puis le
/// gestionnaire d'erreurs associé (413 / 400 en JSON).
///
/// [options.defaultLimit], [options.largeLimit], [options.largePaths] :
/// surcharges utilisées par les tests.
function installBodyParsers(app, options = {}) {
  const {
    defaultLimit = DEFAULT_BODY_LIMIT,
    largeLimit = LARGE_BODY_LIMIT,
    largePaths = LARGE_BODY_PATHS,
  } = options;

  const jsonSmall = express.json({ limit: defaultLimit });
  const jsonLarge = express.json({ limit: largeLimit });
  const urlSmall = express.urlencoded({ extended: true, limit: defaultLimit });
  const urlLarge = express.urlencoded({ extended: true, limit: largeLimit });

  app.use((req, res, next) => (isLargeBodyPath(req, largePaths) ? jsonLarge : jsonSmall)(req, res, next));
  app.use((req, res, next) => (isLargeBodyPath(req, largePaths) ? urlLarge : urlSmall)(req, res, next));

  // Erreurs de parsing / dépassement de taille → réponse JSON explicite.
  // (Enregistré ici : il ne capture que les erreurs des parseurs ci-dessus,
  // les erreurs des routes restent traitées par la suite de la pile.)
  // eslint-disable-next-line no-unused-vars
  app.use((err, req, res, next) => {
    if (err && err.type === 'entity.too.large') {
      const limit = isLargeBodyPath(req, largePaths) ? largeLimit : defaultLimit;
      return res.status(413).json({
        error: 'Corps de requête trop volumineux.',
        code: 'PAYLOAD_TOO_LARGE',
        limit,
      });
    }
    if (err && err.type === 'entity.parse.failed') {
      return res.status(400).json({ error: 'JSON invalide' });
    }
    return next(err);
  });
}

module.exports = {
  DEFAULT_BODY_LIMIT,
  LARGE_BODY_LIMIT,
  LARGE_BODY_PATHS,
  isLargeBodyPath,
  installBodyParsers,
};
