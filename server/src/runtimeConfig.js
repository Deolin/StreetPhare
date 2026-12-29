// server/src/runtimeConfig.js
//
// Configuration RUNTIME (modifiable à chaud) de StreetPhare.
//
// Contrairement à `config.js` (valeurs statiques issues des variables
// d'environnement), ce module gère les paramètres « métier » ajustables
// depuis la page d'administration et synchronisables avec les apps mobiles :
//   - consensusThreshold        → nombre de votes pour valider un signalement
//   - mergeRadiusMeters         → rayon de fusion « rapproché » (anti-doublon)
//   - crowdDensityThreshold     → seuil d'alerte de densité de foule
//   - crowdDensityRadiusMeters  → rayon de comptage de la densité
//   - ttls.*                    → durées de vie par type de signalement (minutes)
//   - panic.*                   → paramètres de l'agrégation PANIC collectif
//   - versionCheck.*            → kill switch applicatif (version minimale
//                                 requise, URL de mise à jour, message)
//
// Fonctionnement : au démarrage, on MUTE `config` avec les éventuelles valeurs
// persistées (server/data/runtime-config.json). Les mises à jour ré-écrivent le
// fichier et le reste du code continue d'utiliser `config.X` sans changement.

const fs = require('fs');
const path = require('path');
const config = require('./config');

const FILE = path.join(__dirname, '..', 'data', 'runtime-config.json');

// Schéma de validation : clé → { type, min, max }.
const SCHEMA = {
  consensusThreshold: { type: 'number', min: 1, max: 10 },
  mergeRadiusMeters: { type: 'number', min: 2, max: 500 },
  crowdDensityThreshold: { type: 'number', min: 5, max: 1000 },
  crowdDensityRadiusMeters: { type: 'number', min: 5, max: 500 },
  ttls: {
    type: 'object',
    fields: {
      mobileDanger: { min: 1, max: 1440 },
      staticDanger: { min: 1, max: 1440 },
      panic: { min: 1, max: 1440 },
      collectiveDanger: { min: 1, max: 1440 },
      pendingDisplayMinutes: { min: 1, max: 1440 },
      absoluteRgpd: { min: 60, max: 4320 },
    },
  },
  panic: {
    type: 'object',
    fields: {
      proximityMeters: { min: 5, max: 500 },
      timeWindowMinutes: { min: 1, max: 60 },
      threshold: { min: 2, max: 50 },
      autoZoneRadius: { min: 10, max: 1000 },
    },
  },
  // ── Kill switch applicatif (contrôle de version) ─────────────────────
  // Champs TYPÉS (les champs d'objet sans `type` sont numériques par défaut) :
  //   - enabled     : booléen (coupe-circuit général) ;
  //   - minRequired : semver `X.Y.Z[-pre]` — version minimale acceptée ;
  //   - updateUrl   : URL http(s) ouverte par le bouton « Mettre à jour » ;
  //   - message     : texte libre (300 caractères max) affiché en complément.
  versionCheck: {
    type: 'object',
    fields: {
      enabled: { type: 'boolean' },
      minRequired: { type: 'semver' },
      updateUrl: { type: 'url' },
      message: { type: 'string', maxLength: 300 },
    },
  },
};

/// Clés éditables par l'admin ET exposées aux clients.
function publicConfig() {
  return {
    consensusThreshold: config.consensusThreshold,
    mergeRadiusMeters: config.mergeRadiusMeters,
    crowdDensityThreshold: config.crowdDensityThreshold,
    crowdDensityRadiusMeters: config.crowdDensityRadiusMeters,
    ttls: { ...config.ttls },
    panic: { ...config.panic },
    versionCheck: { ...config.versionCheck },
  };
}

/// Motif semver accepté pour `versionCheck.minRequired` :
/// `X.Y.Z` suivi éventuellement d'un suffixe pré-release (`-alpha`, `-beta.1`…).
const SEMVER_RE = /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/;

/// Valide puis applique un CHAMP d'objet (nombre, booléen, chaîne, semver, URL).
/// Retourne `true` si la valeur a été retenue (les valeurs invalides sont
/// ignorées sans erreur : on conserve l'ancienne valeur).
function _applyObjectField(target, field, meta, raw) {
  const type = meta.type || 'number';

  if (type === 'number') {
    const v = Number(raw);
    if (!Number.isFinite(v)) return false;
    if (v < meta.min || v > meta.max) return false;
    target[field] = Math.round(v);
    return true;
  }

  if (type === 'boolean') {
    if (typeof raw === 'boolean') {
      target[field] = raw;
      return true;
    }
    const s = String(raw).trim().toLowerCase();
    if (['true', '1', 'yes', 'on'].includes(s)) {
      target[field] = true;
      return true;
    }
    if (['false', '0', 'no', 'off'].includes(s)) {
      target[field] = false;
      return true;
    }
    return false;
  }

  if (type === 'string') {
    const v = String(raw ?? '').trim();
    if (meta.maxLength && v.length > meta.maxLength) return false;
    target[field] = v;
    return true;
  }

  if (type === 'semver') {
    const v = String(raw ?? '').trim().replace(/^[vV]+/, '');
    if (!SEMVER_RE.test(v)) return false;
    target[field] = v;
    return true;
  }

  if (type === 'url') {
    const v = String(raw ?? '').trim();
    if (!/^https?:\/\/\S+$/i.test(v)) return false;
    target[field] = v;
    return true;
  }

  return false;
}

function _applyValue(key, meta, rawValue) {
  if (meta.type === 'number') {
    const v = Number(rawValue);
    if (!Number.isFinite(v)) return false;
    if (v < meta.min || v > meta.max) return false;
    config[key] = Math.round(v);
    return true;
  }
  if (meta.type === 'object' && rawValue && typeof rawValue === 'object') {
    let touched = false;
    for (const [field, fmeta] of Object.entries(meta.fields || {})) {
      if (rawValue[field] === undefined) continue;
      if (_applyObjectField(config[key], field, fmeta, rawValue[field])) {
        touched = true;
      }
    }
    return touched;
  }
  return false;
}

/// Applique un patch partiel { clé: valeur } sur `config`.
/// Ne touche que les clés valides de [SCHEMA].
function applyPatch(patch, { persist = true } = {}) {
  const applied = [];
  if (!patch || typeof patch !== 'object') return { applied };
  for (const [key, meta] of Object.entries(SCHEMA)) {
    if (patch[key] === undefined) continue;
    if (_applyValue(key, meta, patch[key])) applied.push(key);
  }
  if (persist) save();
  return { applied };
}

function save() {
  try {
    fs.mkdirSync(path.dirname(FILE), { recursive: true });
    fs.writeFileSync(FILE, JSON.stringify(publicConfig(), null, 2));
  } catch (e) {
    console.error('[RuntimeConfig] Échec sauvegarde :', e.message);
  }
}

function load() {
  try {
    if (!fs.existsSync(FILE)) return;
    const saved = JSON.parse(fs.readFileSync(FILE, 'utf8'));
    const { applied } = applyPatch(saved, { persist: false });
    if (applied.length > 0) {
      console.log('[RuntimeConfig] Config runtime chargée depuis', FILE, '→', applied.join(', '));
    }
  } catch (e) {
    console.warn('[RuntimeConfig] Échec chargement config runtime :', e.message);
  }
}

module.exports = { load, save, applyPatch, publicConfig, SCHEMA, FILE };
