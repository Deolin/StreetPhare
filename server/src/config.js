// server/src/config.js
// Configuration centralisée StreetPhare — Node.js v3.0
// Lit les variables d'environnement (.env) et expose des valeurs par défaut.

require('dotenv').config();

/// Convertit une variable d'environnement en booléen.
/// Toute valeur absente/vide retombe sur [dflt] ; `0`, `false`, `no`, `off`
/// (insensible à la casse) valent `false`, tout le reste vaut `true`.
const parseBool = (raw, dflt) => {
  if (raw === undefined || raw === null || String(raw).trim() === '') return dflt;
  return !['0', 'false', 'no', 'off'].includes(String(raw).trim().toLowerCase());
};

const config = {
  // ── Identité du serveur ─────────────────────────────────────────────
  serverType: process.env.SERVER_TYPE || 'PRIMARY', // PRIMARY | BACKUP
  host: process.env.SERVER_HOST || '0.0.0.0',
  port: parseInt(process.env.SERVER_PORT || '3000', 10),

  // ── Backup (écoute sur un port dédié) ──────────────────────────────
  // Utilisé uniquement quand SERVER_TYPE=BACKUP.
  backupHost: process.env.BACKUP_HOST || '127.0.0.1',
  backupPort: parseInt(process.env.BACKUP_PORT || '3001', 10),

  // ── Serveur partenaire ──────────────────────────────────────────────
  partnerUrl: process.env.PARTNER_URL || 'http://127.0.0.1:3001',


  // ── Chiffrement ─────────────────────────────────────────────────────
  // La clé maîtresse DOIT être fournie via la variable d'environnement
  // MASTER_KEY. En production, le serveur REFUSE de démarrer avec la
  // valeur par défaut (qui n'est qu'un placeholder de développement).
  masterKey: (() => {
    const key = process.env.MASTER_KEY;
    if (!key || key === 'streetphare-dev-key-change-in-production') {
      if (process.env.NODE_ENV === 'production') {
        console.error('╔══════════════════════════════════════════════════════╗');
        console.error('║  ERREUR FATALE : MASTER_KEY non configurée          ║');
        console.error('║  En production, définissez la variable              ║');
        console.error('║  d\'environnement MASTER_KEY avec une clé forte.     ║');
        console.error('║  Exemple : export MASTER_KEY="$(openssl rand -hex 32)"  ║');
        console.error('╚══════════════════════════════════════════════════════╝');
        process.exit(1);
      }
      console.warn('[CONFIG] ⚠ MASTER_KEY par défaut — développement uniquement.');
      return 'streetphare-dev-key-change-in-production';
    }
    return key;
  })(),

  // ── Consensus ───────────────────────────────────────────────────────
  consensusThreshold: parseInt(process.env.CONSENSUS_THRESHOLD || '3', 10),

  // ── Fusion des signalements identiques ──────────────────────────────
  // Deux signalements de MÊME type plus proches que ce rayon (en mètres)
  // sont fusionnés : le point existant est conservé et le vote incrémenté.
  mergeRadiusMeters: parseInt(process.env.MERGE_RADIUS_METERS || '10', 10),

  // ── Synchronisation ─────────────────────────────────────────────────
  syncIntervalSeconds: parseInt(process.env.SYNC_INTERVAL_SECONDS || '30', 10),

  // ── Authentification Admin (JWT + RBAC) ────────────────────────────
  // Secret JWT en HS256. En production, le serveur REFUSE de démarrer
  // avec la valeur par défaut.
  jwtSecret: (() => {
    const key = process.env.JWT_SECRET;
    if (!key || key === 'streetphare-jwt-secret-change-in-production') {
      if (process.env.NODE_ENV === 'production') {
        console.error('╔══════════════════════════════════════════════════════╗');
        console.error('║  ERREUR FATALE : JWT_SECRET non configurée          ║');
        console.error('║  En production, définissez la variable              ║');
        console.error('║  d\'environnement JWT_SECRET avec une clé forte.     ║');
        console.error('║  Exemple :                                          ║');
        console.error('║  export JWT_SECRET="$(openssl rand -hex 32)"        ║');
        console.error('╚══════════════════════════════════════════════════════╝');
        process.exit(1);
      }
      console.warn('[CONFIG] ⚠ JWT_SECRET par défaut — développement uniquement.');
      return 'streetphare-jwt-secret-change-in-production';
    }
    return key;
  })(),

  // Durée de validité des tokens JWT.
  jwtExpiresIn: process.env.JWT_EXPIRES_IN || '8h',

  // ── Jetons d'identité (citoyens, sans compte) ────────────────────────
  // Durée de validité d'un jeton d'identité éphémère délivré en échange
  // d'une signature Ed25519 (voir auth/identityService.js). Court : le
  // client en redemande un automatiquement avant expiration.
  identityTokenTtlMinutes: parseInt(process.env.IDENTITY_TOKEN_TTL_MINUTES || '120', 10),

  // Hash bcrypt du mot de passe administrateur.
  // En production, le serveur REFUSE de démarrer avec le placeholder.
  adminHash: (() => {
    const hash = process.env.ADMIN_HASH;
    const placeholder = '$2b$12$dev-placeholder-change-in-production-hash';
    if (!hash || hash === placeholder) {
      if (process.env.NODE_ENV === 'production') {
        console.error('╔══════════════════════════════════════════════════════╗');
        console.error('║  ERREUR FATALE : ADMIN_HASH non configurée          ║');
        console.error('║  En production, générez un hash bcrypt :            ║');
        console.error('║  node -e "require(\'bcryptjs\').hash(\'motdepasse\',   ║');
        console.error('║    12).then(h => console.log(h))"                   ║');
        console.error('╚══════════════════════════════════════════════════════╝');
        process.exit(1);
      }
      console.warn('[CONFIG] ⚠ ADMIN_HASH placeholder — développement uniquement.');
      return placeholder;
    }
    return hash;
  })(),

  // Identifiant admin (utilisé uniquement pour l'affichage du dashboard).
  adminUsername: process.env.ADMIN_USERNAME || 'admin',

  // ── Email (notifications, confirmations de comptes admins) ──────────
  // SMTP optionnel : si non configuré, les emails sont consignés dans
  // data/mail-outbox.log (mode dev/test sans serveur de messagerie).
  smtpHost: process.env.SMTP_HOST || '',
  smtpPort: parseInt(process.env.SMTP_PORT || '587', 10),
  smtpUser: process.env.SMTP_USER || '',
  smtpPass: process.env.SMTP_PASS || '',
  smtpFrom: process.env.SMTP_FROM || 'no-reply@streetphare.be',

  // Adresse de contact des administrateurs du site (notifications vitrine).
  contactEmail: process.env.CONTACT_EMAIL || 'contact@streetphare.be',

  // Base URL publique du serveur (utilisée pour générer les liens de
  // confirmation d'email envoyés aux administrateurs).
  publicBaseUrl: process.env.PUBLIC_BASE_URL || 'https://streetphare.ddns.net',

  // ── CORS ────────────────────────────────────────────────────────────
  // Origines NAVIGATEUR autorisées (liste blanche, séparées par des virgules).
  //
  // ⚠️ Ne PAS revenir à `origin: true` (qui reflète n'importe quelle origine
  // avec `credentials: true`) : n'importe quel site tiers pourrait alors
  // appeler l'API avec les cookies/identifiants d'un administrateur connecté
  // au dashboard. Les clients qui n'envoient pas d'en-tête `Origin`
  // (application Flutter mobile, WebSocket dart:io, serveur→serveur,
  // healthchecks) ne sont pas concernés par CORS et restent acceptés.
  //
  // Défauts : le serveur lui-même (dashboard admin), la vitrine
  // `streetphare.be` dont `create_event.html` poste directement sur
  // `/api/events/submit`, et l'APPLICATION WEB hébergée sur GitHub Pages
  // (`https://deolin.github.io/StreetPhare/`, publiée par
  // `.github/workflows/static.yml` — l'origine CORS est le couple
  // schéma+hôte+port, sans le chemin du dépôt). En développement,
  // localhost/127.0.0.1 sont autorisés en plus (cf. middleware/cors.js).
  corsAllowedOrigins: (
    process.env.CORS_ALLOWED_ORIGINS ||
    'https://streetphare.ddns.net,https://streetphare.be,https://www.streetphare.be,https://deolin.github.io'
  )
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean),

  // ── Kill switch applicatif (contrôle de version) ─────────────────────
  // Exposé par `GET /api/version/check` (voir src/services/versionCheck.js)
  // et consommé AU DÉMARRAGE par le client Flutter
  // (`lib/services/version_check_service.dart`) :
  //   - enabled     : coupe-circuit général — `false` désarme tout blocage ;
  //   - minRequired : version minimale acceptée (semver `X.Y.Z[-pre]`). Toute
  //                   version installée inférieure est bloquée par un dialogue
  //                   non fermable qui pousse vers `updateUrl` ;
  //   - updateUrl   : page ouverte par le bouton « Mettre à jour » ;
  //   - message     : texte libre affiché en complément du message standard.
  //
  // ⚠️ Par défaut `minRequired = 0.0.0` : le dispositif est ARMÉ mais ne bloque
  // aucune version publiée. L'administrateur le déclenche à chaud (sans
  // redémarrage) via `PUT /api/admin/config` → voir `runtimeConfig.js`.
  versionCheck: {
    enabled: parseBool(process.env.VERSION_CHECK_ENABLED, true),
    minRequired: process.env.MIN_REQUIRED_VERSION || '0.0.0',
    updateUrl:
      process.env.UPDATE_URL || 'https://github.com/Deolin/StreetPhare/releases',
    message: process.env.VERSION_CHECK_MESSAGE || '',
  },

  // ── Rate Limiting ──────────────────────────────────────────────────
  // Fenêtre de rate limiting (ms) pour toutes les routes publiques.
  rateLimitWindowMs: parseInt(process.env.RATE_LIMIT_WINDOW_MS || '900000', 10),
  // Nombre maximum de requêtes par IP dans la fenêtre.
  rateLimitMax: parseInt(process.env.RATE_LIMIT_MAX || '500', 10),
  // ── Plafond par IP (borne absolue, cf. middleware/rateLimits.js) ─────
  // Le quota « normal » est calculé PAR IDENTITÉ (userId/peerId fourni par le
  // client, équitable derrière un NAT). Pour qu'un script ne puisse pas
  // contourner ce quota en changeant d'identifiant à chaque requête, un
  // plafond supplémentaire PAR IP est appliqué : il vaut ce multiplicateur
  // fois le quota par identité. Défaut ×10 (inatteignable par un groupe
  // d'humains derrière une même IP, mais borne un script).
  rateLimitIpMultiplier: parseInt(process.env.RATE_LIMIT_IP_MULTIPLIER || '10', 10),

  // ── Rate limiting des tuiles de carte ───────────────────────────────
  // Les tuiles sont chargées en volume élevé (un simple panoramique
  // demande des dizaines de tuiles). On isole donc ce trafic des routes
  // API avec un budget PAR UTILISATEUR (IP réelle via X-Forwarded-For),
  // pour qu'aucun utilisateur n'épuise le quota des autres.
  tileRateLimitMax: parseInt(process.env.RATE_LIMIT_TILES_MAX || '4000', 10),

  // ── Routage dynamique mondial (tuiles OSM à la demande) ──────────────
  // Le serveur télécharge à la demande les données OSM (Overpass) des
  // tuiles couvrant l'itinéraire, construit leurs graphes (piéton +
  // voiture) et les conserve en cache jusqu'à 30 jours sans utilisation
  // avant de les supprimer (purge automatique horaire).
  routingTiles: {
    // Dossier de cache (défaut : server/data/tiles, déjà ignoré par git).
    cacheDir: process.env.ROUTING_TILE_CACHE_DIR || '',
    // Durée de rétention sans utilisation (jours).
    ttlDays: parseInt(process.env.ROUTING_TILE_TTL_DAYS || '30', 10),
    // Taille d'une tuile en degrés (0.1 ≈ 11 km N/S × 7 km E/O à 50°).
    sizeDeg: parseFloat(process.env.ROUTING_TILE_SIZE_DEG || '0.1'),
    // Nombre max de tuiles par itinéraire (au-delà : repli OSRM client).
    maxPerRoute: parseInt(process.env.ROUTING_MAX_TILES_PER_ROUTE || '6', 10),
    // Endpoints Overpass (séparés par des virgules, essayés dans l'ordre).
    overpassUrls: (
      process.env.ROUTING_OVERPASS_URLS ||
      'https://overpass-api.de/api/interpreter,https://overpass.kumi.systems/api/interpreter'
    )
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean),
    // Timeout d'un téléchargement de tuile (ms).
    fetchTimeoutMs: parseInt(process.env.ROUTING_TILE_FETCH_TIMEOUT_MS || '25000', 10),
  },

  // ── Logs ────────────────────────────────────────────────────────────
  // Dossier des logs : par défaut `../logs` (le dossier `logs/` à la
  // racine du projet), car le serveur est lancé depuis `server/` (cwd).
  // Surchargeable via la variable d'environnement LOG_DIR.
  logDir: process.env.LOG_DIR || '../logs',

  // ── TTL (en minutes) ────────────────────────────────────────────────
  ttls: {
    mobileDanger: 10,   // barrage, casseurs, danger mobile
    staticDanger: 1,    // policiers, autopompes, filtre statique
    panic: 2,           // panic individuel
    collectiveDanger: 10, // danger collectif
    pendingDisplayMinutes: 30, // signalement en attente de consensus (temps d'affichage)
    absoluteRgpd: 1440,  // 24h — limites RGPD absolue
  },

  // ── Panic aggrégation ───────────────────────────────────────────────
  panic: {
    proximityMeters: 50,     // 5 pings < 50m
    timeWindowMinutes: 2,    // en < 2 minutes
    threshold: 5,            // seuil de 5 pings
    autoZoneRadius: 100,     // rayon zone de danger auto-générée
  },

  // ── Seuil d'alerte de densité de foule (nombre minimum d'utilisateurs proches) ──
  crowdDensityThreshold: parseInt(process.env.CROWD_DENSITY_THRESHOLD || '25', 10),
  crowdDensityRadiusMeters: parseInt(process.env.CROWD_DENSITY_RADIUS_METERS || '50', 10),

  /// Retourne true si ce serveur est le PRIMARY.
  get isPrimary() { return this.serverType === 'PRIMARY'; },

  /// Retourne true si ce serveur est le BACKUP.
  get isBackup() { return this.serverType === 'BACKUP'; },

  /// Résumé de la configuration pour les logs.
  summary() {
    return `StreetPhare Server v3.0 — ${this.serverType} — :${this.port} — partner: ${this.partnerUrl}`;
  },
};

module.exports = config;