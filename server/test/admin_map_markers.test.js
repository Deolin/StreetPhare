// server/test/admin_map_markers.test.js
//
// Non-régression : les marqueurs de signalements du dashboard admin
// (`server/public/admin/index.html`) ne doivent jamais rester « bloqués »
// sur la carte une fois le signalement disparu de la liste.
//
// Deux mécanismes historiques provoquaient des marqueurs orphelins :
//   1. `addAlertMarker()` écrasait `markersById[id]` sans retirer l'ancien
//      marqueur → le signalement rediffusé (`new_alert` puis
//      `report_validated`) laissait un marqueur fantôme jamais supprimé
//      (typiquement après un vote / une validation / une vérification de
//      proximité, ou une purge de simulation).
//   2. `renderAlerts()` utilisait `map.removeLayer(marker)`, sans effet
//      quand le LayerGroup parent (police, danger, …) est masqué → le
//      marqueur restait dans le groupe et réapparaissait au basculement
//      du filtre.
//
// Le test extrait les vraies fonctions du dashboard et les exécute dans un
// bac à sable `vm` avec un faux Leaflet fidèle sur ces points de sémantique.
//
// Lancement : node --test server/test/admin_map_markers.test.js

const fs = require('fs');
const path = require('path');
const vm = require('vm');

const test = require('node:test');
const assert = require('node:assert/strict');

// `ADMIN_HTML_PATH` permet de rejouer le test sur une autre version du
// dashboard (ex: vérifier qu'une régression est bien détectée).
const HTML_PATH = process.env.ADMIN_HTML_PATH
  || path.join(__dirname, '..', 'public', 'admin', 'index.html');
const html = fs.readFileSync(HTML_PATH, 'utf8');

// ── Extraction du script inline ─────────────────────────────────────────
function extractInlineScript() {
  const match = html.match(/<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/);
  assert.ok(match, 'script inline introuvable dans index.html');
  return match[1];
}

/// Extrait `function <name>(...) { ... }` par équilibrage d'accolades
/// (chaînes, templates et commentaires ignorés).
function extractFunction(source, name) {
  const start = source.indexOf('function ' + name + '(');
  if (start === -1) throw new Error(`fonction ${name} introuvable dans index.html`);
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
  throw new Error(`fin de la fonction ${name} introuvable dans index.html`);
}

// ── Faux Leaflet / DOM (sémantique des LayerGroups reproduite) ──────────
function buildHarness() {
  const mapLayers = new Set();

  function makeLayerGroup() {
    const group = {
      _layers: new Set(),
      _map: null,
      addTo(target) { target.addLayer(group); return group; },
      addLayer(layer) {
        group._layers.add(layer);
        layer._group = group;
        if (group._map) map.addLayer(layer);
        return group;
      },
      removeLayer(layer) {
        if (!group._layers.delete(layer)) return group;
        if (layer._group === group) layer._group = null;
        map.removeLayer(layer);
        return group;
      },
      clearLayers() {
        [...group._layers].forEach((l) => group.removeLayer(l));
        return group;
      },
    };
    return group;
  }

  function makeMarker(latlng, options) {
    const marker = {
      latlng,
      options,
      popups: [],
      _group: null,
      _map: null,
      bindPopup(content) { marker.popups.push(content); return marker; },
      addTo(group) { (group || map).addLayer(marker); return marker; },
      // Leaflet : `Layer.remove()` ne retire le marqueur que s'il est
      // rattaché à une carte → no-op pour un marqueur d'un calque masqué.
      remove() {
        if (marker._group) marker._group.removeLayer(marker);
        else if (marker._map) map.removeLayer(marker);
        return marker;
      },
    };
    return marker;
  }

  const map = {
    addLayer(layer) {
      mapLayers.add(layer);
      layer._map = map;
      if (layer._layers) {
        for (const child of layer._layers) {
          mapLayers.add(child);
          child._map = map;
        }
      }
      return map;
    },
    // Comme Leaflet : sans effet si le layer n'est pas (ou plus) sur la carte.
    removeLayer(layer) {
      if (!mapLayers.has(layer)) return map;
      mapLayers.delete(layer);
      layer._map = null;
      if (layer._layers) {
        for (const child of layer._layers) {
          mapLayers.delete(child);
          child._map = null;
        }
      }
      return map;
    },
    hasLayer(layer) { return mapLayers.has(layer); },
  };

  const dom = {};
  const document = {
    getElementById(id) {
      if (!dom[id]) dom[id] = { textContent: '', innerHTML: '' };
      return dom[id];
    },
    querySelectorAll() { return []; },
  };

  const sandbox = {
    L: { circleMarker: makeMarker, layerGroup: makeLayerGroup },
    document,
    map,
    console,
    layerGroups: {},
    markersById: {},
    filters: {
      police: true, fire_truck: true, filter: true, danger: true,
      collective: true, panic: true, safe: true, events: true,
    },
    selectedAlertId: null,
    editionTabActive: false,
    escapeHtml: (s) => String(s || '').replace(/[&<>"]/g,
      (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c])),
  };
  const context = vm.createContext(sandbox);

  // Mêmes calques que le dashboard (tous affichés au chargement).
  ['police', 'fire_truck', 'filter', 'danger', 'collective', 'panic', 'safe', 'events']
    .forEach((k) => { context.layerGroups[k] = makeLayerGroup().addTo(map); });

  const script = extractInlineScript();
  // Les helpers de retrait sont optionnels : leur absence (ancienne version
  // du dashboard) doit se traduire par un échec d'ASSERTION (« marqueur
  // orphelin ») et non par une erreur de chargement du bac à sable.
  const required = ['layerKeyFor', 'netVotes', 'addAlertMarker', 'renderAlerts', 'toggleLayers'];
  const optional = ['removeAlertMarker', 'clearAlertMarkers']
    .filter((name) => script.includes('function ' + name + '('));
  const code = required.concat(optional)
    .map((name) => extractFunction(script, name)).join('\n');
  vm.runInContext(code, context);

  return { context, map, mapLayers, dom };
}

