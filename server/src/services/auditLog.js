// server/src/services/auditLog.js
//
// Journal d'audit des actions d'administration (« qui a fait quoi, quand »).
//
// Toute requête MUTANTE (POST / PUT / PATCH / DELETE) passant par les routes
// d'administration (/api/admin/*, /api/auth/*, /api/streetmedic/*,
// /api/bug-reports*) est enregistrée dans `store.auditLog` (persisté dans
// `data/store.json`) avec : l'acteur (nom + rôle, ou « anonyme »), un libellé
// d'action lisible, la route normalisée, le code HTTP, la durée, l'IP et le
// corps de requête EXPURGÉ (mots de passe, jetons, clés…).
//
// Consultation : `GET /api/admin/audit-log` — réservé au SUPERADMIN
// (`requireOwner`, l'Admin Global n'y a pas accès) → onglet « 📜 Audit » de
// `/admin`. Chaque entrée est aussi diffusée en temps réel (`audit_log`).

const store = require('../store');
const { broadcast } = require('./broadcast');

// Méthodes « mutantes » tracées (les GET sont des lectures).
const MUTATING_METHODS = new Set(['POST', 'PUT', 'PATCH', 'DELETE']);

// Préfixes de routes couvertes par le journal.
const DEFAULT_PREFIXES = ['/api/admin', '/api/auth', '/api/streetmedic', '/api/bug-reports'];

// Clés dont la valeur ne doit JAMAIS être journalisée.
const SENSITIVE_KEY_RE =
  /(pass(word)?|token|secret|authorization|cookie|hash|key|jwt|signature|private|credential)/i;

const MAX_DETAIL_CHARS = 1200;
const MAX_STRING_CHARS = 300;

const log = (m) => console.log(`[AUDIT] ${m}`);

