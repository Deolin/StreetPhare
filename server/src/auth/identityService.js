// server/src/auth/identityService.js
//
// Identité AUTO-CERTIFIÉE, sans compte utilisateur.
//
// Principe :
//   1. À sa première utilisation, l'appareil génère une paire de clés Ed25519
//      et enregistre sa clé PUBLIQUE auprès du serveur
//      (`POST /api/identity/register`). La clé privée ne quitte jamais
//      l'appareil (keystore OS).
//   2. Pour obtenir un jeton d'identité éphémère, l'appareil signe un message
//      frais `streetphare-identity:<userId>:<ts>` avec sa clé privée
//      (`POST /api/identity/token`). Le serveur vérifie la signature avec la
//      clé publique enregistrée puis émet un jeton HMAC-SHA256 de courte durée.
//   3. Les routes qui manipulent des données personnelles (street-medic…)
//      exigent ce jeton : l'identité de l'appelant vient alors du jeton
//      (signé par le serveur) et NON PLUS d'un `userId` fourni dans le corps
//      de la requête — ce qui rend l'usurpation impossible sans la clé privée.
//
// ⚠️ Ce n'est pas un compte : aucun e-mail, aucun mot de passe. Le lien
// identité ↔ appareil est le seul « secret », stocké dans le keystore.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const config = require('../config');
const { log } = require('../logger');

/// Fichier des clés publiques enregistrées (dans `server/data/`, ignoré par git).
/// Surchargeable via `IDENTITIES_FILE` (tests, déploiements exotiques).
const IDENTITIES_PATH = process.env.IDENTITIES_FILE
  || path.join(__dirname, '..', '..', 'data', 'identities.json');

/// Durée de validité d'un jeton d'identité.
const TOKEN_TTL_MS = Math.max(1, config.identityTokenTtlMinutes) * 60 * 1000;

/// Tolérance d'horloge acceptée sur l'horodatage d'une demande de jeton.
const CLOCK_SKEW_MS = 5 * 60 * 1000;

/// Inactivité au-delà de laquelle une identité est purgée (droit à l'oubli).
const IDLE_TTL_MS = 30 * 24 * 60 * 60 * 1000;

/// Identifiant éphémère : base64url, 8 à 64 caractères (`generateEphemeralUserId`
/// produit 16 caractères).
const USER_ID_RE = /^[A-Za-z0-9_-]{8,64}$/;

/// Clé publique Ed25519 : 32 octets en base64url sans padding (43 caractères).
const PUBLIC_KEY_RE = /^[A-Za-z0-9_-]{43}$/;

/// Message signé par le client pour demander un jeton.
/// Doit être strictement identique côté client (identity_token_service.dart).
function tokenRequestMessage(userId, ts) {
  return `streetphare-identity:${userId}:${ts}`;
}

function base64url(buf) {
  return Buffer.from(buf).toString('base64url');
}

/// Secret HMAC des jetons d'identité, dérivé de `JWT_SECRET` (pas de nouvelle
/// variable d'environnement obligatoire ; rotation de `JWT_SECRET` =
/// invalidation immédiate des jetons en circulation).
function tokenSecret() {
  return crypto
    .createHmac('sha256', config.jwtSecret)
    .update('streetphare:identity-token:v1')
    .digest();
}

/// Vérifie une signature Ed25519 (clé publique JWK OKP/Ed25519).
function verifyEd25519(publicKeyB64, message, signatureB64) {
  try {
    const key = crypto.createPublicKey({
      key: { kty: 'OKP', crv: 'Ed25519', x: publicKeyB64 },
      format: 'jwk',
    });
    const signature = Buffer.from(signatureB64, 'base64url');
    if (signature.length !== 64) return false;
    return crypto.verify(null, Buffer.from(message, 'utf8'), key, signature);
  } catch (_) {
    return false;
  }
}

class IdentityService {
  constructor() {
    /** @type {Record<string, {publicKey: string, createdAt: string, lastSeenAt: string}>} */
    this.identities = {};
    this._loaded = false;
  }

  /// Charge le fichier des identités (tolérant : fichier absent ou corrompu).
  load() {
    if (this._loaded) return;
    this._loaded = true;
    try {
      if (!fs.existsSync(IDENTITIES_PATH)) return;
      const raw = JSON.parse(fs.readFileSync(IDENTITIES_PATH, 'utf-8'));
      if (raw && typeof raw === 'object') this.identities = raw;
    } catch (e) {
      log('IDENTITY', `⚠ Fichier des identités illisible : ${e.message}`);
      this.identities = {};
    }
  }

  /// Écrit le fichier de façon atomique (fichier temporaire puis rename).
  save() {
    try {
      this.purgeIdle();
      const tmp = `${IDENTITIES_PATH}.tmp`;
      fs.writeFileSync(tmp, JSON.stringify(this.identities, null, 2), 'utf-8');
      fs.renameSync(tmp, IDENTITIES_PATH);
    } catch (e) {
      log('IDENTITY', `⚠ Écriture des identités impossible : ${e.message}`);
    }
  }

  /// Nombre d'identités connues (diagnostic / tests).
  count() {
    this.load();
    return Object.keys(this.identities).length;
  }