function alertFixture(overrides = {}) {
  return {
    id: 'alert-1',
    type: 'police',
    lat: 50.4762,
    lng: 4.5422,
    status: 'active',
    votes: [],
    downvotes: [],
    simulated: true,
    ...overrides,
  };
}

test('signalement rediffusé : aucun marqueur en double ni orphelin', () => {
  const { context } = buildHarness();
  const alert = alertFixture({ id: 'sim-1' });

  context.renderAlerts([alert]);
  assert.equal(context.layerGroups.police._layers.size, 1);

  // Le même signalement est rediffusé (new_alert puis report_validated sur
  // une validation / un vote / une vérification de proximité).
  context.addAlertMarker(alert);
  context.addAlertMarker(alert);
  assert.equal(
    context.layerGroups.police._layers.size, 1,
    'un seul marqueur par signalement (pas de fantôme orphelin)',
  );
  assert.equal(Object.keys(context.markersById).length, 1);

  // Purge de la simulation : le signalement quitte la liste…
  context.renderAlerts([]);
  // … et la carte ne garde aucun marqueur.
  assert.equal(context.layerGroups.police._layers.size, 0);
  assert.equal(Object.keys(context.markersById).length, 0);
});

test('calque masqué : le marqueur est retiré du groupe (pas de marqueur « collé »)', () => {
  const { context } = buildHarness();
  const alert = alertFixture({ id: 'sim-2', type: 'danger' });

  context.renderAlerts([alert]);
  assert.equal(context.layerGroups.danger._layers.size, 1);

  // L'admin décoche le calque « dangers » : le groupe quitte la carte.
  context.filters.danger = false;
  context.toggleLayers();

  // Le signalement disparaît de la liste (purge, expiration…).
  context.renderAlerts([]);
  assert.equal(
    context.layerGroups.danger._layers.size, 0,
    'le marqueur ne doit pas rester dans le groupe masqué',
  );

  // Réactivation du calque : rien ne réapparaît.
  context.filters.danger = true;
  context.toggleLayers();
  assert.equal(context.layerGroups.danger._layers.size, 0);
});

test('la diffusion temps réel retire immédiatement un signalement supprimé', () => {
  const script = extractInlineScript();
  assert.match(script, /d\.type === 'report_deleted'/,
    'report_deleted doit être géré par le dashboard');
  assert.match(script, /removeAlertMarker\(goneId\)/,
    'report_deleted doit retirer le marqueur avant le refresh');
});

