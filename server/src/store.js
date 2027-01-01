// server/src/store.js
// Stockage avec persistance JSON automatique sur disque.
// 
// Mécanismes :
//   - Chargement de l'état depuis store.json au démarrage (si existant).
//   - Sauvegarde automatique après chaque mutation (addAlert, addEvent,
//     deleteAlert, addPanicPing, syncState) avec un throttle de 2 secondes.
//   - Corruption détectée → fallback sur état vide + sauvegarde propre.
//   - Les Sets (meshClients, adminClients) ne sont pas persistés (transitoires).
//   - Le fichier store.json est atomique : écriture dans un .tmp puis rename.

const fs = require('fs');
const path = require('path');
const config = require('./config');

// ── Log helper formaté [HH:MM:SS - DD/MM] ──────────────────────────────
const { log } = require('./logger');

/// Chemin du fichier de persistance (configurable, surchargeable par
/// `STORE_PATH` pour isoler les tests).
const STORE_PATH = config.storePath || process.env.STORE_PATH ||
  path.join(__dirname, '..', 'data', 'store.json');
const STORE_TMP_PATH = STORE_PATH + '.tmp';
const SAVE_DEBOUNCE_MS = 2000; // throttle d'écriture disque
const MEDIC_MISSION_TIMEOUT_MS = 30 * 1000; // délai de réponse street-medic
const PEER_WINDOW_MS = 5 * 60 * 1000; // fenêtre glissante du compteur de pairs (5 min)

// ── Comptage « mesh / pairs » du dashboard admin (listes de pairs directes) ──
// Chaque appareil déclare la liste des pairs auxquels il est DIRECTEMENT
// connecté (Bluetooth / Wi-Fi) via `POST /api/mesh/peers`. Une déclaration est
// « confirmée » pendant PEER_LIST_WINDOW_MS (1 min) :
//   * chaque LISTE de pairs dédoublonnée et confirmée < 1 min = 1 « mesh » ;
//   * chaque ID dédoublonné du réseau confirmé < 1 min = 1 « pair ».
const PEER_LIST_WINDOW_MS = 60 * 1000;     // fraîcheur d'une confirmation (1 min)
const MAX_PEER_LIST_LENGTH = 200;          // borne anti-abus d'une liste déclarée
const MAX_PEER_ID_LENGTH = 100;            // borne anti-abus d'un identifiant
// Plafond des rapports de bug conservés (mémoire ET fichier store.json) :
// les rapports sont persistants, seuls les plus anciens sont évincés au-delà.
const MAX_BUG_REPORTS = 1000;
// Plafond du journal d'audit (actions d'administration) — même principe.
const MAX_AUDIT_ENTRIES = 2000;

class Store {
  constructor() {
    this.alerts = [];
    this.events = [];
    this.panicPings = [];
    this.bugReports = [];
    this.auditLog = [];              // Journal d'audit (actions d'administration)
    this.streetmedics = [];          // Street-medics autorisés + position temps réel
    this.medicMissions = [];         // Missions d'intervention (appel → soin)
    this.medicMissionTimers = new Map(); // Timers de réponse (30 s) par mission
    this.meshMessages = [];      // Backlog de messages mesh (store-and-forward)
    this.meshSeq = 0;            // Curseur séquentiel global du log mesh
    this.meshClients = new Set();
    this.adminClients = new Set();
    this.peerActivity = new Map(); // peerId -> timestamp (ms) de dernière activité (transitoire)
    this.peerReports = new Map();  // reporterId -> { ids: string[], key, at } (listes de pairs directes, transitoire)
    this.bannedUsers = new Set();     // UUIDs d'émetteurs bannis (modération tchat)
    this.geofencingZones = [];        // Zones de géorepérage administrées
    this.tombstones = [];             // Tombstones (suppressions/rejets) pour sync différentielle
    this.userCurrentEvent = new Map(); // userId -> code de l'événement actuellement suivi par l'utilisateur
    this._listeners = {};             // Événements internes (alert_added, …)
    this._msgTimestamps = [];         // Timestamps des messages (taux msg/s)
    this.syncState = {
      lastSyncAt: null,
      lastSyncSuccess: false,
      partnerUrl: config.partnerUrl,
    };

    // Throttle d'écriture : timer unique, réinitialisé à chaque mutation.
    this._saveTimer = null;
    this._savePending = false;

    // Chargement initial depuis le disque.
    this._loadFromDisk();
  }

  // ═══════════════════════════════════════════════════════════════════════
  // ÉVÉNEMENTS INTERNES (flux temps réel)
  // ═══════════════════════════════════════════════════════════════════════

  on(event, fn) {
    (this._listeners[event] = this._listeners[event] || []).push(fn);
    return this;
  }

  emit(event, payload) {
    const fns = this._listeners[event] || [];
    for (const fn of fns) {
      try { fn(payload); } catch (_) {}
    }
  }

  // ═══════════════════════════════════════════════════════════════════════
  // PERSISTANCE DISQUE
  // ═══════════════════════════════════════════════════════════════════════

  _loadFromDisk() {
    try {
      if (!fs.existsSync(STORE_PATH)) {
        log('STORE', `Aucun fichier de persistance trouvé → état vide (${STORE_PATH})`);
        this._saveToDiskSync();
        return;
      }

      const raw = fs.readFileSync(STORE_PATH, 'utf-8');
      const data = JSON.parse(raw);

      if (!data || typeof data !== 'object') {
        throw new Error('Structure invalide');
      }

      if (Array.isArray(data.alerts)) this.alerts = data.alerts;
      if (Array.isArray(data.events)) this.events = data.events;
      if (Array.isArray(data.tombstones)) this.tombstones = data.tombstones;

      if (Array.isArray(data.panicPings)) {
        const cutoff = new Date(Date.now() - 5 * 60 * 1000);
        this.panicPings = data.panicPings.filter(
          p => p.timestamp && new Date(p.timestamp) > cutoff
        );
      }

      if (Array.isArray(data.meshMessages)) {
        this.meshMessages = data.meshMessages.slice(-5000);
      }

      if (typeof data.meshSeq === 'number') this.meshSeq = data.meshSeq;
      for (const m of this.meshMessages) {
        if (typeof m.seq === 'number' && m.seq > this.meshSeq) this.meshSeq = m.seq;
      }

      if (Array.isArray(data.bannedUsers)) {
        this.bannedUsers = new Set(data.bannedUsers);
      }

      if (Array.isArray(data.geofencingZones)) {
        this.geofencingZones = data.geofencingZones;
      }

      if (Array.isArray(data.streetmedics)) {
        this.streetmedics = data.streetmedics.filter(s => s && s.userId);
      }

      if (Array.isArray(data.medicMissions)) {
        this.medicMissions = data.medicMissions.filter(m => m && m.id);
      }

      // ⚠️ Persistance des rapports de bug : sans cette restauration, un
      // redémarrage les perdait définitivement (le fichier était relu sans
      // `bugReports`, puis réécrit sans eux).
      if (Array.isArray(data.bugReports)) {
        this.bugReports = data.bugReports
          .filter(r => r && r.id)
          .slice(-MAX_BUG_REPORTS);
      }

      // Journal d'audit : restauré comme le reste (traçabilité après redémarrage).
      if (Array.isArray(data.auditLog)) {
        this.auditLog = data.auditLog
          .filter(e => e && e.id && e.at)
          .slice(-MAX_AUDIT_ENTRIES);
      }

      if (data.syncState && typeof data.syncState === 'object') {
        this.syncState = {
          lastSyncAt: data.syncState.lastSyncAt || null,
          lastSyncSuccess: data.syncState.lastSyncSuccess || false,
          partnerUrl: data.syncState.partnerUrl || config.partnerUrl,
        };
      }

      log('STORE', `État chargé : ${this.alerts.length} alertes, ${this.events.length} événements, ${this.bugReports.length} rapports de bug, ${this.meshMessages.length} messages mesh`);
    } catch (err) {
      log('STORE', `⚠ Erreur chargement : ${err.message} → fallback état vide`);
      try { this._saveToDiskSync(); } catch (_) {}
    }
  }

  _saveToDiskSync() {
    const dir = path.dirname(STORE_PATH);
    if (!fs.existsSync(dir)) fs.mkdirSync(dir, { recursive: true });
    const data = this._serialize();
    fs.writeFileSync(STORE_TMP_PATH, JSON.stringify(data, null, 2), 'utf-8');
    fs.renameSync(STORE_TMP_PATH, STORE_PATH);
  }

  _scheduleSave() {
    this._savePending = true;
    if (this._saveTimer) return;
    this._saveTimer = setTimeout(() => {
      this._saveTimer = null;
      const wasPending = this._savePending;
      this._savePending = false;
      if (!wasPending) return;
      try {
        const dir = path.dirname(STORE_PATH);
        if (!fs.existsSync(dir)) fs.mkdirSync(dir, { recursive: true });
        const data = this._serialize();
        fs.writeFileSync(STORE_TMP_PATH, JSON.stringify(data, null, 2), 'utf-8');
        fs.renameSync(STORE_TMP_PATH, STORE_PATH);
      } catch (err) { log('STORE', `⚠ Erreur sauvegarde : ${err.message}`); }
    }, SAVE_DEBOUNCE_MS);
  }