// ── Libellés lisibles des actions (route normalisée → texte français) ────
// Les routes non listées retombent sur « METHODE route ».
const ACTION_LABELS = [
  // Authentification
  [/^POST \/api\/auth\/login$/, 'Connexion administrateur'],
  [/^POST \/api\/auth\/change-password$/, 'Changement de mot de passe administrateur'],
  [/^POST \/api\/admin\/moderators\/login$/, 'Connexion modérateur'],
  // Modération des signalements
  [/^POST \/api\/admin\/reports\/:id\/validate$/, 'Validation d\'un signalement'],
  [/^POST \/api\/admin\/reports\/:id\/reject$/, 'Rejet d\'un signalement'],
  [/^DELETE \/api\/admin\/reports\/:id$/, 'Suppression d\'un signalement'],
  [/^POST \/api\/alerts\/:id\/verify$/, 'Vérification d\'un signalement'],
  [/^POST \/api\/alerts\/:id\/reject$/, 'Rejet d\'un signalement (API)'],
  [/^POST \/api\/alerts\/:id\/void$/, 'Annulation d\'un signalement (éclaireur)'],
  // Tchat / modération
  [/^POST \/api\/admin\/chat\/send$/, 'Message envoyé sur le tchat (admin)'],
  [/^DELETE \/api\/admin\/chat\/:id$/, 'Suppression d\'un message du tchat'],
  [/^POST \/api\/admin\/chat\/ban$/, 'Bannissement d\'un utilisateur du tchat'],
  [/^POST \/api\/admin\/chat\/unban$/, 'Débannissement d\'un utilisateur du tchat'],
  // Comptes
  [/^POST \/api\/admin\/moderators$/, 'Création d\'un modérateur'],
  [/^PUT \/api\/admin\/moderators\/:id$/, 'Modification d\'un modérateur'],
  [/^DELETE \/api\/admin\/moderators\/:id$/, 'Suppression d\'un modérateur'],
  [/^POST \/api\/admin\/admins$/, 'Création d\'un administrateur'],
  [/^PUT \/api\/admin\/admins\/:id$/, 'Modification d\'un administrateur'],
  [/^DELETE \/api\/admin\/admins\/:id$/, 'Suppression d\'un administrateur'],
  [/^POST \/api\/admin\/admins\/:id\/resend-confirmation$/, 'Renvoi de confirmation à un administrateur'],
  [/^POST \/api\/admin\/scouts$/, 'Création d\'un éclaireur'],
  [/^PUT \/api\/admin\/scouts\/:id$/, 'Modification d\'un éclaireur'],
  [/^DELETE \/api\/admin\/scouts\/:id$/, 'Suppression d\'un éclaireur'],
  [/^POST \/api\/admin\/event-admins$/, 'Création d\'un admin d\'événement'],
  [/^PUT \/api\/admin\/event-admins\/:id$/, 'Modification d\'un admin d\'événement'],
  [/^DELETE \/api\/admin\/event-admins\/:id$/, 'Suppression d\'un admin d\'événement'],
  // Configuration / géorepérage / street-medics
  [/^PUT \/api\/admin\/config$/, 'Modification de la configuration (dont kill switch)'],
  [/^POST \/api\/admin\/geofencing$/, 'Ajout d\'une zone de géorepérage'],
  [/^DELETE \/api\/admin\/geofencing\/:id$/, 'Suppression d\'une zone de géorepérage'],
  [/^POST \/api\/admin\/streetmedics\/.*\/authorize$/, 'Autorisation d\'un street-medic'],
  [/^POST \/api\/admin\/streetmedics\/.*\/revoke$/, 'Révocation d\'un street-medic'],
  [/^DELETE \/api\/admin\/streetmedics\/.*$/, 'Suppression d\'un street-medic'],
  [/^DELETE \/api\/admin\/streetmedic-missions\/:id$/, 'Suppression d\'une mission street-medic'],
  [/^POST \/api\/admin\/streetmedic-emergencies\/:id\/acknowledge$/, 'Acquittement d\'une urgence 112'],
  [/^DELETE \/api\/admin\/streetmedic-emergencies\/:id$/, 'Suppression d\'une urgence 112'],
  // Événements
  [/^POST \/api\/admin\/events$/, 'Création d\'un événement'],
  [/^PUT \/api\/admin\/events\/:code$/, 'Modification d\'un événement'],
  [/^DELETE \/api\/admin\/events\/:code$/, 'Suppression d\'un événement'],
  [/^POST \/api\/admin\/events\/:code\/close$/, 'Clôture d\'un événement'],
  [/^PUT \/api\/admin\/events\/:code\/route$/, 'Modification du trajet d\'un événement'],
  [/^POST \/api\/admin\/events\/:code\/points\/.*$/, 'Ajout d\'un point d\'événement'],
  [/^PUT \/api\/admin\/events\/:code\/points\/.*$/, 'Modification d\'un point d\'événement'],
  [/^DELETE \/api\/admin\/events\/:code\/points\/.*$/, 'Suppression d\'un point d\'événement'],
  [/^POST \/api\/admin\/events\/pending\/:id\/accept$/, 'Acceptation d\'un événement soumis'],
  [/^POST \/api\/admin\/events\/pending\/:id\/reject$/, 'Rejet d\'un événement soumis'],
  [/^DELETE \/api\/admin\/events\/pending\/:id$/, 'Suppression d\'un événement en attente'],
  // Rapports de bug
  [/^DELETE \/api\/bug-reports\/:id$/, 'Suppression d\'un rapport de bug'],
  [/^DELETE \/api\/bug-reports$/, 'Purge des rapports de bug'],
  // Simulation (outil de test)
  [/^POST \/api\/admin\/simulation\/purge$/, 'Simulation : purge des entités fictives'],
  [/^POST \/api\/admin\/simulation\/scenario$/, 'Simulation : injection d\'un scénario'],
  [/^POST \/api\/admin\/simulation\/gps\/.*$/, 'Simulation : pilotage du GPS virtuel'],
];

/// Libellé lisible pour une action (méthode + route normalisée).
function labelFor(method, route) {
  const key = `${method} ${route}`;
  for (const [re, label] of ACTION_LABELS) {
    if (re.test(key)) return label;
  }
  return key;
}

// ── Normalisation / expurgation ────────────────────────────────────────────

/// Remplace les identifiants variables par des marqueurs stables afin de
/// regrouper les actions (`/reports/<uuid>/validate` → `/reports/:id/validate`).
function normalizeRoute(pathname) {
  return String(pathname || '')
    .replace(/\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi, '/:id')
    .replace(/\/\d+(?=\/|$)/g, '/:n')
    .replace(/\/[0-9a-f]{12,}(?=\/|$)/gi, '/:id')
    .replace(/\/(?=[A-Z0-9]*[A-Z])[A-Z0-9]{5,}(?=\/|$)/g, '/:code');
}

