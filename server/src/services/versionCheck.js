// server/src/services/versionCheck.js
//
// Kill switch applicatif — réponse de `GET /api/version/check`.
//
// Le client Flutter (`lib/services/version_check_service.dart`) appelle cet
// endpoint AU DÉMARRAGE (pendant le splash) et compare `min_required` à la
// version installée (`AppVersion` : semver, pré-releases incluses,
// alpha < beta < rc < stable). Si la version installée est inférieure, un
// dialogue NON FERMABLE s'affiche et toutes les émissions réseau sont coupées.
//
// Format de réponse (aucun secret, cache désactivé) :
//   {
//     "min_required": "0.6.2-alpha",
//     "url": "https://github.com/Deolin/StreetPhare/releases",
//     "message": "",
//     "enabled": true,
//     "server_time": "2026-12-29T10:00:00.000Z"
//   }
//
// Les valeurs sont pilotées par `config.versionCheck` (variables
// d'environnement) et modifiables À CHAUD via `PUT /api/admin/config`
// (`runtimeConfig.applyPatch`, onglet « Kill switch » du dashboard admin).

const runtimeConfig = require('../runtimeConfig');

/// Version neutre : aucune version publiée n'est inférieure à `0.0.0`, donc
/// `min_required = "0.0.0"` (ou `enabled: false`) n'entraîne AUCUN blocage.
const NO_MINIMUM = '0.0.0';

/// Construit le corps de la réponse de `GET /api/version/check`.
///
/// @returns {{min_required: string, url: string, message: string,
///            enabled: boolean, server_time: string}}
function buildVersionCheckResponse() {
  const vc = runtimeConfig.publicConfig().versionCheck || {};
  const enabled = vc.enabled !== false; // absent → considéré activé
  const minRequired = enabled
    ? String(vc.minRequired || '').trim() || NO_MINIMUM
    : NO_MINIMUM;

  return {
    min_required: minRequired,
    url: String(vc.updateUrl || ''),
    message: String(vc.message || ''),
    enabled,
    server_time: new Date().toISOString(),
  };
}

module.exports = { buildVersionCheckResponse, NO_MINIMUM };