  saveSync() {
    if (this._saveTimer) { clearTimeout(this._saveTimer); this._saveTimer = null; }
    this._savePending = false;
    try { this._saveToDiskSync(); log('STORE', `Sauvegarde forcée → ${STORE_PATH}`); return true; }
    catch (err) { log('STORE', `⚠ Échec sauvegarde forcée : ${err.message}`); return false; }
  }

  _serialize() {
    return {
      version: 1,
      savedAt: new Date().toISOString(),
      alerts: this.alerts.map(a => ({ ...a, votes: a.votes ? [...a.votes] : [] })),
      events: this.events,
      panicPings: this.panicPings,
      bugReports: this.bugReports.slice(-MAX_BUG_REPORTS),
      auditLog: this.auditLog.slice(-MAX_AUDIT_ENTRIES),
      meshMessages: this.meshMessages.slice(-1000),
      meshSeq: this.meshSeq,
      bannedUsers: [...this.bannedUsers],
      geofencingZones: this.geofencingZones,
      streetmedics: this.streetmedics,
      medicMissions: this.medicMissions,
      tombstones: this.tombstones.slice(-5000),
      syncState: { ...this.syncState },
    };
  }

  // ═══════════════════════════════════════════════════════════════════════
  // ALERTES
  // ═══════════════════════════════════════════════════════════════════════

  /// Fait passer le statut d'un signalement à `validated` dès que le
  /// consensus est atteint (≥ `consensusThreshold` votes distincts ou
  /// validation éclaireur/admin). Ne ressuscite jamais un signalement
  /// `rejected` / `voided` / `tombstone`.
  ///
  /// Retourne `true` si le statut vient de passer à `validated`.
  promoteIfConsensus(alert) {
    if (!alert) return false;
    if (alert.status === 'rejected' ||
        alert.status === 'voided' ||
        alert.status === 'tombstone') {
      return false;
    }
    const votes = Array.isArray(alert.votes) ? alert.votes.length : 0;
    const reached = Boolean(alert.scoutValidated) ||
      votes >= config.consensusThreshold;
    if (reached && alert.status !== 'validated') {
      const nowIso = new Date().toISOString();
      alert.status = 'validated';
      alert.validatedAt = nowIso;
      alert.updatedAt = nowIso;
      return true;
    }
    return false;
  }

  addAlert(alert) {
    // Filtrage anti-faux-positif sur la densité : ignore les rapports de densité
    // sous le seuil de foule configuré (ex: 25 utilisateurs minimum).
    if (alert && alert.type === 'density') {
      const dv = Number(alert.density_value ?? alert.densityValue ?? 0);
      const minDensity = config.crowdDensityThreshold || 25;
      if (dv < minDensity) {
        return alert;
      }
    }
    const nowIso = new Date().toISOString();
    const existing = this.alerts.find(a => a.id === alert.id);
    if (existing) {
      if (alert.votes && alert.votes.length > 0) {
        if (!existing.votes) existing.votes = [];
        const newVotes = alert.votes.filter(v => !existing.votes.includes(v));
        if (newVotes.length > 0) {
          existing.votes.push(...newVotes);
          existing.lastVoteAt = nowIso;
        }
      }
      // Propagation des champs mutables lors de la réplication
      // Primary ↔ Backup : le statut (validé/rejeté) doit être
      // synchronisé, pas seulement les votes. En revanche, un statut DÉJÀ
      // terminal (validated/rejected/voided/tombstone) n'est jamais
      // rétrogradé par une copie locale obsolète (`pending`/`active`).
      if (alert.status !== undefined) {
        const incoming = alert.status;
        const terminal = existing.status === 'validated' ||
          existing.status === 'rejected' ||
          existing.status === 'voided' ||
          existing.status === 'tombstone';
        const escalated = incoming === 'validated' ||
          incoming === 'rejected' ||
          incoming === 'voided' ||
          incoming === 'tombstone';
        if (!terminal || escalated) existing.status = incoming;
      }
      if (alert.type !== undefined) existing.type = alert.type;
      if (alert.lat !== undefined) existing.lat = alert.lat;
      if (alert.lng !== undefined) existing.lng = alert.lng;
      if (alert.description !== undefined) existing.description = alert.description;
      if (alert.eventId !== undefined) existing.eventId = alert.eventId;
      if (alert.scoutValidated !== undefined) existing.scoutValidated = alert.scoutValidated;
      if (alert.voidedBy !== undefined) existing.voidedBy = alert.voidedBy;
      if (alert.voidedAt !== undefined) existing.voidedAt = alert.voidedAt;
      if (alert.lastVoteAt !== undefined) {
        // `lastVoteAt` est l'ancre de la fenêtre d'affichage : on ne la
        // fait jamais reculer (réplication tardive d'une copie obsolète).
        const incomingVoteTs = new Date(alert.lastVoteAt).getTime();
        const existingVoteTs = existing.lastVoteAt
          ? new Date(existing.lastVoteAt).getTime()
          : 0;
        if (!isNaN(incomingVoteTs) && incomingVoteTs > existingVoteTs) {
          existing.lastVoteAt = alert.lastVoteAt;
        }
      }
      if (alert.downvotes !== undefined) existing.downvotes = alert.downvotes;
      // Consensus atteint par la fusion des votes → validation automatique.
      this.promoteIfConsensus(existing);
      existing.updatedAt = nowIso;
      this._scheduleSave();
      return existing;
    }
    const stored = {
      ...alert,
      downvotes: Array.isArray(alert.downvotes) ? alert.downvotes : [],
      createdAt: alert.createdAt || nowIso,
      lastVoteAt: alert.lastVoteAt || alert.createdAt || nowIso,
      updatedAt: nowIso,
    };
    if (!stored.status) stored.status = 'pending';
    this.promoteIfConsensus(stored);
    this.alerts.push(stored);
    this._scheduleSave();
    this.emit('alert_added', stored);
    return stored;
  }

  /// Fusionne un signalement dans une alerte existante de MÊME type et proche
  /// (anti-doublons : deux signalements identiques trop proches sont fusionnés
  /// et le vote est incrémenté au lieu de créer un doublon).
  ///
  /// Retourne l'alerte existante si une fusion a eu lieu, sinon `null`.
  mergeNearbyIdentical(alert, radiusMeters) {
    const r = radiusMeters || config.mergeRadiusMeters || 10;
    if (alert.lat == null || alert.lng == null || !alert.type) return null;

    const target = this.alerts.find(a => {
      if (!a || a.id === alert.id) return false;
      if (a.status === 'rejected') return false;
      if (a.type !== alert.type) return false;
      if (a.lat == null || a.lng == null) return false;
      return this._haversine(alert.lat, alert.lng, a.lat, a.lng) <= r;
    });
    if (!target) return null;

    // ── Recentrage au centre (centroïde) des deux signalements ─────────
    // Le signalement fusionné est déplacé au milieu des deux points pour
    // refléter au mieux la position réelle du danger.
    target.lat = (Number(target.lat) + Number(alert.lat)) / 2;
    target.lng = (Number(target.lng) + Number(alert.lng)) / 2;

    const incoming = Array.isArray(alert.votes) ? alert.votes : [];
    if (!Array.isArray(target.votes)) target.votes = [];
    for (const v of incoming) {
      if (!target.votes.includes(v)) target.votes.push(v);
    }
    const nowIso = new Date().toISOString();
    // Validation automatique dès que la fusion atteint le seuil de consensus.
    this.promoteIfConsensus(target);
    target.lastVoteAt = nowIso;
    target.updatedAt = nowIso;
    // Tombstone le signalement absorbé : les clients supprimeront leur copie
    // locale (deux utilisateurs ont signalé la même chose → un seul point).
    this._addTombstone(alert.id, 'merged');
    this._scheduleSave();
    log('ALERT', `Fusion ${alert.type} (${alert.id}) → ${target.id} (${target.votes.length} votes)`);
    return target;
  }

  /// Détecte les signalements actifs/validés situés au même endroit (≤ radiusMeters)
  /// mais d'un type DIFFÉRENT / CONTRADICTOIRE (`a.type !== alert.type`).
  findContradictoryNearby(alert, radiusMeters) {
    const r = radiusMeters || config.mergeRadiusMeters || 10;
    if (alert.lat == null || alert.lng == null || !alert.type) return [];

    return this.alerts.filter(a => {
      if (!a || a.id === alert.id) return false;
      if (a.status === 'rejected' || a.status === 'voided' || a.status === 'tombstone') return false;
      if (this.alertNetScore(a) < 0) return false;
      if (a.type === alert.type) return false;
      if (a.lat == null || a.lng == null) return false;
      return this._haversine(alert.lat, alert.lng, a.lat, a.lng) <= r;
    });
  }

