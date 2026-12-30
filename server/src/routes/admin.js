// server/src/routes/admin.js
//
// Routes d'administration avancée (montées sous /api/admin).
// Regroupe : gestion des modérateurs, modération des signalements,
// modération du tchat, et gestion du géorepérage.

const express = require('express');
const jwt = require('jsonwebtoken');

const config = require('../config');
const store = require('../store');
const sync = require('../sync');
const runtimeConfig = require('../runtimeConfig');
const moderators = require('../services/moderators');
const { broadcast, broadcastToAll } = require('../services/broadcast');
const { authenticateToken, requirePermission, requireOwner } = require('../middleware/auth');

const router = express.Router();

const log = (category, message) => console.log(`[ADMIN-API] [${category}] ${message}`);

// ═══════════════════════════════════════════════════════════════════════════
// 1. AUTHENTIFICATION DES MODÉRATEURS
// ═══════════════════════════════════════════════════════════════════════════

/// POST /api/admin/moderators/login — Connexion d'un compte modérateur.
router.post('/moderators/login', async (req, res) => {
  try {
    const { username, password } = req.body || {};
    if (!username || !password) return res.status(400).json({ error: 'username et password requis' });

    const mod = await moderators.verify(username, password);
    if (!mod) return res.status(401).json({ error: 'Identifiants invalides' });

    const token = jwt.sign(
      { role: 'moderator', username: mod.username, permissions: mod.permissions || [] },
      config.jwtSecret,
      { algorithm: 'HS256', expiresIn: config.jwtExpiresIn },
    );

    log('AUTH', `Connexion modérateur réussie : ${mod.username}`);
    res.json({ success: true, token, role: 'moderator', permissions: mod.permissions || [] });
  } catch (err) {
    log('AUTH', `Erreur login modérateur : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de l\'authentification' });
  }
});

// ═══════════════════════════════════════════════════════════════════════════
// 2. GESTION DES MODÉRATEURS (réservé à l'admin principal)
// ═══════════════════════════════════════════════════════════════════════════

/// GET /api/admin/moderators — Liste des modérateurs.
router.get('/moderators', authenticateToken, (req, res) => {
  if (req.user.role !== 'admin' && req.user.role !== 'superadmin') {
    return res.status(403).json({ error: 'Réservé à l\'administrateur principal' });
  }
  res.json({ moderators: moderators.list(), permissions: moderators.PERMISSIONS });
});

/// POST /api/admin/moderators — Créer un modérateur.
router.post('/moderators', authenticateToken, async (req, res) => {
  try {
    if (req.user.role !== 'admin' && req.user.role !== 'superadmin') {
      return res.status(403).json({ error: 'Réservé à l\'administrateur principal' });
    }
    const { username, password, permissions } = req.body || {};
    const result = await moderators.create(username, password, permissions);
    if (result.error) return res.status(400).json({ error: result.error });
    broadcast('moderators_changed', {});
    res.status(201).json({ success: true, moderator: result.mod });
  } catch (err) {
    log('MOD', `Erreur création modérateur : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de la création du modérateur' });
  }
});

/// PUT /api/admin/moderators/:id — Modifier un modérateur.
router.put('/moderators/:id', authenticateToken, async (req, res) => {
  try {
    if (req.user.role !== 'admin') {
      return res.status(403).json({ error: 'Réservé à l\'administrateur principal' });
    }
    const { password, permissions } = req.body || {};
    const result = await moderators.update(req.params.id, { password, permissions });
    if (result.error) return res.status(404).json({ error: result.error });
    broadcast('moderators_changed', {});
    res.json({ success: true, moderator: result.mod });
  } catch (err) {
    log('MOD', `Erreur modification modérateur : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de la modification du modérateur' });
  }
});

/// DELETE /api/admin/moderators/:id — Supprimer un modérateur.
router.delete('/moderators/:id', authenticateToken, (req, res) => {
  try {
    if (req.user.role !== 'admin') {
      return res.status(403).json({ error: 'Réservé à l\'administrateur principal' });
    }
    const removed = moderators.remove(req.params.id);
    if (!removed) return res.status(404).json({ error: 'Modérateur non trouvé' });
    broadcast('moderators_changed', {});
    res.json({ success: true });
  } catch (err) {
    log('MOD', `Erreur suppression modérateur : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de la suppression du modérateur' });
  }
});

// ═══════════════════════════════════════════════════════════════════════════
// 3. MODÉRATION DES SIGNALEMENTS
// ═══════════════════════════════════════════════════════════════════════════

/// GET /api/admin/reports — Liste complète des signalements.
router.get('/reports', authenticateToken, requirePermission('reportValidate'), (req, res) => {
  res.json({ alerts: store.getAllAlerts().map(a => ({ ...a, votes: a.votes || [] })) });
});

/// POST /api/admin/reports/:id/validate — Valider un signalement.
router.post('/reports/:id/validate', authenticateToken, requirePermission('reportValidate'), (req, res) => {
  try {
    if (!store.validateAlert(req.params.id)) return res.status(404).json({ error: 'Signalement non trouvé' });
    const alert = store.alerts.find(a => a.id === req.params.id);
    if (alert) {
      sync.enqueueAlert(alert); // réplication vers le Backup
      broadcastToAll('report_validated', { alert: { ...alert, votes: alert.votes || [] } });
    }
    res.json({ success: true });
  } catch (err) {
    log('REPORTS', `Erreur validation signalement : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de la validation du signalement' });
  }
});

/// POST /api/admin/reports/:id/reject — Rejeter un signalement.
router.post('/reports/:id/reject', authenticateToken, requirePermission('reportValidate'), (req, res) => {
  try {
    if (!store.rejectAlert(req.params.id)) return res.status(404).json({ error: 'Signalement non trouvé' });
    sync.enqueueTombstone(req.params.id, 'rejected'); // tombstone → Backup
    const alert = store.alerts.find(a => a.id === req.params.id);
    if (alert) {
      sync.enqueueAlert(alert); // réplication vers le Backup
      broadcastToAll('report_rejected', { alert: { ...alert, votes: alert.votes || [] } });
    }
    res.json({ success: true });
  } catch (err) {
    log('REPORTS', `Erreur rejet signalement : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors du rejet du signalement' });
  }
});

/// DELETE /api/admin/reports/:id — Supprimer un signalement.
router.delete('/reports/:id', authenticateToken, requirePermission('reportValidate'), (req, res) => {
  try {
    if (!store.deleteAlert(req.params.id)) return res.status(404).json({ error: 'Signalement non trouvé' });
    sync.enqueueTombstone(req.params.id, 'deleted'); // tombstone → Backup
    // Diffusion aux clients mobiles (mesh) ET admin : la suppression doit
    // être propagée en temps réel pour retirer le danger des cartes client.
    broadcastToAll('report_deleted', { id: req.params.id });
    res.json({ success: true });
  } catch (err) {
    log('REPORTS', `Erreur suppression signalement : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de la suppression du signalement' });
  }
});

// ═══════════════════════════════════════════════════════════════════════════
// 4. MODÉRATION DU TCHAT P2P / RELAIS
// ═══════════════════════════════════════════════════════════════════════════

/// GET /api/admin/chat — Liste des messages mesh récents, filtrable par
/// utilisateur (user), groupe (group) et zone (zone).
router.get('/chat', authenticateToken, requirePermission('chatModerate'), (req, res) => {
  const { user, group, zone } = req.query;
  let messages = store.meshMessages.slice(-500);
  if (user) {
    const u = String(user).toLowerCase();
    messages = messages.filter(m => String(m.senderId || '').toLowerCase().includes(u));
  }
  if (group) {
    const g = String(group).toLowerCase();
    messages = messages.filter(m => {
      const d = m.data || {};
      const gv = d.groupId || d.group || d.groupe || '';
      return String(gv).toLowerCase().includes(g);
    });
  }
  if (zone) {
    const z = String(zone).toLowerCase();
    messages = messages.filter(m => {
      const d = m.data || {};
      const zv = d.zone || d.zoneId || d.zoneName || '';
      return String(zv).toLowerCase().includes(z);
    });
  }
  res.json({ messages: messages.reverse() });
});

/// POST /api/admin/chat/send — Envoie un message admin vers le réseau (mesh + admins).
router.post('/chat/send', authenticateToken, requirePermission('chatModerate'), (req, res) => {
  try {
    const { text, groupId, zone } = req.body || {};
    if (!text || !String(text).trim()) return res.status(400).json({ error: 'text requis' });
    const content = String(text).trim();
    const sentAt = new Date().toISOString();

    // Identifiant stable du message Hive (UUID), partagé entre la diffusion
    // temps réel et le store-and-forward : le client Flutter déduplique ainsi
    // correctement un message reçu à la fois en direct et via le backlog.
    const messageId = require('uuid').v4();

    // Payload au format HiveMessage (consommé par l'app Flutter).
    const hivePayload = {
      id: messageId,
      sender: 'admin',
      content,
      type: 'admin',
      sentAt,
      isAdmin: true,
      threadId: groupId || null,
      zone: zone || null,
    };

    // Stocké sous forme d'enveloppe `hive_p2p_message` rejouable. Jusqu'ici le
    // message était stocké en `kind: 'admin_message'` avec un `data` sans
    // `kind` ni `payload` : un pair hors-ligne ne pouvait donc jamais le
    // récupérer lors du rattrapage (`welcome`/`sync_from`). En stockant la même
    // enveloppe que celle diffusée en direct, le rejeu suit exactement le même
    // chemin que les messages P2P classiques. Les champs `text`/`groupId`/`zone`
    // sont conservés pour l'UI de modération (filtres + affichage du corps).
    const msg = store.addMeshMessage({
      kind: 'hive_p2p_message',
      sender_id: 'admin',
      data: {
        kind: 'hive_p2p_message',
        sender_id: 'admin',
        payload: hivePayload,
        ts: sentAt,
        text: content,
        groupId: groupId || null,
        zone: zone || null,
        admin: true,
      },
    });

    // 1) Diffusion temps réel aux clients mesh (mobiles) → messagerie Hive.
    broadcastToAll('hive_p2p_message', {
      sender_id: 'admin',
      payload: hivePayload,
    });

    // 2) Diffusion aux panneaux d'administration (Tchat P2P / Relais).
    broadcastToAll('chat_message', { message: msg });
    log('CHAT', `Message admin envoyé : ${content.slice(0, 60)}`);
    res.status(201).json({ success: true, message: msg });
  } catch (err) {
    log('CHAT', `Erreur envoi message admin : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de l\'envoi' });
  }
});

/// DELETE /api/admin/chat/:id — Supprimer un message.
router.delete('/chat/:id', authenticateToken, requirePermission('chatModerate'), (req, res) => {
  try {
    if (!store.deleteMeshMessage(req.params.id)) return res.status(404).json({ error: 'Message non trouvé' });
    broadcast('chat_message_deleted', { id: req.params.id });
    res.json({ success: true });
  } catch (err) {
    log('CHAT', `Erreur suppression message : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de la suppression du message' });
  }
});

/// POST /api/admin/chat/ban — Bannir un UUID d'émetteur.
router.post('/chat/ban', authenticateToken, requirePermission('chatModerate'), (req, res) => {
  try {
    const { uuid } = req.body || {};
    if (!uuid) return res.status(400).json({ error: 'uuid requis' });
    store.banUser(uuid);
    broadcast('user_banned', { uuid });
    res.json({ success: true });
  } catch (err) {
    log('CHAT', `Erreur bannissement : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors du bannissement' });
  }
});

/// POST /api/admin/chat/unban — Lever un bannissement.
router.post('/chat/unban', authenticateToken, requirePermission('chatModerate'), (req, res) => {
  try {
    const { uuid } = req.body || {};
    if (!uuid) return res.status(400).json({ error: 'uuid requis' });
    store.unbanUser(uuid);
    broadcast('user_unbanned', { uuid });
    res.json({ success: true });
  } catch (err) {
    log('CHAT', `Erreur débannissement : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors du débannissement' });
  }
});

/// GET /api/admin/bans — Liste des UUIDs bannis.
router.get('/bans', authenticateToken, requirePermission('chatModerate'), (req, res) => {
  res.json({ bans: store.getBannedUsers() });
});

// ═══════════════════════════════════════════════════════════════════════════
// 5. GÉOREPÉRAGE
// ═══════════════════════════════════════════════════════════════════════════

/// GET /api/admin/geofencing — Liste des zones.
router.get('/geofencing', authenticateToken, requirePermission('manageGeofencing'), (req, res) => {
  res.json({ zones: store.getGeofencingZones() });
});

/// POST /api/admin/geofencing — Ajouter une zone.
router.post('/geofencing', authenticateToken, requirePermission('manageGeofencing'), (req, res) => {
  try {
    const { name, type, lat, lng, radiusMeters } = req.body || {};
    if (lat == null || lng == null) return res.status(400).json({ error: 'lat et lng requis' });
    const zone = store.addGeofencingZone({ name, type, lat, lng, radiusMeters });
    broadcast('geofencing_changed', {});
    res.status(201).json({ success: true, zone });
  } catch (err) {
    log('GEOFENCING', `Erreur ajout zone : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de l\'ajout de la zone' });
  }
});

/// DELETE /api/admin/geofencing/:id — Supprimer une zone.
router.delete('/geofencing/:id', authenticateToken, requirePermission('manageGeofencing'), (req, res) => {
  try {
    if (!store.removeGeofencingZone(req.params.id)) return res.status(404).json({ error: 'Zone non trouvée' });
    broadcast('geofencing_changed', {});
    res.json({ success: true });
  } catch (err) {
    log('GEOFENCING', `Erreur suppression zone : ${err.message}`);
    res.status(500).json({ error: 'Erreur interne lors de la suppression de la zone' });
  }
});

// ═══════════════════════════════════════════════════════════════════════════
// 6. STREET-MEDICS — autorisations (réservé administrateurs)
// ═══════════════════════════════════════════════════════════════════════════

/// GET /api/admin/streetmedics — Liste des demandes et street-medics.
router.get('/streetmedics', authenticateToken, requirePermission('manageStreetmedic'), (req, res) => {
  res.json({ streetmedics: store.getAllStreetMedics() });
});

/// POST /api/admin/streetmedics/:userId/authorize — Autoriser un street-medic.
router.post('/streetmedics/:userId/authorize', authenticateToken, requirePermission('manageStreetmedic'), (req, res) => {
  const sm = store.authorizeStreetMedic(req.params.userId, req.user.username || req.user.role);
  if (!sm) return res.status(404).json({ error: 'Demande street-medic non trouvée' });
  broadcast('streetmedic_authorized', { streetmedic: sm });
  res.json({ success: true, streetmedic: sm });
});

/// POST /api/admin/streetmedics/:userId/revoke — Révoquer un street-medic.
router.post('/streetmedics/:userId/revoke', authenticateToken, requirePermission('manageStreetmedic'), (req, res) => {
  const sm = store.revokeStreetMedic(req.params.userId);
  if (!sm) return res.status(404).json({ error: 'Street-medic non trouvé' });
  broadcast('streetmedic_revoked', { streetmedic: sm });
  res.json({ success: true, streetmedic: sm });
});

/// DELETE /api/admin/streetmedics/:userId — Supprimer un street-medic (purge).
router.delete('/streetmedics/:userId', authenticateToken, requirePermission('manageStreetmedic'), (req, res) => {
  const ok = store.removeStreetMedic(req.params.userId);
  if (!ok) return res.status(404).json({ error: 'Street-medic non trouvé' });
  broadcast('streetmedics_changed', {});
  broadcast('medic_mission_update', {});
  res.json({ success: true });
});

/// GET /api/admin/streetmedic-missions — Missions d'intervention actives (blessés).
router.get('/streetmedic-missions', authenticateToken, requirePermission('manageStreetmedic'), (req, res) => {
  res.json({ missions: store.getActiveMedicMissions() });
});

/// DELETE /api/admin/streetmedic-missions/:id — Supprime une mission
/// d'intervention (elle disparaît de la carte ET du suivi d'administration).
router.delete('/streetmedic-missions/:id', authenticateToken, requirePermission('manageStreetmedic'), (req, res) => {
  const ok = store.removeMedicMission(req.params.id);
  if (!ok) return res.status(404).json({ error: 'Mission non trouvée' });
  broadcast('medic_mission_update', {});
  res.json({ success: true });
});

/// GET /api/admin/streetmedic-emergencies — Alertes « 112 » (victimes non
/// soignables sur place signalées par un street-medic).
router.get('/streetmedic-emergencies', authenticateToken, requirePermission('manageStreetmedic'), (req, res) => {
  res.json({ emergencies: store.getEmergencyMedicMissions() });
});

/// POST /api/admin/streetmedic-emergencies/:id/acknowledge — Acquitte une alerte.
router.post('/streetmedic-emergencies/:id/acknowledge', authenticateToken, requirePermission('manageStreetmedic'), (req, res) => {
  const m = store.acknowledgeMedicEmergency(req.params.id);
  if (!m) return res.status(404).json({ error: 'Alerte non trouvée' });
  broadcast('medic_emergency_acknowledged', { missionId: m.id });
  res.json({ success: true, mission: m });
});

/// DELETE /api/admin/streetmedic-emergencies/:id — Supprime définitivement
/// l'alerte « 112 » (acquittée ou non) : elle disparaît de la carte ET de la
/// liste d'administration.
router.delete('/streetmedic-emergencies/:id', authenticateToken, requirePermission('manageStreetmedic'), (req, res) => {
  const ok = store.removeMedicMission(req.params.id);
  if (!ok) return res.status(404).json({ error: 'Alerte non trouvée' });
  broadcast('medic_emergency_removed', { missionId: req.params.id });
  res.json({ success: true });
});

/// GET /api/admin/config — Configuration runtime (réservé admin/superadmin).
router.get('/config', authenticateToken, (req, res) => {
  if (req.user.role !== 'admin' && req.user.role !== 'superadmin') {
    return res.status(403).json({ error: 'Réservé à l\'administrateur principal' });
  }
  res.json(runtimeConfig.publicConfig());
});

/// PUT /api/admin/config — Met à jour la configuration runtime.
router.put('/config', authenticateToken, (req, res) => {
  if (req.user.role !== 'admin' && req.user.role !== 'superadmin') {
    return res.status(403).json({ error: 'Réservé à l\'administrateur principal' });
  }
  const { applied } = runtimeConfig.applyPatch(req.body || {});
  broadcast('config_updated', runtimeConfig.publicConfig());
  log('CONFIG', `Configuration mise à jour : ${applied.join(', ') || 'aucune clé valide'}`);
  res.json({ success: true, applied, config: runtimeConfig.publicConfig() });
});

// ═══════════════════════════════════════════════════════════════════════════
// JOURNAL D'AUDIT — consultable par le SUPERADMIN uniquement
// ═══════════════════════════════════════════════════════════════════════════

/// GET /api/admin/audit-log — Trace de toutes les modifications d'administration.
///
/// Accès STRICTEMENT réservé au superadmin (`requireOwner` : l'Admin Global
/// n'y a pas accès). Filtres (query, tous optionnels) :
///   ?limit=100&offset=0   pagination
///   ?actor=deolin         nom d'utilisateur (sous-chaîne, insensible à la casse)
///   ?role=admin           rôle exact (superadmin|admin|moderator|event_admin|scout|anonyme)
///   ?method=DELETE        méthode HTTP
///   ?status=403           code HTTP
///   ?q=config             recherche libre (action, route, détails, IP…)
///   ?since=2026-12-01&until=2026-12-31   période (ISO 8601)
router.get('/audit-log', authenticateToken, requireOwner, (req, res) => {
  const limit = Math.min(parseInt(req.query.limit, 10) || 100, 500);
  const offset = Math.max(parseInt(req.query.offset, 10) || 0, 0);
  const result = store.getAuditLog({
    limit,
    offset,
    actor: req.query.actor || null,
    role: req.query.role || null,
    method: req.query.method || null,
    status: req.query.status || null,
    q: req.query.q || null,
    since: req.query.since || null,
    until: req.query.until || null,
  });
  res.json(result);
});

module.exports = router;

