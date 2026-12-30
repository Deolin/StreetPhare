// server/src/routes/streetmedic.js
//
// Routes « street-medic » (médecins de rue volontaires), montées sous
// /api/streetmedic.
//
// 🔒 Toutes les routes exigent un JETON D'IDENTITÉ (middleware/identity.js) :
// l'identité de l'appelant vient du jeton signé par le serveur, jamais d'un
// `userId` fourni dans le corps ou la query (qui pouvait être usurpé par
// n'importe qui connaissant l'identifiant, celui-ci étant diffusé en clair
// dans les charges utiles mesh). Un `userId` encore présent dans la requête
// est toléré s'il correspond à l'identité, refusé (403) sinon.
//
// Les diffusions temps réel de ces données (position du blessé, position des
// volontaires) partent vers les seuls clients d'ADMINISTRATION (`broadcast`
// et non plus `broadcastToAll`) : les clients mobiles, eux, interrogent
// l'API avec leur jeton (polling 20 s côté application).

const express = require('express');
const store = require('../store');
const { broadcast } = require('../services/broadcast');
const { requireIdentity } = require('../middleware/identity');

const router = express.Router();

// Toutes les routes exigent une identité valide (401 sinon).
router.use(requireIdentity);

/// Identité de l'appelant, issue du jeton signé par le serveur.
function callerId(req) {
  return req.identity.userId;
}

/// Refuse une requête qui prétend agir pour un autre utilisateur.
/// Retourne `true` si la requête a été rejetée (réponse 403 déjà envoyée).
function rejectForeignUserId(req, res) {
  const supplied = (req.body && req.body.userId) ?? (req.query && req.query.userId);
  if (supplied == null) return false;
  if (String(supplied) === callerId(req)) return false;
  res.status(403).json({ error: 'userId ne correspond pas à l\'identité du jeton' });
  return true;
}

/// Champs d'un street-medic exposables sur la carte : jamais le message de
/// contact ni le bloc chiffré associé (destinés aux administrateurs).
function sanitizeStreetMedic(sm) {
  return {
    id: sm.id,
    userId: sm.userId,
    status: sm.status,
    lat: sm.lat,
    lng: sm.lng,
    sharing: sm.sharing,
    eventId: sm.eventId,
    updatedAt: sm.updatedAt,
    stale: sm.stale,
  };
}

/// POST /api/streetmedic/request — Demande de statut street-medic.
/// Body: { eventId?, lat?, lng?, contactCipher?, contactMessage? }
router.post('/request', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  const { eventId, lat, lng, contactCipher, contactMessage } = req.body || {};
  const sm = store.requestStreetMedic({
    userId: callerId(req),
    eventId,
    lat,
    lng,
    contactMessage,
    contactCipher,
  });
  broadcast('streetmedic_request', { streetmedic: sm });
  res.status(201).json({ success: true, streetmedic: sm });
});

/// GET /api/streetmedic/me — Statut street-medic de l'appelant.
router.get('/me', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  res.json({ streetmedic: store.getStreetMedicByUser(callerId(req)) });
});

/// POST /api/streetmedic/position — Signale la position / active le partage.
/// Body: { lat, lng, sharing, eventId? }
router.post('/position', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  const { lat, lng, sharing, eventId } = req.body || {};
  const sm = store.reportStreetMedicPosition(callerId(req), { lat, lng, sharing, eventId });
  if (!sm) return res.status(403).json({ error: 'Statut street-medic non autorisé' });
  // Positions des volontaires → administrateurs uniquement (voir en-tête).
  broadcast('streetmedics_changed', { streetmedics: store.getActiveStreetMedics().map(sanitizeStreetMedic) });
  res.json({ success: true, streetmedic: sm });
});

/// GET /api/streetmedic/active — Positions des street-medics actifs
/// (partage explicitement activé), pour les clients authentifiés.
router.get('/active', (req, res) => {
  const list = store.getActiveStreetMedics().map(sanitizeStreetMedic);
  res.json({ streetmedics: list, count: list.length });
});

// ── Missions d'intervention ────────────────────────────────────────────

