// server/src/backup.js
// Serveur Miroir StreetPhare — Node.js v3.1 (HTTP — TLS terminé par Caddy)
//
// Rôle : BACKUP
//   - Écoute sur 127.0.0.1:3001 en HTTP (le TLS est terminé par Caddy).
//   - Reçoit les données répliquées du Primary (push + sync).
//   - Prend le relais automatiquement si le Primary est down.
//   - Sert l'interface d'administration (/admin) en cas de basculement.
//   - N'initie PAS de synchro sortante (rôle passif).

const express = require('express');
const cors = require('cors');
const helmet = require('helmet');
const { installHttpLogging, redactUrl } = require('./httpLogger');
const { log } = require('./logger');
const { buildCorsOptions } = require('./middleware/cors');
const { installBodyParsers } = require('./middleware/bodyParsers');
const { rateLimit } = require('express-rate-limit');
const path = require('path');
const { WebSocketServer } = require('ws');
const http = require('http');

const config = require('./config');
const store = require('./store');
const apiRoutes = require('./routes/api');
const { userKeyGenerator, createIpCeilingLimiter, IP_MULTIPLIER } = require('./middleware/rateLimits');
const adminRoutes = require('./routes/admin');
const streetmedicRoutes = require('./routes/streetmedic');
const identityRoutes = require('./routes/identity');
const simulationRoutes = require('./routes/simulation');
const { verifyWsToken } = require('./middleware/auth');
const { setAdminBroadcaster, setMeshBroadcaster, broadcast, broadcastToAll } = require('./services/broadcast');
const { routingEngine } = require('./services/routing');
const { tileRouting } = require('./services/tileRouting');
const { executeCommand } = require('./console');
const adminDashboard = require('./services/adminDashboard');
const { auditMiddleware } = require('./services/auditLog');

const app = express();

// ── Middlewares ──────────────────────────────────────────────────────────
app.use(helmet({
  contentSecurityPolicy: false,
  crossOriginEmbedderPolicy: false,
  // FIX 403 OSM : politique par défaut `no-referrer` → on transmet l'origine
  // comme Referer (recommandé par la politique des tuiles OSM).
  referrerPolicy: { policy: 'strict-origin-when-cross-origin' },
  // HSTS désactivé : Caddy gère le TLS et les en-têtes HSTS.
}));
// CORS : liste blanche d'origines navigateur (voir middleware/cors.js).
app.use(cors(buildCorsOptions()));

// Corps de requête : 256 Ko par défaut, 1 Mo sur les routes de rattrapage
// (voir middleware/bodyParsers.js ; 413 JSON au dépassement).
installBodyParsers(app);

// ── Trust Proxy — Récupère la vraie IP du client via X-Forwarded-For ──
app.set('trust proxy', 1);

// Journal d'audit des actions d'administration (voir services/auditLog.js).
app.use(auditMiddleware());

// ── Journalisation HTTP (logger maison + morgan), avec masquage des jetons ──
// Format et masquage partagés avec le serveur PRIMARY (voir src/httpLogger.js).
installHttpLogging(app);

// ── Rate Limiting — Protection anti-brute force sur toutes les routes ──
// Deux couches (cf. middleware/rateLimits.js) : quota par identité puis
// plafond par IP (borne absolue contre l'énumération d'identifiants).
const shouldSkipBackupRateLimit = (req) => {
  // Ne pas limiter les requêtes de synchronisation entre serveurs
  // ni les requêtes de sync client (sync-push, sync-check).
  if (req.path.startsWith('/api/sync')) return true;
  if (req.path === '/api/ping') return true;
  return false;
};

const RATE_LIMIT_MESSAGE = 'Trop de requêtes. Veuillez réessayer plus tard.';

const limiter = rateLimit({
  windowMs: config.rateLimitWindowMs,
  max: config.rateLimitMax,
  standardHeaders: true,
  legacyHeaders: false,
  // ── PER-USER ── quota PAR UTILISATEUR (identifiant éphémère, repli IP).
  keyGenerator: userKeyGenerator,
  message: {
    error: RATE_LIMIT_MESSAGE,
  },
  handler: (req, res, _next, options) => {
    log('RATELIMIT', `⛔ Limite atteinte — IP: ${req.ip} — ${req.method} ${redactUrl(req.originalUrl)}`);
    res.status(429).json({
      error: options.message.error,
      retryAfterMs: options.windowMs,
    });
  },
  skip: shouldSkipBackupRateLimit,
});
app.use(limiter);