  /// Retourne les signalements actifs/validés qui n'ont reçu aucun vote/confirmation
  /// depuis au moins `inactivityMs` (par défaut 5 minutes) et qui n'ont pas déjà
  /// fait l'objet d'une demande de validation dynamique depuis `cooldownMs`.
  getStaleAlertsForValidation(inactivityMs = 5 * 60 * 1000, cooldownMs = 5 * 60 * 1000) {
    const now = Date.now();
    const results = [];
    for (const a of this.alerts) {
      if (!a || a.status === 'rejected' || a.status === 'voided' || a.status === 'tombstone') continue;
      if (this.alertNetScore(a) < 0) continue;
      const ageMinutes = (now - new Date(a.createdAt).getTime()) / 60000;
      if (ageMinutes > config.ttls.absoluteRgpd) continue;
      // Expiration par type (même logique que getActiveAlerts) : ne jamais
      // solliciter de confirmation pour un signalement déjà expiré. Le TTL
      // repart de la dernière confirmation (`lastVoteAt`).
      const staleMaxAge = this.ttlMinutesForType(a.type);
      if (this.alertDisplayAgeMinutes(a, new Date(now)) > staleMaxAge) continue;

      const lastVoteTs = new Date(a.lastVoteAt || a.updatedAt || a.createdAt).getTime();
      if (isNaN(lastVoteTs) || (now - lastVoteTs) < inactivityMs) continue;

      const lastReqTs = a.validationRequestedAt ? new Date(a.validationRequestedAt).getTime() : 0;
      if (lastReqTs && (now - lastReqTs) < cooldownMs) continue;

      results.push(a);
    }
    return results;
  }

  /// Enregistre la réponse d'un utilisateur proche à une demande de validation :
  ///   - `isConfirmed === true`  : ajoute un vote positif et rafraîchit `lastVoteAt`.
  ///   - `isConfirmed === false` : ajoute une infirmation (`downvotes`). Si le
  ///     signalement est infirmé majoritairement ou atteint ≥ 2 infirmations,
  ///     il est purgé (`status = 'rejected'` + tombstone).
  recordValidationVote(id, userId, isConfirmed) {
    const alert = this.alerts.find(a => a.id === id);
    if (!alert) return null;
    if (alert.status === 'rejected' || alert.status === 'voided' || alert.status === 'tombstone') {
      return { alert, purged: true, validated: false };
    }

    const uid = String(userId || 'anonymous');
    const nowIso = new Date().toISOString();
    if (!Array.isArray(alert.votes)) alert.votes = [];
    if (!Array.isArray(alert.downvotes)) alert.downvotes = [];

    if (isConfirmed) {
      alert.downvotes = alert.downvotes.filter(u => u !== uid);
      if (!alert.votes.includes(uid)) {
        alert.votes.push(uid);
      }
      alert.lastVoteAt = nowIso;
      alert.updatedAt = nowIso;
      // Promotion automatique à `validated` dès le seuil de consensus
      // (quel que soit le statut initial : pending, active…).
      this.promoteIfConsensus(alert);
      const validated = alert.scoutValidated || alert.status === 'validated' ||
        alert.votes.length >= config.consensusThreshold;
      this._scheduleSave();
      return {
        alert,
        purged: false,
        validated,
        votesCount: alert.votes.length,
        downvotesCount: alert.downvotes.length,
      };
    } else {
      alert.votes = alert.votes.filter(u => u !== uid);
      if (!alert.downvotes.includes(uid)) {
        alert.downvotes.push(uid);
      }
      alert.lastVoteAt = nowIso;
      alert.updatedAt = nowIso;

      // Purge automatique : score net <= 0 (downvotes >= votes) -> tombstone.
      const netScore = this.alertNetScore(alert);
      const shouldPurge = netScore <= 0;
      if (shouldPurge) {
        alert.status = 'rejected';
        alert.purgedReason = 'community_refuted';
        this._addTombstone(alert.id, 'rejected');
      }
      this._scheduleSave();
      return {
        alert,
        purged: shouldPurge,
        validated: false,
        votesCount: alert.votes.length,
        downvotesCount: alert.downvotes.length,
      };
    }
  }

  /// Score net d'un signalement = votes positifs - votes négatifs.
  /// Un score négatif signifie que la communauté a infirmé le danger :
  /// le signalement doit alors être tombstoné et ne plus solliciter de validation.
  alertNetScore(alert) {
    const up = Array.isArray(alert.votes) ? alert.votes.length : 0;
    const down = Array.isArray(alert.downvotes) ? alert.downvotes.length : 0;
    return up - down;
  }

  /// Instant de DÉPART de la fenêtre d'affichage d'un signalement (ms epoch).
  ///
  /// Par défaut `createdAt`, repoussé à `lastVoteAt` (date de la dernière
  /// confirmation positive) dès qu'une confirmation a été enregistrée :
  /// une confirmation « reset » donc le temps d'apparition du signalement.
  /// La valeur ne recule jamais (`max`), même si une réplication tardive
  /// apporte un `lastVoteAt` plus ancien.
  alertDisplayOriginMs(alert) {
    if (!alert) return 0;
    const created = new Date(alert.createdAt).getTime();
    const lastVote = alert.lastVoteAt ? new Date(alert.lastVoteAt).getTime() : 0;
    const safeCreated = isNaN(created) ? 0 : created;
    const safeVote = isNaN(lastVote) ? 0 : lastVote;
    return Math.max(safeCreated, safeVote);
  }

  /// Âge (en minutes) de la fenêtre d'affichage courante : temps écoulé
  /// depuis la dernière confirmation, ou depuis la création si le
  /// signalement n'a jamais été confirmé.
  alertDisplayAgeMinutes(alert, now = new Date()) {
    return (now.getTime() - this.alertDisplayOriginMs(alert)) / 60000;
  }

  /// TTL métier (en minutes) applicable à un type de signalement.
  ttlMinutesForType(type) {
    const ttls = { mobile_danger: config.ttls.mobileDanger, police: config.ttls.staticDanger, fire_truck: config.ttls.staticDanger, filter: config.ttls.staticDanger, panic: config.ttls.panic, collective_danger: config.ttls.collectiveDanger, tear_gas: config.ttls.mobileDanger };
    return ttls[type] || config.ttls.mobileDanger;
  }

  getActiveAlerts() {
    const now = new Date();
    const minDensity = config.crowdDensityThreshold || 25;
    return this.alerts.filter(a => {
      if (a.status === 'rejected' || a.status === 'voided' || a.status === 'tombstone') return false;
      if (this.alertNetScore(a) < 0) return false;
      if (a.type === 'density') {
        const dv = Number(a.density_value ?? a.densityValue ?? 0);
        if (dv < minDensity) return false;
      }
      // Limite RGPD absolue : toujours comptée depuis la création.
      const ageMinutes = (now - new Date(a.createdAt)) / 60000;
      if (ageMinutes > config.ttls.absoluteRgpd) return false;
      // TTL métier : compté depuis la dernière confirmation (ou la création).
      const maxAge = this.ttlMinutesForType(a.type);
      if (this.alertDisplayAgeMinutes(a, now) > maxAge) return false;
      if (a.scoutValidated || a.status === 'validated') return true;
      return (a.votes?.length || 0) >= config.consensusThreshold;
    });
  }

  getAllAlerts() { return this.alerts; }

  deleteAlert(id) {
    const idx = this.alerts.findIndex(a => a.id === id);
    if (idx !== -1) {
      this.alerts.splice(idx, 1);
      this._addTombstone(id, 'deleted');
      this._scheduleSave();
      return true;
    }
    return false;
  }

  /// Enregistre un tombstone (suppression/rejet) pour la sync différentielle.
  /// Permet aux clients déconnectés de supprimer localement les alertes
  /// retirées côté serveur, même s'ils ont manqué le broadcast temps réel.
  _addTombstone(id, reason) {
    const now = Date.now();
    this.tombstones.push({ id, reason, deletedAt: new Date(now).toISOString() });
    // Nettoyage : tombstones > 60 jours, puis cap à 5000 entrées.
    const cutoff = now - 60 * 24 * 60 * 60 * 1000;
    this.tombstones = this.tombstones
      .filter(t => new Date(t.deletedAt).getTime() > cutoff)
      .slice(-5000);
  }

  /// Retourne les tombstones postérieurs à [since].
  getTombstonesSince(since) {
    if (!since) return [];
    const sinceDate = new Date(since);
    return this.tombstones.filter(t => new Date(t.deletedAt) > sinceDate);
  }

  /// Applique un tombstone reçu d'un serveur partenaire (Primary → Backup).
  /// Le tombstone est TOUJOURS enregistré (même si l'alerte n'existe pas
  /// localement) afin que les clients du Backup suppriment aussi l'alerte.
  applyTombstone(id, reason) {
    if (reason === 'rejected') {
      const alert = this.alerts.find(a => a.id === id);
      if (alert) {
        alert.status = 'rejected';
        alert.updatedAt = new Date().toISOString();
      }
    } else {
      const idx = this.alerts.findIndex(a => a.id === id);
      if (idx !== -1) this.alerts.splice(idx, 1);
    }
    this._addTombstone(id, reason || 'deleted');
    this._scheduleSave();
    return true;
  }