/// Masque récursivement les champs sensibles et borne la taille.
function scrubValue(value, depth = 0) {
  if (value === null || value === undefined) return value;
  if (typeof value === 'string') {
    return value.length > MAX_STRING_CHARS ? `${value.slice(0, MAX_STRING_CHARS)}…` : value;
  }
  if (typeof value === 'number' || typeof value === 'boolean') return value;
  if (Array.isArray(value)) {
    if (depth >= 3) return `[${value.length} élément(s)]`;
    return value.slice(0, 20).map((v) => scrubValue(v, depth + 1));
  }
  if (typeof value === 'object') {
    if (depth >= 3) return '{…}';
    const out = {};
    for (const [k, v] of Object.entries(value)) {
      out[k] = SENSITIVE_KEY_RE.test(k) ? '***' : scrubValue(v, depth + 1);
    }
    return out;
  }
  return String(value);
}

/// Corps de requête expurgé, sérialisé et tronqué (ou `null` si vide).
function sanitizeBody(body) {
  if (!body || typeof body !== 'object') return null;
  try {
    const json = JSON.stringify(scrubValue(body));
    if (!json || json === '{}' || json === '[]') return null;
    return json.length > MAX_DETAIL_CHARS ? `${json.slice(0, MAX_DETAIL_CHARS)}…` : json;
  } catch (_) {
    return null;
  }
}

/// Détermine l'auteur de la requête (exploitant ou anonyme).
/// [responseRole] : rôle renvoyé par une route de connexion (`res.json({ role })`),
/// seul moyen de connaître le rôle d'un utilisateur qui vient de s'authentifier
/// (aucun `req.user` n'existe encore à ce stade).
function resolveActor(req, responseRole = null) {
  // `req.auditActor` peut être posé explicitement par une route.
  const explicit = req.auditActor;
  if (explicit && (explicit.username || explicit.role)) {
    return { username: explicit.username || 'inconnu', role: explicit.role || 'inconnu' };
  }
  if (req.user && req.user.role) {
    return { username: req.user.username || 'inconnu', role: req.user.role };
  }
  const attempted = req.body && (req.body.username || req.body.user || req.body.email);
  const username = (typeof attempted === 'string' && attempted.trim())
    ? attempted.trim().slice(0, 60)
    : 'anonyme';
  return { username, role: responseRole || 'anonyme' };
}

// ── Enregistrement ─────────────────────────────────────────────────────────

/// Enregistre une action dans le journal (store + diffusion temps réel).
function record(entry) {
  const saved = store.addAuditEntry(entry);
  try { broadcast('audit_log', { entry: saved }); } catch (_) {}
  log(`${saved.outcome === 'success' ? '✔' : '✖'} ${saved.actor.username} (${saved.actor.role}) — ${saved.action} [${saved.status}]`);
  return saved;
}

/// Middleware Express : journalise toute requête MUTANTE des préfixes couverts.
/// À monter APRÈS `express.json()` et AVANT les routeurs concernés.
function auditMiddleware(options = {}) {
  const prefixes = options.prefixes || DEFAULT_PREFIXES;
  return (req, res, next) => {
    if (!MUTATING_METHODS.has(req.method)) return next();

    const pathname = String(req.originalUrl || req.url || '').split('?')[0];
    const covered = prefixes.some((p) => pathname === p || pathname.startsWith(`${p}/`));
    if (!covered) return next();

    // Capturé AVANT les handlers : `req.body` peut être modifié ensuite.
    const details = sanitizeBody(req.body);
    const startedAt = Date.now();

    // Routes de connexion : le rôle n'est connu qu'au moment de la réponse
    // (`res.json({ success, token, role })`). On l'intercepte sans modifier le
    // comportement de la route.
    let responseRole = null;
    if (/\/login$/.test(pathname)) {
      const originalJson = res.json.bind(res);
      res.json = (body) => {
        if (body && typeof body === 'object' && typeof body.role === 'string') {
          responseRole = body.role;
        }
        return originalJson(body);
      };
    }

    res.on('finish', () => {
      try {
        const route = normalizeRoute(pathname);
        record({
          actor: resolveActor(req, responseRole),
          action: labelFor(req.method, route),
          route,
          method: req.method,
          path: pathname,
          status: res.statusCode,
          outcome: res.statusCode < 400 ? 'success' : 'failure',
          ip: req.ip || (req.socket && req.socket.remoteAddress) || null,
          durationMs: Date.now() - startedAt,
          details,
        });
      } catch (err) {
        // Le journal ne doit jamais casser une requête en cours.
        log(`⚠ Échec d'enregistrement : ${err.message}`);
      }
    });

    return next();
  };
}

module.exports = {
  MUTATING_METHODS,
  DEFAULT_PREFIXES,
  normalizeRoute,
  sanitizeBody,
  labelFor,
  record,
  auditMiddleware,
};
