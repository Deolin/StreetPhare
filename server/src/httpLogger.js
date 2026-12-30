// server/src/httpLogger.js
//
// Journalisation HTTP commune aux serveurs PRIMARY et BACKUP.
//
// Centralise :
//   - le masquage des secrets présents dans l'URL (`?token=…`) avant
//     écriture dans les journaux ;
//   - le logger maison `[YYYY-MM-DD HH:mm:ss] [HTTP] REQ: METHOD /ROUTE - IP` ;
//   - le logger `morgan` horodaté `[hh:mm:ss - dd/MM]`.
//
// ⚠️ Pourquoi masquer : certaines routes transportent légitimement un jeton
// dans la query string :
//   - `/admin-ws?token=…` : handshake WebSocket (un navigateur ne peut pas
//     définir d'en-tête `Authorization` lors d'un `upgrade`) ;
//   - `/api/admin/confirm-email?token=…` : lien envoyé par e-mail.
// Sans masquage, ces jetons finissaient en clair dans `logs/primary-out.log`,
// dans la ligne `[UPGRADE]` de `primary.js` et dans les journaux d'accès Caddy.

const morgan = require('morgan');

/// Paramètres de query considérés comme secrets (valeur remplacée par `***`).
const SENSITIVE_QUERY_PARAMS = ['token'];

/// Remplace la valeur des paramètres sensibles d'une URL par `***`.
///
/// `redactUrl('/admin-ws?token=abc&x=1')` → `/admin-ws?token=***&x=1`
/// Le chemin, l'ordre et les autres paramètres sont conservés à l'identique.
function redactUrl(url) {
  if (typeof url !== 'string' || url.length === 0) return '';
  let out = url;
  for (const name of SENSITIVE_QUERY_PARAMS) {
    // `gi` : insensible à la casse (Token=, TOKEN=) et toutes occurrences.
    out = out.replace(new RegExp(`([?&]${name}=)[^&#]*`, 'gi'), '$1***');
  }
  return out;
}

/// Installe la journalisation HTTP (logger maison + morgan) sur [app].
///
/// Les deux serveurs (PRIMARY et BACKUP) partagent ainsi exactement le même
/// format de lignes, ce qui permet de corréler leurs journaux ; toutes les
/// URLs passent par [redactUrl].
///
/// [options.stream] : flux de destination des lignes `morgan` (par défaut
/// `process.stdout`, comme `morgan`). Surchargeable pour les tests.
function installHttpLogging(app, options = {}) {
  // Logger HTTP personnalisé
  // [YYYY-MM-DD HH:mm:ss] [HTTP] REQ: METHOD /ROUTE - IP: CLIENT
  app.use((req, res, next) => {
    const now = new Date();
    const ts = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')} `
      + `${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}:${String(now.getSeconds()).padStart(2, '0')}`;
    const ip = req.headers['x-forwarded-for'] || req.socket.remoteAddress || 'unknown';
    console.log(`[${ts}] [HTTP] REQ: ${req.method} ${redactUrl(req.originalUrl)} - IP: ${ip}`);
    next();
  });

  // Morgan avec horodatage personnalisé (logs HTTP détaillés).
  morgan.token('date-streetphare', () => {
    const now = new Date();
    const hh = String(now.getHours()).padStart(2, '0');
    const mm = String(now.getMinutes()).padStart(2, '0');
    const ss = String(now.getSeconds()).padStart(2, '0');
    const dd = String(now.getDate()).padStart(2, '0');
    const MM = String(now.getMonth() + 1).padStart(2, '0');
    return `[${hh}:${mm}:${ss} - ${dd}/${MM}]`;
  });
  // `:url-safe` reproduit `:url` (originalUrl, repli sur url) en masquant les jetons.
  morgan.token('url-safe', (req) => redactUrl(req.originalUrl || req.url || ''));

  app.use(morgan(
    ':date-streetphare - [HTTP] :method :url-safe :status - :response-time ms',
    options.stream ? { stream: options.stream } : undefined,
  ));
}

module.exports = {
  redactUrl,
  installHttpLogging,
  SENSITIVE_QUERY_PARAMS,
};
