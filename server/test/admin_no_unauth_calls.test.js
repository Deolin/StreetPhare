// server/test/admin_no_unauth_calls.test.js
//
// Non-régression : la page d'administration (`/admin`) ne doit déclencher
// AUCUN appel réseau tant qu'aucun administrateur n'est authentifié.
//
// Contexte : les scripts du dashboard démarraient leurs minuteurs (refresh
// toutes les 4 s, blessés/urgences 112 toutes les 30 s), la connexion
// WebSocket, le chargement des événements ET la carte Leaflet (donc des
// dizaines de requêtes de tuiles OSM) dès l'ouverture de la page — même sans
// session. Ouvrir plusieurs onglets /admin suffisait alors à provoquer un
// « déni de service » trivial sur le serveur et sur les tuiles OSM.
//
// Règle vérifiée ici :
//   * aucun `<script>`/`<link>` tiers (Leaflet) dans le HTML statique ;
//   * toutes les minuteries sont créées dans `startSession()`, appelée
//     uniquement après vérification du jeton (`bootSession()` →
//     `POST /api/auth/verify`) ;
//   * la carte (`L.map`) et l'éditeur d'événements ne sont initialisés que
//     dans `startSession()`.
//
// Lancement : node --test server/test/admin_no_unauth_calls.test.js

const fs = require('fs');
const path = require('path');

const test = require('node:test');
const assert = require('node:assert/strict');

const HTML_PATH = path.join(__dirname, '..', 'public', 'admin', 'index.html');
const html = fs.readFileSync(HTML_PATH, 'utf8');

// ── Extraction du script inline ──────────────────────────────────────────
function extractInlineScript() {
  const match = html.match(/<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/);
  assert.ok(match, 'script inline introuvable dans index.html');
  return match[1];
}

/// Extrait `function <name>(…) { … }` par équilibrage d'accolades (chaînes,
/// templates et commentaires ignorés) — même technique que
/// `admin_map_markers.test.js`.
function extractFunction(source, name) {
  const start = source.indexOf('function ' + name + '(');
  if (start === -1) throw new Error(`fonction ${name} introuvable`);
  let depth = 0;
  let quote = null;
  let lineComment = false;
  let blockComment = false;
  for (let j = source.indexOf('{', start); j < source.length; j++) {
    const c = source[j];
    const next = source[j + 1];
    if (lineComment) { if (c === '\n') lineComment = false; continue; }
    if (blockComment) {
      if (c === '*' && next === '/') { blockComment = false; j++; }
      continue;
    }
    if (quote) {
      if (c === '\\') { j++; continue; }
      if (c === quote) quote = null;
      continue;
    }
    if (c === '/' && next === '/') { lineComment = true; j++; continue; }
    if (c === '/' && next === '*') { blockComment = true; j++; continue; }
    if (c === '"' || c === "'" || c === '`') { quote = c; continue; }
    if (c === '{') depth++;
    else if (c === '}') {
      depth--;
      if (depth === 0) return source.slice(start, j + 1);
    }
  }
  throw new Error(`fin de la fonction ${name} introuvable`);
}

/// Positions de toutes les occurrences de `needle` dans `source`.
function occurrences(source, needle) {
  const out = [];
  let i = source.indexOf(needle);
  while (i !== -1) { out.push(i); i = source.indexOf(needle, i + 1); }
  return out;
}

/// Vrai si toutes les occurrences de `needle` tombent dans le corps de
/// `functionName` (extrait par équilibrage d'accolades).
function allOccurrencesInside(source, needle, functionName) {
  return allOccurrencesInsideAny(source, needle, [functionName]);
}

/// Idem, mais accepte plusieurs fonctions (ex. un appel légitime depuis
/// `startSession()` ET depuis une action utilisateur).
function allOccurrencesInsideAny(source, needle, functionNames) {
  const ranges = functionNames.map((name) => {
    const fn = extractFunction(source, name);
    const start = source.indexOf(fn);
    return [start, start + fn.length];
  });
  const positions = occurrences(source, needle);
  assert.ok(positions.length > 0, `« ${needle} » introuvable dans le script`);
  return positions.every((p) => ranges.some(([s, e]) => p >= s && p <= e));
}

const script = extractInlineScript();

