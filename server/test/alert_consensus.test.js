// server/test/alert_consensus.test.js
//
// Validation automatique d'un signalement dès que le consensus est atteint
// (≥ 3 votes distincts) : fusion anti-doublon (sync-push / POST /alerts),
// upsert, vote explicite, vérification de proximité, non-régression.
//
// Lancement : node --test server/test/alert_consensus.test.js

const path = require('path');
const os = require('os');
const fs = require('fs');

// Base ISOLÉE : ne jamais toucher au vrai server/data/store.json.
const STORE_FILE = path.join(
  os.tmpdir(), `streetphare-store-test-${process.pid}.json`,
);
process.env.STORE_PATH = STORE_FILE;

const test = require('node:test');
const { after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const store = require('../src/store.js');

function makeAlert(id, overrides = {}) {
  return {
    id,
    type: 'police',
    lat: 50.48263,
    lng: 4.53903,
    status: 'pending',
    votes: [],
    ...overrides,
  };
}

beforeEach(() => {
  store.alerts = [];
  store.tombstones = [];
});

test('1 vote : le signalement reste `pending`', () => {
  const a = store.addAlert(makeAlert('a1', { votes: ['u1'] }));
  assert.equal(a.status, 'pending');
  assert.equal(store.getActiveAlerts().some((x) => x.id === 'a1'), false);
});

test('fusion anti-doublon (sync-push) : 3e utilisateur → `validated` automatique', () => {
  // 1) Utilisateur 1 crée le signalement.
  const first = store.addAlert(makeAlert('a1', { votes: ['u1'] }));
  assert.equal(first.status, 'pending');

  // 2) Utilisateur 2 signale le même endroit → fusion (2 votes, pending).
  const merged2 = store.mergeNearbyIdentical(
    makeAlert('a2', { votes: ['u2'] }),
  );
  assert.ok(merged2, 'la fusion doit avoir lieu');
  assert.equal(merged2.id, 'a1');
  assert.equal(merged2.votes.length, 2);
  assert.equal(merged2.status, 'pending');

  // 3) Utilisateur 3 → 3 votes → validation automatique.
  const merged3 = store.mergeNearbyIdentical(
    makeAlert('a3', { votes: ['u3'] }),
  );
  assert.ok(merged3);
  assert.equal(merged3.votes.length, 3);
  assert.equal(merged3.status, 'validated');
  assert.ok(merged3.validatedAt, 'validatedAt doit être renseigné');
  assert.equal(store.getActiveAlerts().some((x) => x.id === 'a1'), true);
});

test('upsert (même id, nouveau vote) : 3e vote → `validated`', () => {
  store.addAlert(makeAlert('b1', { votes: ['u1'] }));
  store.addAlert(makeAlert('b1', { votes: ['u1', 'u2'] }));
  assert.equal(store.alerts[0].status, 'pending');
  store.addAlert(makeAlert('b1', { votes: ['u1', 'u2', 'u3'] }));
  assert.equal(store.alerts[0].status, 'validated');
});

test('un upsert obsolète ne rétrograde jamais un signalement `validated`', () => {
  store.addAlert(makeAlert('c1', { votes: ['u1', 'u2', 'u3'] }));
  assert.equal(store.alerts[0].status, 'validated');
  // Copie locale tardive encore `pending` / `active`.
  store.addAlert(makeAlert('c1', { votes: ['u1', 'u2', 'u3'], status: 'pending' }));
  assert.equal(store.alerts[0].status, 'validated');
  store.addAlert(makeAlert('c1', { votes: ['u1', 'u2', 'u3'], status: 'active' }));
  assert.equal(store.alerts[0].status, 'validated');
});

test('recordValidationVote : vote de proximité sur `pending` (2 votes) → `validated`', () => {
  store.addAlert(makeAlert('d1', { votes: ['u1', 'u2'] }));
  const res = store.recordValidationVote('d1', 'u3', true);
  assert.equal(res.validated, true);
  assert.equal(res.votesCount, 3);
  assert.equal(res.alert.status, 'validated');
});

test('recordValidationVote : un vote ne ressuscite pas un signalement rejeté', () => {
  const alert = store.addAlert(makeAlert('e1', { votes: [] }));
  alert.status = 'rejected';
  const res = store.recordValidationVote('e1', 'u1', true);
  assert.equal(res.purged, true);
  assert.equal(res.validated, false);
  assert.equal(alert.status, 'rejected');
});

test('validation éclaireur (scoutValidated) : `validated` immédiat sans vote', () => {
  const a = store.addAlert(
    makeAlert('f1', { votes: [], scoutValidated: true }),
  );
  assert.equal(a.status, 'validated');
});

test('addVotes (simulation) : franchissement du seuil → `validated`', () => {
  store.addAlert(makeAlert('g1', { votes: ['u1'] }));
  store.addVotes('g1', ['u2', 'u3']);
  assert.equal(store.alerts[0].status, 'validated');
});

after(() => {
  if (store._saveTimer) {
    clearTimeout(store._saveTimer);
    store._saveTimer = null;
  }
  try {
    fs.unlinkSync(STORE_FILE);
  } catch (_) {}
});