  /// Enregistre (ou confirme) la clé publique d'une identité.
  ///
  /// Retourne `{ ok, status, created?, error? }` :
  ///   - 201 : nouvelle identité ;
  ///   - 200 : même clé déjà enregistrée (idempotent) ;
  ///   - 409 : `userId` déjà lié à une AUTRE clé → usurpation refusée ;
  ///   - 400 : `userId` ou clé publique mal formés.
  register(userId, publicKeyB64) {
    this.load();
    if (typeof userId !== 'string' || !USER_ID_RE.test(userId)) {
      return { ok: false, status: 400, error: 'userId invalide' };
    }
    if (typeof publicKeyB64 !== 'string' || !PUBLIC_KEY_RE.test(publicKeyB64)) {
      return { ok: false, status: 400, error: 'Clé publique Ed25519 invalide (base64url, 32 octets)' };
    }

    const nowIso = new Date().toISOString();
    const existing = this.identities[userId];

    if (!existing) {
      this.identities[userId] = { publicKey: publicKeyB64, createdAt: nowIso, lastSeenAt: nowIso };
      this.save();
      log('IDENTITY', `Nouvelle identité enregistrée (${userId.slice(0, 6)}…)`);
      return { ok: true, status: 201, created: true };
    }

    if (existing.publicKey !== publicKeyB64) {
      log('IDENTITY', `⛔ Conflit de clé publique pour ${userId.slice(0, 6)}… — refusé`);
      return { ok: false, status: 409, error: 'Identité déjà enregistrée avec une autre clé' };
    }

    existing.lastSeenAt = nowIso;
    this.save();
    return { ok: true, status: 200, created: false };
  }

  /// Délivre un jeton d'identité contre une signature Ed25519 fraîche.
  ///
  /// Retourne `{ ok, status, token?, expiresAt?, error? }`.
  issueToken({ userId, ts, signature } = {}) {
    this.load();
    if (typeof userId !== 'string' || !USER_ID_RE.test(userId)) {
      return { ok: false, status: 400, error: 'userId invalide' };
    }
    const timestamp = Number(ts);
    if (!Number.isFinite(timestamp)) {
      return { ok: false, status: 400, error: 'ts requis (millisecondes epoch)' };
    }
    if (Math.abs(Date.now() - timestamp) > CLOCK_SKEW_MS) {
      return { ok: false, status: 401, error: 'Horodatage hors fenêtre (±5 min)' };
    }
    if (typeof signature !== 'string' || signature.length === 0) {
      return { ok: false, status: 400, error: 'signature requise' };
    }

    const entry = this.identities[userId];
    if (!entry) {
      return { ok: false, status: 404, error: 'Identité inconnue — enregistrez d\'abord la clé publique' };
    }

    const message = tokenRequestMessage(userId, timestamp);
    if (!verifyEd25519(entry.publicKey, message, signature)) {
      log('IDENTITY', `⛔ Signature d'identité invalide pour ${userId.slice(0, 6)}…`);
      return { ok: false, status: 401, error: 'Signature invalide' };
    }

    const iat = Date.now();
    const exp = iat + TOKEN_TTL_MS;
    const payloadB64 = base64url(JSON.stringify({ sub: userId, iat, exp }));
    const mac = base64url(crypto.createHmac('sha256', tokenSecret()).update(payloadB64).digest());

    entry.lastSeenAt = new Date(iat).toISOString();
    this.save();

    return {
      ok: true,
      status: 200,
      token: `${payloadB64}.${mac}`,
      expiresAt: new Date(exp).toISOString(),
    };
  }

  /// Vérifie un jeton d'identité. Retourne `{ sub, iat, exp }` ou `null`.
  verifyToken(token) {
    if (typeof token !== 'string') return null;
    const parts = token.split('.');
    if (parts.length !== 2) return null;
    const [payloadB64, mac] = parts;

    const expected = crypto.createHmac('sha256', tokenSecret()).update(payloadB64).digest();
    let provided;
    try {
      provided = Buffer.from(mac, 'base64url');
    } catch (_) {
      return null;
    }
    if (provided.length !== expected.length) return null;
    if (!crypto.timingSafeEqual(provided, expected)) return null;

    let payload;
    try {
      payload = JSON.parse(Buffer.from(payloadB64, 'base64url').toString('utf8'));
    } catch (_) {
      return null;
    }
    if (!payload || typeof payload.sub !== 'string' || !Number.isFinite(payload.exp)) return null;
    if (Date.now() > payload.exp) return null;
    return payload;
  }

  /// Purge les identités inactives depuis plus de [IDLE_TTL_MS] (RGPD).
  /// Retourne le nombre d'entrées supprimées.
  purgeIdle(nowMs = Date.now()) {
    let removed = 0;
    for (const [userId, entry] of Object.entries(this.identities)) {
      const seen = Date.parse(entry && entry.lastSeenAt);
      if (!Number.isFinite(seen) || nowMs - seen > IDLE_TTL_MS) {
        delete this.identities[userId];
        removed += 1;
      }
    }
    return removed;
  }
}

const identityService = new IdentityService();

module.exports = identityService;
module.exports.identityService = identityService;
module.exports.tokenRequestMessage = tokenRequestMessage;
module.exports.IDENTITIES_PATH = IDENTITIES_PATH;
module.exports.TOKEN_TTL_MS = TOKEN_TTL_MS;
module.exports.CLOCK_SKEW_MS = CLOCK_SKEW_MS;