test('aucun script ni feuille de style tiers dans le HTML statique', () => {
  // Leaflet est chargé à la demande par `loadLeaflet()` (après auth) : rien
  // ne doit partir vers le CDN à l'ouverture de la page.
  assert.doesNotMatch(html, /<script[^>]+src="https?:\/\//,
    'aucun <script src="https://…"> tiers ne doit être présent dans le HTML');
  assert.doesNotMatch(html, /<link[^>]+href="https?:\/\//,
    'aucun <link href="https://…"> tiers ne doit être présent dans le HTML');
  assert.match(script, /function loadLeaflet\(/, 'loadLeaflet() doit exister');
});

test('les minuteries ne sont créées que dans startSession()', () => {
  // Aucun `setInterval` au niveau supérieur du script : ouvrir /admin ne
  // lance aucune requête périodique.
  assert.ok(allOccurrencesInside(script, 'setInterval(', 'startSession'),
    'tous les setInterval() doivent être dans startSession()');

  // Les trois rafraîchissements attendus (surveillance 4 s, blessés 30 s,
  // urgences 112 30 s) + la suspension quand l'onglet est caché.
  const startSession = extractFunction(script, 'startSession');
  assert.equal(occurrences(startSession, 'setInterval(').length, 3,
    '3 minuteurs de session attendus (4 s / 30 s / 30 s)');
  assert.match(startSession, /document\.hidden/,
    'les minuteurs doivent être suspendus quand l\'onglet est en arrière-plan');
});

test('la carte Leaflet et l\'éditeur d\'événements ne démarrent qu\'en session', () => {
  // `L.map('map')` crée la carte → immédiatement suivi des requêtes de tuiles.
  assert.equal(occurrences(script, "L.map('map')").length, 1,
    'la carte doit être créée à un seul endroit');
  assert.ok(allOccurrencesInside(script, "L.map('map')", 'initMap'),
    'la carte doit être créée dans initMap()');

  // L'appel `initMap();` n'existe qu'une fois, dans startSession().
  assert.equal(occurrences(script, 'initMap();').length, 1,
    'initMap() doit être appelé une seule fois');
  assert.ok(allOccurrencesInside(script, 'initMap();', 'startSession'),
    'initMap() ne doit être appelé que par startSession()');

  // L'éditeur d'événements fait deux appels API (point-types + events) :
  // uniquement au démarrage de session, ou quand l'administrateur ouvre
  // l'onglet Édition (action utilisateur, donc jamais sans session).
  assert.equal(occurrences(script, 'initEventsEditor();').length, 2,
    'initEventsEditor() : un appel au démarrage de session + un sur l\'onglet Édition');
  assert.ok(allOccurrencesInsideAny(script, 'initEventsEditor();',
    ['startSession', 'switchTab']),
    'initEventsEditor() ne doit être appelé que par startSession() ou switchTab()');
});

test('la session n\'est ouverte qu\'après vérification du jeton', () => {
  const bootSession = extractFunction(script, 'bootSession');

  assert.match(bootSession, /if \(!adminToken\) return;/,
    'sans jeton, bootSession() doit sortir immédiatement (zéro appel)');
  assert.match(bootSession, /verifyToken\(\{ failOpen: false \}\)/,
    'le jeton doit être vérifié auprès du serveur avant toute activité');
  assert.match(bootSession, /await startSession\(\)/,
    'startSession() ne doit être appelée qu\'après vérification');

  // startSession() est async (charge Leaflet avant la carte).
  assert.match(script, /async function startSession\(\)/);

  // Le démarrage de la page passe bien par bootSession(), une seule fois.
  assert.equal(occurrences(script, 'bootSession();').length, 1,
    'bootSession() doit être appelée une seule fois');
});

test('un jeton expiré ferme la session au lieu de boucler', () => {
  // 401/403 sur le rafraîchissement périodique → déconnexion (arrêt des
  // minuteurs) et non poursuite indéfinie des requêtes.
  const refresh = extractFunction(script, 'refreshSnapshot');
  assert.match(refresh, /401/, 'refreshSnapshot() doit gérer les 401');
  assert.match(refresh, /doLogout\(/, 'un 401 doit fermer la session');

  // doLogout() arrête les minuteurs et le WebSocket.
  const logout = extractFunction(script, 'doLogout');
  assert.match(logout, /stopSession\(\)/, 'doLogout() doit arrêter la session');

  // stopSession() libère toutes les minuteries.
  const stop = extractFunction(script, 'stopSession');
  assert.match(stop, /clearInterval/, 'stopSession() doit annuler les minuteurs');
});