/// POST /api/streetmedic/missions — Appeler le street-medic le plus proche.
/// Body: { lat, lng, note? }
router.post('/missions', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  const { lat, lng, note } = req.body || {};
  if (lat == null || lng == null) return res.status(400).json({ error: 'lat, lng requis' });
  const mission = store.createMedicMission({
    callerUserId: callerId(req),
    lat: Number(lat),
    lng: Number(lng),
    note,
  });
  if (!mission) return res.status(404).json({ error: 'Aucun street-medic disponible à proximité' });
  broadcast('medic_mission_update', { mission });
  res.status(201).json({ success: true, mission });
});

/// GET /api/streetmedic/missions — Missions de l'appelant (blessé ou medic).
router.get('/missions', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  const userId = callerId(req);
  res.json({
    missions: store.getAllMissionsForUser(userId),
    active: store.getActiveMissionForMedic(userId),
  });
});

/// GET /api/streetmedic/missions/:id — Statut d'une mission.
/// Réservé aux deux parties (appelant ou medic assigné) ; 404 sinon, pour
/// ne pas révéler l'existence d'une mission à un tiers.
router.get('/missions/:id', (req, res) => {
  const m = store.getMissionById(req.params.id);
  const userId = callerId(req);
  if (!m || (m.callerUserId !== userId && m.medicId !== userId)) {
    return res.status(404).json({ error: 'Mission non trouvée' });
  }
  res.json({ mission: m });
});

/// POST /api/streetmedic/missions/:id/accept — Le medic accepte la mission.
/// Body: { lat?, lng? }
router.post('/missions/:id/accept', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  const { lat, lng } = req.body || {};
  const m = store.acceptMedicMission(req.params.id, callerId(req), lat, lng);
  if (!m) return res.status(404).json({ error: 'Mission non trouvée ou déjà traitée' });
  broadcast('medic_mission_update', { mission: m });
  broadcast('medic_alerted', { medicId: m.medicId, missionId: m.id });
  res.json({ success: true, mission: m });
});

/// POST /api/streetmedic/missions/:id/refuse — Refuse, passe au medic suivant.
router.post('/missions/:id/refuse', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  const m = store.refuseMedicMission(req.params.id, callerId(req));
  if (!m) return res.status(404).json({ error: 'Mission non trouvée ou déjà traitée' });
  broadcast('medic_mission_update', { mission: m });
  res.json({ success: true, mission: m });
});

/// POST /api/streetmedic/missions/:id/complete — Intervention terminée.
/// Body: { outcome? } où outcome = 'treated' | 'emergency'.
///   'emergency' → victime non soignable : l'alerte remonte à l'administration.
router.post('/missions/:id/complete', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  const { outcome } = req.body || {};
  const m = store.completeMedicMission(req.params.id, callerId(req), outcome || 'treated');
  if (!m) return res.status(404).json({ error: 'Mission non trouvée' });
  broadcast('medic_mission_update', { mission: m });
  if (m.outcome === 'emergency') {
    broadcast('medic_emergency', { mission: m });
  }
  res.json({ success: true, mission: m });
});

/// POST /api/streetmedic/missions/:id/cancel — Le blessé annule son appel.
router.post('/missions/:id/cancel', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  const m = store.cancelMedicMissionByCaller(req.params.id, callerId(req));
  if (!m) return res.status(404).json({ error: 'Mission non trouvée' });
  broadcast('medic_mission_update', { mission: m });
  res.json({ success: true, mission: m });
});

/// POST /api/streetmedic/missions/:id/track — Le blessé met à jour sa position.
/// Body: { lat, lng }
router.post('/missions/:id/track', (req, res) => {
  if (rejectForeignUserId(req, res)) return;
  const { lat, lng } = req.body || {};
  if (lat == null || lng == null) {
    return res.status(400).json({ error: 'lat, lng requis' });
  }
  const m = store.trackMedicMissionInjured(req.params.id, callerId(req), Number(lat), Number(lng));
  if (!m) return res.status(404).json({ error: 'Mission non trouvée' });
  broadcast('medic_mission_update', { mission: m });
  res.json({ success: true, mission: m });
});

// ── Timeout de réponse (30 s) : réaffectation + notification du medic ───
// Le store émet cet événement quand un street-medic ne répond pas à temps :
// on propage la mission réaffectée ET on prévient le medic silencieux.
store.on('medic_mission_timeout', ({ mission, timedOutMedicId }) => {
  broadcast('medic_mission_update', { mission });
  broadcast('medic_mission_timeout', { mission, timedOutMedicId });
});

module.exports = router;