  /// Vérifie si un id a un tombstone (suppression/rejet enregistré).
  isTombstoned(id) {
    return this.tombstones.some(t => t.id === id);
  }

  // ═══════════════════════════════════════════════════════════════════════
  // ÉVÉNEMENTS
  // ═══════════════════════════════════════════════════════════════════════

  addEvent(event) {
    const existing = this.events.find(e => e.code === event.code);
    if (existing) { Object.assign(existing, event); this._scheduleSave(); return existing; }
    this.events.push(event); this._scheduleSave(); return event;
  }

  getEventByCode(code) { return this.events.find(e => e.code === code.toUpperCase()); }

  getAllEvents() { return this.events; }

  /// Met à jour (partiellement) un événement existant identifié par son code.
  /// Retourne l'événement mis à jour ou `null` si le code est inconnu.
  updateEvent(code, patch) {
    const existing = this.getEventByCode(code);
    if (!existing) return null;
    Object.assign(existing, patch, { code: existing.code });
    this._scheduleSave();
    return existing;
  }

  /// Supprime un événement identifié par son code.
  /// Retourne `true` si l'événement a été supprimé, `false` s'il est inconnu.
  removeEvent(code) {
    const idx = this.events.findIndex(e => e.code === String(code || '').toUpperCase());
    if (idx === -1) return false;
    this.events.splice(idx, 1);
    this._scheduleSave();
    return true;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // SUIVI UTILISATEUR -> ÉVÉNEMENT (cycle de vie des signalements)
  // ═══════════════════════════════════════════════════════════════════════

  /// Enregistre l'événement actuellement suivi par un utilisateur.
  setUserCurrentEvent(userId, eventCode) {
    if (!userId || !eventCode) return false;
    this.userCurrentEvent.set(String(userId), String(eventCode).toUpperCase());
    this._scheduleSave();
    return true;
  }

  /// Retourne le code de l'événement suivi par [userId], ou `undefined`.
  getUserCurrentEvent(userId) {
    return this.userCurrentEvent.get(String(userId));
  }

  /// Supprime le suivi de l'utilisateur (déconnexion / changement d'événement).
  removeUserCurrentEvent(userId) {
    const had = this.userCurrentEvent.has(String(userId));
    this.userCurrentEvent.delete(String(userId));
    if (had) this._scheduleSave();
    return had;
  }

  /// Applique un statut "tombstone" (suppression logique) à tous les
  /// signalements actifs rattachés à [eventCode].
  /// Retourne { alertIds: [...], count }.
  tombstoneEvent(eventCode) {
    const code = String(eventCode || '').toUpperCase();
    const alertIds = [];
    for (const alert of this.alerts) {
      if (
        alert.eventId === code &&
        alert.status !== 'tombstone' &&
        alert.status !== 'rejected' &&
        alert.status !== 'voided'
      ) {
        alert.status = 'tombstone';
        alert.updatedAt = new Date().toISOString();
        this._addTombstone(alert.id, 'tombstone');
        alertIds.push(alert.id);
      }
    }
    if (alertIds.length) this._scheduleSave();
    return { alertIds, count: alertIds.length };
  }

  /// Clôture un événement et applique le tombstone à ses signalements actifs.
  /// Retourne l'événement modifié ou `null` s'il est inconnu.
  closeEvent(eventCode) {
    const event = this.getEventByCode(eventCode);
    if (!event) return null;
    event.status = 'closed';
    event.updatedAt = new Date().toISOString();
    this.tombstoneEvent(event.code);
    this._scheduleSave();
    return event;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // PANIC
  // ═══════════════════════════════════════════════════════════════════════

  addPanicPing(ping) {
    this.panicPings.push({ ...ping, timestamp: ping.timestamp || new Date().toISOString() });
    const cutoff = new Date(Date.now() - 5 * 60 * 1000);
    this.panicPings = this.panicPings.filter(p => new Date(p.timestamp) > cutoff);
    this._scheduleSave();
    return this.checkPanicAggregation(ping.lat, ping.lng);
  }

  checkPanicAggregation(lat, lng) {
    const windowMs = config.panic.timeWindowMinutes * 60 * 1000;
    const cutoff = new Date(Date.now() - windowMs);
    const radius = config.panic.proximityMeters;
    const nearby = this.panicPings.filter(p => { if (new Date(p.timestamp) < cutoff) return false; const dist = this._haversine(lat, lng, p.lat, p.lng); return dist <= radius; });
    if (nearby.length >= config.panic.threshold) {
      return { aggregated: true, count: nearby.length, lat, lng, radius: config.panic.autoZoneRadius, type: 'collective_danger', description: `Zone de danger collectif — ${nearby.length} pings PANIC agrégés` };
    }
    return { aggregated: false, count: nearby.length };
  }

  // ═══════════════════════════════════════════════════════════════════════
  // MESH MESSAGES (Store-and-Forward pour clients 5G / isolés)
  // ═══════════════════════════════════════════════════════════════════════

  addMeshMessage(payload) {
    const kind = payload.kind || 'mesh';
    // ── Messages de « bruit » éphémères : relayés en direct mais JAMAIS
    // persistés dans le backlog store-and-forward ────────────────────────
    // Pings de présence (toutes les 15 s/appareil), ACKs applicatifs, gossip
    // et demandes de payloads saturaient le backlog (welcome limité à 50
    // messages) et en évincaient les vrais messages chat/alertes, empêchant
    // le rattrapage des messages manqués pendant une déconnexion.
    const ephemeralKinds = new Set([
      'ping', 'ack', 'gossip', 'alert_request', 'sync_from',
    ]);
    if (ephemeralKinds.has(kind)) {
      this.recordPeerActivity(payload.sender_id || 'unknown');
      this._msgTimestamps.push(Date.now());
      if (this._msgTimestamps.length > 1000) {
        this._msgTimestamps = this._msgTimestamps.slice(-1000);
      }
      return null;
    }
    const msg = {
      id: require('uuid').v4(),
      seq: ++this.meshSeq,
      kind,
      data: payload.data || payload,
      receivedAt: new Date().toISOString(),
      senderId: payload.sender_id || 'unknown',
    };
    if (payload.simulated) msg.simulated = true;
    this.recordPeerActivity(msg.senderId);
    this.meshMessages.push(msg);
    if (this.meshMessages.length > 5000) this.meshMessages = this.meshMessages.slice(-5000);
    this._msgTimestamps.push(Date.now());
    if (this._msgTimestamps.length > 1000) this._msgTimestamps = this._msgTimestamps.slice(-1000);
    this._scheduleSave();
    log('MESH', `Message backlog #${msg.id} enregistré (total: ${this.meshMessages.length})`);
    return msg;
  }

  getMeshMessagesSince(sinceIso) {
    if (!sinceIso) return this.meshMessages.slice(-1000);
    const since = new Date(sinceIso);
    if (isNaN(since.getTime())) return [];
    return this.meshMessages.filter(m => new Date(m.receivedAt) > since);
  }

  /// Messages mesh dont le `seq` est strictement supérieur à [afterSeq].
  /// Curseur idempotent, insensible aux dérives d'horloge (rattrapage delta).
  getMeshMessagesSinceSeq(afterSeq) {
    if (typeof afterSeq !== 'number' || isNaN(afterSeq)) {
      return this.meshMessages.slice(-1000);
    }
    return this.meshMessages.filter(m => typeof m.seq === 'number' && m.seq > afterSeq);
  }

  purgeExpiredMeshMessages() {
    const cutoff = new Date(Date.now() - 48 * 60 * 60 * 1000);
    const before = this.meshMessages.length;
    this.meshMessages = this.meshMessages.filter(m => new Date(m.receivedAt) > cutoff);
    const removed = before - this.meshMessages.length;
    if (removed > 0) { this._scheduleSave(); log('MESH', `Purge backlog : ${removed} messages > 48h`); }
  }

  // ═══════════════════════════════════════════════════════════════════════
  // PAIRS ACTIFS (fenêtre glissante 5 min)
  // ═══════════════════════════════════════════════════════════════════════

  /// Enregistre l'activité d'un pair (identifiant unique) à l'instant présent.
  ///
  /// Les identifiants non pertinents (inconnu, anonyme, admin, bots de
  /// simulation) sont ignorés afin de ne pas fausser le compteur.
  recordPeerActivity(peerId) {
    if (!peerId || typeof peerId !== 'string') return;
    const id = peerId.trim();
    if (!id) return;
    if (id === 'unknown' || id === 'anonymous' || id === 'admin') return;
    if (id.startsWith('sim_')) return;
    this.peerActivity.set(id, Date.now());
  }

  /// Purge les pairs inactifs depuis plus de 5 minutes et retourne les IDs
  /// encore actifs.
  _activePeerIds(now = Date.now()) {
    const cutoff = now - PEER_WINDOW_MS;
    const active = [];
    for (const [id, ts] of this.peerActivity) {
      if (ts >= cutoff) active.push(id);
      else this.peerActivity.delete(id);
    }
    return active;
  }

  /// Nombre de pairs uniques ayant interagi dans les 5 dernières minutes.
  getActivePeerCount() {
    return this._activePeerIds().length;
  }

  /// Identifiants uniques actifs dans la fenêtre (diagnostic / debug).
  getActivePeerIds() {
    return this._activePeerIds();
  }

  // ═══════════════════════════════════════════════════════════════════════
  // MESH & PAIRS — listes de pairs DIRECTEMENT connectés (BLE / Wi-Fi)
  // ═══════════════════════════════════════════════════════════════════════
  //
  // Chaque appareil envoie la liste des pairs auxquels il est directement
  // connecté (Bluetooth / Wi-Fi) — `POST /api/mesh/peers`. Règles de comptage
  // (fenêtre de confirmation : 1 minute) :
  //
  //   * une LISTE dédoublonnée confirmée depuis moins d'1 min = 1 « mesh ».
  //     Deux appareils qui déclarent la MÊME liste (mêmes ids, à l'ordre et
  //     aux doublons près) comptent pour UN seul mesh.
  //   * chaque ID dédoublonné du réseau confirmé depuis moins d'1 min = 1
  //     « pair » : TOUS les appareils uniques, c'est-à-dire l'appareil qui
  //     déclare ET les ids qu'il déclare (union dédoublonnée).
  //
  // ⚠️ Ne pas confondre avec le compteur de l'application
  // (`PeerCounterService.value`) : dans l'app, un appareil isolé affiche 0
  // pair (il ne compte que les AUTRES appareils observés en BLE / Wi-Fi /
  // relay). Le dashboard, lui, compte tous les appareils uniques du réseau :
  // un appareil seul qui déclare une liste vide = 1 pair (lui-même) et 0 mesh.
  // Deux appareils A↔B reliés en BLE se déclarent mutuellement
  // (A → [B], B → [A]) → 2 pairs.

  /// Nettoie un identifiant de pair déclaré (retourne `null` s'il est inutile).
  _sanitizePeerId(raw) {
    if (typeof raw !== 'string') return null;
    const id = raw.trim();
    if (!id || id.length > MAX_PEER_ID_LENGTH) return null;
    if (id === 'unknown' || id === 'anonymous' || id === 'admin') return null;
    if (id.startsWith('sim_')) return null;
    return id;
  }

  /// Enregistre (ou rafraîchit) la liste des pairs directement connectés
  /// déclarée par [reporterId].
  ///
  /// La liste est dédoublonnée, triée (clé canonique = comparaison entre
  /// appareils) et horodatée. Une nouvelle déclaration du même appareil
  /// remplace la précédente : une rafale d'envois ne crée jamais plusieurs
  /// entrées.
  ///
  /// Retourne `false` si [reporterId] est inexploitable.
  recordPeerList(reporterId, peers) {
    const reporter = this._sanitizePeerId(reporterId);
    if (!reporter) return false;

    const ids = new Set();
    const source = Array.isArray(peers) ? peers : [];
    for (const raw of source.slice(0, MAX_PEER_LIST_LENGTH)) {
      const id = this._sanitizePeerId(raw);
      if (!id || id === reporter) continue; // pas d'auto-référence
      ids.add(id);
    }

    const list = [...ids].sort();
    this.peerReports.set(reporter, {
      ids: list,
      key: list.join(','),
      at: Date.now(),
    });
    return true;
  }

  /// Statistiques du comptage « mesh / pairs ».
  ///
  /// Purge au passage les déclarations de plus d'une minute et retourne :
  ///   `{ meshes, peers }`
  ///
  /// `peers` = tous les appareils uniques confirmés depuis moins d'1 min :
  /// les déclarants ET les ids qu'ils déclarent (union dédoublonnée). Un
  /// appareil seul qui déclare une liste vide compte donc pour 1 pair (lui)
  /// et 0 mesh.
  getMeshStats(now = Date.now()) {
    const cutoff = now - PEER_LIST_WINDOW_MS;
    const listKeys = new Set(); // listes dédoublonnées (clé canonique)
    const ids = new Set();      // appareils uniques du réseau

    for (const [reporter, entry] of this.peerReports) {
      if (!entry || entry.at < cutoff) {
        this.peerReports.delete(reporter);
        continue;
      }
      // L'appareil qui vient de confirmer est un appareil unique du réseau.
      ids.add(reporter);
      // Liste vide (aucun lien direct) : aucun mesh.
      if (!entry.ids || entry.ids.length === 0) continue;
      listKeys.add(entry.key);
      for (const id of entry.ids) ids.add(id);
    }

    return { meshes: listKeys.size, peers: ids.size };
  }

  /// Nombre de « meshes » : listes de pairs dédoublonnées confirmées < 1 min.
  getMeshCount(now = Date.now()) {
    return this.getMeshStats(now).meshes;
  }

  /// Nombre de « pairs » : ids dédoublonnés confirmés < 1 min.
  getReportedPeerCount(now = Date.now()) {
    return this.getMeshStats(now).peers;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // UTILITAIRES
  // ═══════════════════════════════════════════════════════════════════════

  _haversine(lat1, lon1, lat2, lon2) {
    const R = 6371000;
    const dLat = (lat2 - lat1) * Math.PI / 180;
    const dLon = (lon2 - lon1) * Math.PI / 180;
    const a = Math.sin(dLat / 2) ** 2 + Math.cos(lat1 * Math.PI / 180) * Math.cos(lat2 * Math.PI / 180) * Math.sin(dLon / 2) ** 2;
    return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  }

  getStateHash() { const active = this.getActiveAlerts().length; const total = this.alerts.length; return `${active}/${total}:${this.events.length}`; }

  // ═══════════════════════════════════════════════════════════════════════
  // BUG REPORTS
  // ═══════════════════════════════════════════════════════════════════════

  addBugReport(report) {
    const entry = {
      id: report.id || require('uuid').v4(),
      type: report.type || 'report',
      title: report.title || null,
      message: report.message || '',
      stackTrace: report.stackTrace || null,
      deviceInfo: report.deviceInfo || null,
      appVersion: report.appVersion || 'unknown',
      platform: report.platform || null,
      extraLogs: report.extraLogs || null,
      clientTimestamp: report.clientTimestamp || null,
      attempts: report.attempts ?? 0,
      receivedAt: new Date().toISOString(),
    };
    this.bugReports.push(entry);
    if (this.bugReports.length > MAX_BUG_REPORTS) {
      this.bugReports = this.bugReports.slice(-MAX_BUG_REPORTS);
    }
    this._scheduleSave();
    log('STORE', `Bug report #${entry.id} enregistré`);
    return entry;
  }

  getBugReports({ limit = 50, offset = 0 } = {}) {
    const total = this.bugReports.length;
    const items = this.bugReports.slice().reverse().slice(offset, offset + limit);
    return { items, total, offset, limit };
  }

  getBugReportById(id) { return this.bugReports.find(r => r.id === id) || null; }

  /// Supprime un rapport de bug (admin). Retourne `true` s'il existait.
  removeBugReport(id) {
    const idx = this.bugReports.findIndex(r => r.id === id);
    if (idx === -1) return false;
    const [removed] = this.bugReports.splice(idx, 1);
    this._scheduleSave();
    log('STORE', `Bug report #${removed.id} supprimé`);
    return true;
  }

  /// Supprime TOUS les rapports de bug (admin). Retourne le nombre supprimé.
  clearBugReports() {
    const count = this.bugReports.length;
    this.bugReports = [];
    if (count > 0) {
      this._scheduleSave();
      log('STORE', `${count} rapport(s) de bug supprimé(s)`);
    }
    return count;
  }

  countBugReports() { return this.bugReports.length; }

  // ═══════════════════════════════════════════════════════════════════════
  // JOURNAL D'AUDIT (actions d'administration)
  // ═══════════════════════════════════════════════════════════════════════

  /// Ajoute une entrée au journal d'audit (persistée comme le reste).
  addAuditEntry(entry) {
    const saved = {
      id: require('uuid').v4(),
      at: new Date().toISOString(),
      actor: entry.actor || { username: 'inconnu', role: 'inconnu' },
      action: entry.action || `${entry.method || ''} ${entry.route || ''}`.trim(),
      route: entry.route || null,
      method: entry.method || null,
      path: entry.path || null,
      status: entry.status != null ? entry.status : null,
      outcome: entry.outcome || (Number(entry.status) < 400 ? 'success' : 'failure'),
      ip: entry.ip || null,
      durationMs: entry.durationMs != null ? entry.durationMs : null,
      details: entry.details || null,
    };
    this.auditLog.push(saved);
    if (this.auditLog.length > MAX_AUDIT_ENTRIES) {
      this.auditLog = this.auditLog.slice(-MAX_AUDIT_ENTRIES);
    }
    this._scheduleSave();
    return saved;
  }

  /// Consulte le journal d'audit (filtres : acteur, rôle, méthode, statut,
  /// texte, période). Retourne `{ items (plus récent d'abord), total, ... }`.
  getAuditLog({
    limit = 100, offset = 0, actor = null, role = null, method = null,
    status = null, q = null, since = null, until = null,
  } = {}) {
    let items = this.auditLog;
    if (actor) {
      const needle = String(actor).toLowerCase();
      items = items.filter(e => (e.actor && e.actor.username || '').toLowerCase().includes(needle));
    }
    if (role) items = items.filter(e => e.actor && e.actor.role === role);
    if (method) items = items.filter(e => (e.method || '').toUpperCase() === String(method).toUpperCase());
    if (status) items = items.filter(e => String(e.status) === String(status));
    if (since) {
      const t = new Date(since).getTime();
      if (!Number.isNaN(t)) items = items.filter(e => new Date(e.at).getTime() >= t);
    }
    if (until) {
      const t = new Date(until).getTime();
      if (!Number.isNaN(t)) items = items.filter(e => new Date(e.at).getTime() <= t);
    }
    if (q) {
      const needle = String(q).toLowerCase();
      items = items.filter(e => [
        e.action, e.route, e.path, e.details, e.ip,
        e.actor && e.actor.username, e.actor && e.actor.role,
      ].filter(Boolean).join(' ').toLowerCase().includes(needle));
    }
    const total = items.length;
    return {
      items: items.slice().reverse().slice(offset, offset + limit),
      total,
      offset,
      limit,
    };
  }

  countAuditEntries() { return this.auditLog.length; }

  exportAll() {
    return {
      alerts: this.alerts.map(a => ({ ...a, votes: a.votes ? [...a.votes] : [] })),
      events: this.events,
      tombstones: this.tombstones,
      // Les rapports de bug suivent la synchro Primary ↔ Backup : un rapport
      // reçu par le Backup ne doit pas disparaître du dashboard du Primary.
      // (copies : le dump ne doit pas partager les tableaux du store vivant)
      bugReports: this.bugReports.slice(),
      // Le journal d'audit suit la même synchro (traçabilité consolidée).
      auditLog: this.auditLog.slice(),
      exportedAt: new Date().toISOString(),
    };
  }

  importAll(data) {
    if (!data || !data.alerts) return;
    for (const alert of data.alerts) { this.addAlert({ ...alert, votes: alert.votes || [] }); }
    if (data.events) { for (const event of data.events) { this.addEvent(event); } }
    // Réconcilier les suppressions/rejets (tombstones) du partenaire.
    if (Array.isArray(data.tombstones)) {
      for (const t of data.tombstones) { this.applyTombstone(t.id, t.reason); }
    }
    // Fusion idempotente des rapports de bug (aucun doublon, aucune perte).
    if (Array.isArray(data.bugReports)) {
      for (const report of data.bugReports) {
        if (!report || !report.id) continue;
        if (this.bugReports.some(r => r.id === report.id)) continue;
        this.bugReports.push(report);
      }
      if (this.bugReports.length > MAX_BUG_REPORTS) {
        this.bugReports = this.bugReports.slice(-MAX_BUG_REPORTS);
      }
    }
    // Fusion idempotente du journal d'audit (même règle : par id).
    if (Array.isArray(data.auditLog)) {
      for (const entry of data.auditLog) {
        if (!entry || !entry.id) continue;
        if (this.auditLog.some(e => e.id === entry.id)) continue;
        this.auditLog.push(entry);
      }
      if (this.auditLog.length > MAX_AUDIT_ENTRIES) {
        this.auditLog = this.auditLog.slice(-MAX_AUDIT_ENTRIES);
      }
    }
    this._scheduleSave();
  }

  // ═══════════════════════════════════════════════════════════════════════
  // MODÉRATION — Bannissement d'UUID (tchat P2P / relais)
  // ═══════════════════════════════════════════════════════════════════════

  banUser(uuid) {
    if (!uuid) return false;
    this.bannedUsers.add(uuid);
    this._scheduleSave();
    return true;
  }

  unbanUser(uuid) {
    const removed = this.bannedUsers.delete(uuid);
    if (removed) this._scheduleSave();
    return removed;
  }

  isBanned(uuid) { return this.bannedUsers.has(uuid); }

  getBannedUsers() { return [...this.bannedUsers]; }

  // ═══════════════════════════════════════════════════════════════════════
  // GÉOREPÉRAGE — Zones administrées
  // ═══════════════════════════════════════════════════════════════════════

  addGeofencingZone(zone) {
    const entry = {
      id: zone.id || require('uuid').v4(),
      name: zone.name || 'Zone sans nom',
      type: zone.type || 'safe', // safe | danger | custom
      lat: zone.lat,
      lng: zone.lng,
      radiusMeters: zone.radiusMeters || 100,
      createdAt: new Date().toISOString(),
    };
    if (zone.simulated) entry.simulated = true;
    this.geofencingZones.push(entry);
    this._scheduleSave();
    return entry;
  }

  removeGeofencingZone(id) {
    const idx = this.geofencingZones.findIndex(z => z.id === id);
    if (idx !== -1) { this.geofencingZones.splice(idx, 1); this._scheduleSave(); return true; }
    return false;
  }

  getGeofencingZones() { return this.geofencingZones; }

  // ═══════════════════════════════════════════════════════════════════════
  // STREET-MEDICS — statut, position temps réel & missions d'intervention
  // ═══════════════════════════════════════════════════════════════════════

  requestStreetMedic({ userId, eventId, lat, lng, contactMessage, contactCipher } = {}) {
    if (!userId) return null;
    let sm = this.streetmedics.find(s => s.userId === userId);
    const nowIso = new Date().toISOString();
    if (!sm) {
      sm = {
        id: require('uuid').v4(),
        userId,
        status: 'pending',
        eventId: eventId || null,
        lat: lat ?? null,
        lng: lng ?? null,
        contactMessage: contactMessage || null,
        contactCipher: contactCipher || null,
        sharing: false,
        authorizedBy: null,
        requestedAt: nowIso,
        authorizedAt: null,
        updatedAt: nowIso,
      };
      this.streetmedics.push(sm);
    } else {
      sm.requestedAt = nowIso;
      if (sm.status === 'disabled') sm.status = 'pending';
      if (contactMessage != null) sm.contactMessage = contactMessage;
      if (contactCipher != null) sm.contactCipher = contactCipher;
      if (lat != null) sm.lat = Number(lat);
      if (lng != null) sm.lng = Number(lng);
      if (eventId) sm.eventId = eventId;
      sm.updatedAt = nowIso;
    }
    this._scheduleSave();
    return sm;
  }

  authorizeStreetMedic(userId, adminName) {
    const sm = this.streetmedics.find(s => s.userId === userId);
    if (!sm) return null;
    sm.status = 'authorized';
    sm.authorizedBy = adminName || 'admin';
    sm.authorizedAt = new Date().toISOString();
    sm.updatedAt = sm.authorizedAt;
    this._scheduleSave();
    return sm;
  }

  revokeStreetMedic(userId) {
    const sm = this.streetmedics.find(s => s.userId === userId);
    if (!sm) return null;
    sm.status = 'disabled';
    sm.sharing = false;
    sm.updatedAt = new Date().toISOString();
    this._scheduleSave();
    return sm;
  }

  reportStreetMedicPosition(userId, { lat, lng, sharing, eventId } = {}) {
    const sm = this.streetmedics.find(s => s.userId === userId);
    if (!sm || (sm.status !== 'authorized' && sm.status !== 'active')) return null;
    if (typeof sharing === 'boolean') sm.sharing = sharing;
    if (lat != null) sm.lat = Number(lat);
    if (lng != null) sm.lng = Number(lng);
    if (eventId) sm.eventId = eventId;
    sm.status = sm.sharing ? 'active' : 'authorized';
    sm.updatedAt = new Date().toISOString();
    this._scheduleSave();
    return sm;
  }

  removeStreetMedic(userId) {
    const idx = this.streetmedics.findIndex(s => s.userId === userId);
    if (idx === -1) return false;
    this.streetmedics.splice(idx, 1);
    // Nettoie les missions actives (en attente / en cours) assignées à ce
    // medic : elles ne doivent pas rester « bloquées » sur la carte après la
    // suppression du street-medic.
    this.medicMissions = this.medicMissions.filter(m =>
      !(m && m.medicId === userId && (m.status === 'pending' || m.status === 'accepted'))
    );
    this._scheduleSave();
    return true;
  }

  getActiveStreetMedics() {
    const now = Date.now();
    const staleMs = 2 * 60 * 1000;
    return this.streetmedics
      .filter(s => s && s.status === 'active' && s.sharing)
      .map(s => ({ ...s, stale: (now - new Date(s.updatedAt).getTime()) > staleMs }));
  }

  getStreetMedicByUser(userId) { return this.streetmedics.find(s => s.userId === userId) || null; }

  getAllStreetMedics() { return this.streetmedics; }

  /// Crée un street-medic directement (utilisé par le mode simulation).
  /// Les faux medics sont marqués `simulated: true` pour être purgés en un clic.
  createStreetMedic({ userId, status = 'active', lat, lng, sharing = true, simulated = true } = {}) {
    const nowIso = new Date().toISOString();
    const sm = {
      id: require('uuid').v4(),
      userId: userId || ('sim_medic_' + require('uuid').v4().slice(0, 8)),
      status,
      eventId: null,
      lat: lat != null ? Number(lat) : null,
      lng: lng != null ? Number(lng) : null,
      sharing: !!sharing,
      authorizedBy: simulated ? 'simulation' : null,
      requestedAt: nowIso,
      authorizedAt: nowIso,
      updatedAt: nowIso,
      simulated: !!simulated,
    };
    this.streetmedics.push(sm);
    this._scheduleSave();
    return sm;
  }

  /// Modifie l'état d'un street-medic (statut / partage / position).
  setStreetMedicState(userId, { status, sharing, lat, lng } = {}) {
    const sm = this.streetmedics.find(s => s.userId === userId);
    if (!sm) return null;
    if (typeof sharing === 'boolean') {
      sm.sharing = sharing;
      sm.status = sharing ? 'active' : 'authorized';
    } else if (status) {
      sm.status = status;
      if (status === 'authorized') sm.sharing = false;
      if (status === 'active') sm.sharing = true;
    }
    if (lat != null) sm.lat = Number(lat);
    if (lng != null) sm.lng = Number(lng);
    sm.updatedAt = new Date().toISOString();
    this._scheduleSave();
    return sm;
  }

  /// Assigne directement une mission à un medic donné (simulation).
  assignMissionToMedic({ medicUserId, callerUserId, lat, lng, note } = {}) {
    if (!medicUserId) return null;
    const mission = {
      id: require('uuid').v4(),
      callerUserId: callerUserId || ('sim_caller_' + require('uuid').v4().slice(0, 8)),
      medicId: medicUserId,
      status: 'pending',
      injuredLat: Number(lat),
      injuredLng: Number(lng),
      note: note || '',
      refusedBy: [],
      timedOutBy: [],
      acceptedAt: null,
      completedAt: null,
      createdAt: new Date().toISOString(),
      simulated: true,
    };
    this.medicMissions.push(mission);
    this._scheduleSave();
    return mission;
  }

  createMedicMission({ callerUserId, lat, lng, note } = {}) {
    if (!callerUserId) return null;
    const target = this.findNearestStreetMedic(lat, lng);
    if (!target) return null;
    const mission = {
      id: require('uuid').v4(),
      callerUserId,
      medicId: target.userId,
      status: 'pending',
      injuredLat: Number(lat),
      injuredLng: Number(lng),
      note: note || '',
      refusedBy: [],
      timedOutBy: [],
      acceptedAt: null,
      completedAt: null,
      createdAt: new Date().toISOString(),
    };
    this.medicMissions.push(mission);
    this._scheduleSave();
    this._scheduleMissionTimeout(mission.id);
    return mission;
  }

  getMissionById(id) { return this.medicMissions.find(m => m.id === id) || null; }

  /// Supprime définitivement une mission (y compris une urgence « 112 »).
  removeMedicMission(id) {
    const idx = this.medicMissions.findIndex(m => m.id === id);
    if (idx === -1) return false;
    this.medicMissions.splice(idx, 1);
    this._clearMissionTimeout(id);
    this._scheduleSave();
    return true;
  }

  getAllMissionsForUser(userId) { return this.medicMissions.filter(m => m.callerUserId === userId || m.medicId === userId); }

  getActiveMissionForMedic(medicUserId) { return this.medicMissions.find(m => m.medicId === medicUserId && m.status === 'accepted') || null; }

  getPendingMissionForMedic(medicUserId) { return this.medicMissions.find(m => m.medicId === medicUserId && m.status === 'pending') || null; }

  getActiveMedicMissions() {
    return this.medicMissions.filter(m => m && (m.status === 'pending' || m.status === 'accepted'));
  }

  acceptMedicMission(id, medicUserId, lat, lng) {
    const m = this.getMissionById(id);
    if (!m || m.medicId !== medicUserId || m.status !== 'pending') return null;
    this._clearMissionTimeout(id);
    for (const other of this.medicMissions) {
      if (other.id !== id && other.medicId === medicUserId &&
          (other.status === 'pending' || other.status === 'accepted')) {
        other.status = 'cancelled';
        other.completedAt = new Date().toISOString();
      }
    }
    m.status = 'accepted';
    m.acceptedAt = new Date().toISOString();
    if (lat != null) m.injuredLat = Number(lat);
    if (lng != null) m.injuredLng = Number(lng);
    this._scheduleSave();
    return m;
  }

  refuseMedicMission(id, medicUserId) {
    const m = this.getMissionById(id);
    if (!m || m.medicId !== medicUserId || m.status !== 'pending') return null;
    this._clearMissionTimeout(id);
    const refused = new Set(m.refusedBy || []);
    refused.add(medicUserId);
    m.refusedBy = [...refused];
    const exclude = [...(m.refusedBy || []), ...(m.timedOutBy || [])];
    const next = this.findNearestStreetMedic(m.injuredLat, m.injuredLng, exclude);
    if (!next || next.userId === medicUserId) {
      m.status = 'cancelled';
      m.completedAt = new Date().toISOString();
    } else {
      m.medicId = next.userId;
      m.acceptedAt = null;
      this._scheduleMissionTimeout(m.id);
    }
    this._scheduleSave();
    return m;
  }

  /// Le blessé annule son appel au street-medic (évite les faux signalements).
  cancelMedicMissionByCaller(id, callerUserId) {
    const m = this.getMissionById(id);
    if (!m || m.callerUserId !== callerUserId) return null;
    this._clearMissionTimeout(id);
    m.status = 'cancelled';
    m.cancelledAt = new Date().toISOString();
    m.completedAt = new Date().toISOString();
    this._scheduleSave();
    return m;
  }

  trackMedicMissionInjured(id, userId, lat, lng) {
    const m = this.getMissionById(id);
    if (!m || m.callerUserId !== userId) return null;
    m.injuredLat = Number(lat);
    m.injuredLng = Number(lng);
    m.injuredUpdatedAt = new Date().toISOString();
    this._scheduleSave();
    return m;
  }

  completeMedicMission(id, medicUserId, outcome = 'treated') {
    const m = this.getMissionById(id);
    if (!m || m.medicId !== medicUserId) return null;
    this._clearMissionTimeout(id);
    m.status = 'completed';
    m.outcome = outcome; // 'treated' | 'emergency'
    m.completedAt = new Date().toISOString();
    if (outcome === 'emergency') {
      m.emergencyAt = new Date().toISOString();
      m.emergencyAcknowledged = false;
    }
    this._scheduleSave();
    return m;
  }

  /// Missions clôturées en urgence vitale (victime non soignable → 112).
  getEmergencyMedicMissions() {
    return this.medicMissions.filter((m) => m && m.outcome === 'emergency');
  }

  /// Acquitte une alerte « 112 » côté administration.
  acknowledgeMedicEmergency(id) {
    const m = this.getMissionById(id);
    if (!m || m.outcome !== 'emergency') return null;
    m.emergencyAcknowledged = true;
    m.emergencyAcknowledgedAt = new Date().toISOString();
    this._scheduleSave();
    return m;
  }

  findNearestStreetMedic(lat, lng, excludeUserIds = []) {
    let best = null;
    let bestD = Infinity;
    const exclude = new Set(excludeUserIds);
    const now = Date.now();
    for (const sm of this.streetmedics) {
      if (!sm || sm.status !== 'active' || !sm.sharing) continue;
      if (exclude.has(sm.userId)) continue;
      if (sm.lat == null || sm.lng == null) continue;
      if (now - new Date(sm.updatedAt).getTime() > 10 * 60 * 1000) continue;
      const d = this._haversine(Number(lat), Number(lng), sm.lat, sm.lng);
      if (d < bestD) { bestD = d; best = sm; }
    }
    return best ? { ...best, distanceMeters: Math.round(bestD) } : null;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // Missions — Timeout de réponse (30 s) : réaffectation automatique
  // ═══════════════════════════════════════════════════════════════════════

  /// Planifie le timeout de réponse d'une mission. Si le street-medic n'a ni
  /// accepté ni refusé à l'échéance, il est considéré « occupé » (ajouté à
  /// `timedOutBy`) et la mission est réaffectée au medic suivant le plus
  /// proche du blessé, jusqu'à acceptation.
  _scheduleMissionTimeout(missionId) {
    this._clearMissionTimeout(missionId);
    const timer = setTimeout(() => {
      this.medicMissionTimers.delete(missionId);
      this._handleMissionTimeout(missionId);
    }, MEDIC_MISSION_TIMEOUT_MS);
    this.medicMissionTimers.set(missionId, timer);
  }

  _clearMissionTimeout(missionId) {
    const timer = this.medicMissionTimers.get(missionId);
    if (timer) {
      clearTimeout(timer);
      this.medicMissionTimers.delete(missionId);
    }
  }

  /// Réaffecte la mission en attente au medic suivant (timeout sans réponse).
  _handleMissionTimeout(missionId) {
    const m = this.getMissionById(missionId);
    if (!m || m.status !== 'pending') return;
    const timedOutMedicId = m.medicId;
    const timedOut = new Set(m.timedOutBy || []);
    timedOut.add(timedOutMedicId);
    m.timedOutBy = [...timedOut];
    const exclude = [...(m.refusedBy || []), ...timedOut];
    const next = this.findNearestStreetMedic(m.injuredLat, m.injuredLng, exclude);
    if (!next || next.userId === timedOutMedicId) {
      m.status = 'cancelled';
      m.completedAt = new Date().toISOString();
    } else {
      m.medicId = next.userId;
      m.acceptedAt = null;
      this._scheduleMissionTimeout(m.id);
    }
    this._scheduleSave();
    this.emit('medic_mission_timeout', { mission: m, timedOutMedicId });
    return m;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // CONSOLE — Purge des vieux signalements
  // ═══════════════════════════════════════════════════════════════════════

  purgeOldAlerts(maxAgeHours = 24) {
    const cutoff = new Date(Date.now() - maxAgeHours * 60 * 60 * 1000);
    const before = this.alerts.length;
    this.alerts = this.alerts.filter(a => new Date(a.createdAt) > cutoff);
    const removed = before - this.alerts.length;
    if (removed > 0) this._scheduleSave();
    return removed;
  }

  /// Purge les signalements « en attente de consensus » (status `pending`)
  /// dont la durée d'affichage configurée (`config.ttls.pendingDisplayMinutes`)
  /// est dépassée. Chaque suppression émet un tombstone pour que les clients
  /// retirent leur copie locale (disparition basée sur l'affichage utilisateur).
  purgeExpiredPendingAlerts() {
    const maxAgeMs = (config.ttls.pendingDisplayMinutes || 30) * 60 * 1000;
    const cutoff = Date.now() - maxAgeMs;
    const before = this.alerts.length;
    const tombstoned = [];

    this.alerts = this.alerts.filter(a => {
      const isPending = a && a.status === 'pending';
      // La fenêtre d'affichage repart de la dernière confirmation
      // (`lastVoteAt`) : un signalement pending confirmé n'est pas purgé.
      const ts = this.alertDisplayOriginMs(a);
      const stale = isPending && ts < cutoff;
      if (stale) tombstoned.push(a.id);
      return !stale;
    });

    const removed = before - this.alerts.length;
    if (removed > 0) {
      for (const id of tombstoned) this._addTombstone(id, 'pending_timeout');
      this._scheduleSave();
      log('ALERTS', `Purge « en attente » : ${removed} retiré(s) (> ${config.ttls.pendingDisplayMinutes} min)`);
    }
    return removed;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // CONSOLE — Informations sur les connexions actives
  // ═══════════════════════════════════════════════════════════════════════

  getConnectionsInfo() {
    const mesh = this.getMeshStats();
    return {
      meshClients: this.meshClients.size,
      adminClients: this.adminClients.size,
      activePeers: this.getActivePeerCount(),
      meshCount: mesh.meshes,
      peerCount: mesh.peers,
      alertsTotal: this.alerts.length,
      alertsActive: this.getActiveAlerts().length,
      events: this.events.length,
      bannedUsers: this.bannedUsers.size,
      geofencingZones: this.geofencingZones.length,
      meshMessages: this.meshMessages.length,
      stateHash: this.getStateHash(),
    };
  }

  // ═══════════════════════════════════════════════════════════════════════
  // MODÉRATION — Validation / rejet / suppression de signalements
  // ═══════════════════════════════════════════════════════════════════════

  validateAlert(id) {
    const alert = this.alerts.find(a => a.id === id);
    if (!alert) return false;
    alert.status = 'active';
    alert.updatedAt = new Date().toISOString();
    // Retirer le tombstone éventuel (re-validation après un rejet).
    this.tombstones = this.tombstones.filter(t => t.id !== id);
    this._scheduleSave();
    return true;
  }

  rejectAlert(id) {
    const alert = this.alerts.find(a => a.id === id);
    if (!alert) return false;
    alert.status = 'rejected';
    alert.updatedAt = new Date().toISOString();
    this._addTombstone(id, 'rejected');
    this._scheduleSave();
    return true;
  }

  /// Marque un signalement comme « annulé » (faux signalement)
  /// par un éclaireur. Diffère de rejectAlert par le statut `voided`
  /// et le marquage du modérateur ayant procédé à l'annulation.
  voidAlert(id, userId) {
    const alert = this.alerts.find(a => a.id === id);
    if (!alert) return false;
    alert.status = 'voided';
    alert.voidedBy = userId;
    alert.voidedAt = new Date().toISOString();
    this._addTombstone(id, 'voided');
    this._scheduleSave();
    return true;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // MODÉRATION — Suppression d'un message mesh
  // ═══════════════════════════════════════════════════════════════════════

  deleteMeshMessage(id) {
    const idx = this.meshMessages.findIndex(m => m.id === id);
    if (idx === -1) return false;
    this.meshMessages.splice(idx, 1);
    this._scheduleSave();
    return true;
  }
  // ═══════════════════════════════════════════════════════════════════════
  // SIMULATION & MÉTRIQUES
  // ═══════════════════════════════════════════════════════════════════════

  /// Ajoute des votes (upvotes) à une alerte. Retourne le nombre ajouté.
  addVotes(id, userIds) {
    const a = this.alerts.find(x => x.id === id);
    if (!a) return 0;
    if (!a.votes) a.votes = [];
    let added = 0;
    for (const u of userIds) {
      if (!a.votes.includes(u)) { a.votes.push(u); added++; }
    }
    if (added) {
      this.promoteIfConsensus(a);
      a.updatedAt = new Date().toISOString();
      this._scheduleSave();
    }
    return added;
  }

  /// Retire jusqu'à `count` votes (downvotes). Retourne le nombre retiré.
  removeVotes(id, count) {
    const a = this.alerts.find(x => x.id === id);
    if (!a || !a.votes || a.votes.length === 0) return 0;
    const before = a.votes.length;
    a.votes = a.votes.slice(0, Math.max(0, before - count));
    const removed = before - a.votes.length;
    if (removed) { a.updatedAt = new Date().toISOString(); this._scheduleSave(); }
    return removed;
  }

  /// Supprime toutes les entités fictives (marquées `simulated: true`).
  /// N'affecte pas les données de production réelles.
  removeSimulatedEntities() {
    const removed = {
      alerts: this.alerts.filter(a => a.simulated).length,
      events: this.events.filter(e => e.simulated).length,
      zones: this.geofencingZones.filter(z => z.simulated).length,
      messages: this.meshMessages.filter(m => m.simulated).length,
      panics: this.panicPings.filter(p => p.simulated).length,
      streetmedics: this.streetmedics.filter(s => s && s.simulated).length,
      medicMissions: this.medicMissions.filter(m => m && m.simulated).length,
    };
    this.alerts = this.alerts.filter(a => !a.simulated);
    this.events = this.events.filter(e => !e.simulated);
    this.geofencingZones = this.geofencingZones.filter(z => !z.simulated);
    this.meshMessages = this.meshMessages.filter(m => !m.simulated);
    this.panicPings = this.panicPings.filter(p => !p.simulated);
    this.streetmedics = this.streetmedics.filter(s => !s.simulated);
    this.medicMissions = this.medicMissions.filter(m => !m.simulated);
    this._scheduleSave();
    return removed;
  }

  /// Taux de messages (moyenne sur la dernière minute, msg/s).
  getMessageRate() {
    const cutoff = Date.now() - 60000;
    this._msgTimestamps = this._msgTimestamps.filter(t => t > cutoff);
    return this._msgTimestamps.length / 60;
  }

  /// Métriques temps réel (pour le widget de charge admin).
  ///
  /// `meshCount` / `peerCount` : comptage « mesh / pairs » du dashboard
  /// (listes de pairs directes confirmées < 1 min — voir [getMeshStats]).
  getMetrics() {
    const mesh = this.getMeshStats();
    return {
      meshClients: this.meshClients.size,
      adminClients: this.adminClients.size,
      activePeers: this.getActivePeerCount(),
      meshCount: mesh.meshes,
      peerCount: mesh.peers,
      alertsActive: this.getActiveAlerts().length,
      alertsTotal: this.alerts.length,
      events: this.events.length,
      messagesPerSec: Math.round(this.getMessageRate() * 100) / 100,
      memoryMB: Math.round(process.memoryUsage().rss / 1024 / 1024),
      uptimeSeconds: Math.round(process.uptime()),
    };
  }
}

module.exports = new Store();