const globalIpCeiling = createIpCeilingLimiter({
  windowMs: config.rateLimitWindowMs,
  limit: config.rateLimitMax * IP_MULTIPLIER,
  message: RATE_LIMIT_MESSAGE,
  code: 'IP_RATE_LIMITED',
  handler: (req, res, _next, options) => {
    log('RATELIMIT', `⛔ Plafond IP atteint — IP: ${req.ip} — ${req.method} ${redactUrl(req.originalUrl)}`);
    res.status(429).json({
      error: options.message.error,
      code: options.message.code,
      retryAfterMs: options.windowMs,
    });
  },
});
app.use(globalIpCeiling);

app.get(['/admin', '/admin/', '/admin/index.html'], adminDashboard.handler);
app.use('/admin', express.static(path.join(__dirname, '..', 'public', 'admin')));
app.use('/public', express.static(path.join(__dirname, '..', 'public')));
app.use('/api', apiRoutes);
app.use('/api/identity', identityRoutes);
app.use('/api/admin', adminRoutes);
app.use('/api/admin/simulation', simulationRoutes);
app.use('/api/streetmedic', streetmedicRoutes);

app.get('/', (req, res) => {
  res.json({
    name: 'StreetPhare Server',
    version: '3.1.0',
    role: 'BACKUP',
    tls: 'terminated-by-caddy',
    endpoints: {
      api: '/api',
      admin: '/admin',
      status: '/api/status',
      ping: '/api/ping',
    },
    sync: {
      partner: config.partnerUrl,
      lastSync: store.syncState.lastSyncAt,
    },
  });
});

// ── Création du serveur HTTP (TLS terminé par Caddy) ─────────────────
const server = http.createServer(app);

// ── WebSocket Mesh (miroir) ────────────────────────────────────────────────
const wss = new WebSocketServer({ server, path: '/mesh' });
const meshPingInterval = setInterval(() => {
  wss.clients.forEach((client) => {
    if (client.readyState === 1) {
      try { client.ping(); } catch (_) { /* ignore */ }
    }
  });
}, 30000);
wss.on('close', () => clearInterval(meshPingInterval));

wss.on('connection', (ws) => {
  store.meshClients.add(ws);
  log('MESH', `Client connecté (total: ${store.meshClients.size})`);
  try {
    ws.send(JSON.stringify({
      kind: 'welcome',
      server: 'StreetPhare-Backup',
      version: '3.1.0',
      tls: true, // TLS terminé par Caddy.
      ts: new Date().toISOString(),
    }));
  } catch (_) {}
  ws.on('message', (data) => {
    try {
      const msg = data.toString();
      log('MESH', `Message reçu: ${msg.substring(0, 200)}`);
      try {
        const parsed = JSON.parse(msg);
        store.recordPeerActivity(parsed.sender_id || parsed.peerId || parsed.id);
      } catch (_) {}
      store.meshClients.forEach(client => {
        if (client !== ws && client.readyState === 1) {
          try { client.send(msg); } catch (_) {}
        }
      });
    } catch (e) {
      log('MESH', `Erreur message: ${e.message}`);
    }
  });
  ws.on('close', () => {
    store.meshClients.delete(ws);
    log('MESH', `Client déconnecté (total: ${store.meshClients.size})`);
  });
  ws.on('error', (err) => log('MESH', `Erreur socket: ${err.message}`));
});

// ── WebSocket Admin (protégé par JWT) ─────────────────────────────────
const adminWss = new WebSocketServer({
  server,
  path: '/admin-ws',
  verifyClient: (info, cb) => {
    const reqUrl = info.req.url || '';
    try {
      const decoded = verifyWsToken(reqUrl);
      info.req.adminUser = decoded;
      cb(true);
    } catch (err) {
      log('ADMIN', `Tentative de connexion WebSocket admin rejetée : ${err.message}`);
      cb(false, 401, 'Unauthorized');
    }
  },
});

adminWss.on('connection', (ws, req) => {
  const adminUser = req.adminUser || { role: 'unknown' };

  store.adminClients.add(ws);
  log('ADMIN', `Admin authentifié (rôle=${adminUser.role}, total: ${store.adminClients.size})`);

  try {
    ws.send(JSON.stringify({
      type: 'admin_snapshot',
      role: adminUser.role,
      permissions: adminUser.permissions || [],
      alerts: store.getAllAlerts().map(a => ({ ...a, votes: a.votes || [] })),
      events: store.getAllEvents(),
      syncState: store.syncState,
      meshClients: store.meshClients.size,
      activePeers: store.getActivePeerCount(),
      // Comptage « mesh / pairs » : listes de pairs directes confirmées < 1 min.
      meshCount: store.getMeshCount(),
      peerCount: store.getReportedPeerCount(),
    }));
  } catch (e) {
    log('ADMIN', `Erreur envoi snapshot: ${e.message}`);
  }

  ws.on('message', (data) => {
    const msg = data.toString();
    log('ADMIN', `Message (${adminUser.role}): ${msg.substring(0, 200)}`);
    try {
      const parsed = JSON.parse(msg);
      if (parsed.type === 'console_cmd') {
        const output = executeCommand(parsed.cmd || '', { broadcastFn: broadcast });
        try { ws.send(JSON.stringify({ type: 'console_output', output })); } catch (_) {}
      }
    } catch (_) {}
  });

  ws.on('close', () => {
    store.adminClients.delete(ws);
    log('ADMIN', `Admin déconnecté (total: ${store.adminClients.size})`);
  });

  ws.on('error', (err) => log('ADMIN', `Erreur socket: ${err.message}`));
});

// ── Diffusion temps réel vers les clients admin ──────────────────────────
setAdminBroadcaster((type, payload = {}) => {
  const message = JSON.stringify({ type, ...payload });
  for (const client of adminWss.clients) {
    if (client.readyState === 1) {
      try { client.send(message); } catch (_) {}
    }
  }
});

// ── Diffusion temps réel vers les clients mesh (mobiles) ─────────────
setMeshBroadcaster((type, payload = {}) => {
  const message = JSON.stringify({ kind: type, ...payload });
  for (const client of wss.clients) {
    if (client.readyState === 1) {
      try { client.send(message); } catch (_) {}
    }
  }
});

// ── Flux temps réel : nouvelle alerte → broadcast aux admins ─────────────
store.on('alert_added', (alert) => {
  broadcastToAll('new_alert', { alert: { ...alert, votes: alert.votes || [] } });
});

// ── Métriques temps réel (widget de charge) ─────────────────────────────
setInterval(() => {
  broadcast('metrics', store.getMetrics());
}, 3000);

// ── Routage dynamique mondial : purge des tuiles inutilisées > 30 jours ──
try {
  routingEngine.load();
} catch (e) {
  log('ROUTING', `⚠ ${e.message}`);
}
try {
  tileRouting.startSweeper();
} catch (e) {
  log('ROUTING', `⚠ Purge des tuiles : ${e.message}`);
}

// ── Démarrage ───────────────────────────────────────────────────────────
// ── Garde-fous anti-crash : erreurs globales non gérées ──────────────
// (même mécanisme de résilience que primary.js)
//   - `uncaughtException`  : sauvegarde d'urgence + exit 1 → redémarrage
//                            automatique par PM2 / systemd.
//   - `unhandledRejection` : journalisation sans tuer le serveur.
process.on('uncaughtException', (err) => {
  log('FATAL', `Exception non gérée : ${err && err.message ? err.message : err}`);
  if (err && err.stack) console.error(err.stack);
  try { store.saveSync(); } catch (_) {}
  setTimeout(() => process.exit(1), 250);
});
process.on('unhandledRejection', (reason) => {
  const msg = reason && reason.message ? reason.message : String(reason);
  log('FATAL', `Promesse rejetée non gérée : ${msg}`);
  if (reason && reason.stack) console.error(reason.stack);
});

server.listen(config.backupPort, config.backupHost, () => {
  console.log('═══════════════════════════════════════════════');
  console.log(`  StreetPhare Server v3.1 — BACKUP (HTTP)`);
  console.log(`  Adresse : http://${config.backupHost}:${config.backupPort}`);
  console.log(`  Admin   : http://${config.backupHost}:${config.backupPort}/admin`);
  console.log(`  Mesh    : ws://${config.backupHost}:${config.backupPort}/mesh`);
  console.log(`  Primary : ${config.partnerUrl}`);
  console.log(`  TLS     : ✅ Terminé par Caddy (reverse-proxy)`);
  console.log('═══════════════════════════════════════════════');
});

module.exports = app;