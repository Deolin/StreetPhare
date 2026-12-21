// server/test/mesh_backlog.test.js
//
// Backlog store-and-forward du relay /mesh : les messages de bruit
// (ping, ack, gossip, alert_request) ne doivent PAS être persistés, sinon
// ils evincent les vrais messages chat/alertes du `welcome` (50 entrées)
// et cassent le rattrapage après une déconnexion.

const path = require('path');
const os = require('os');
const fs = require('fs');

const STORE_FILE = path.join(
  os.tmpdir(), `streetphare-mesh-backlog-test-${process.pid}.json`,
);
process.env.STORE_PATH = STORE_FILE;

const test = require('node:test');
const { after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const store = require('../src/store.js');

beforeEach(() => {
  store.meshMessages = [];
  store.meshSeq = 0;
});

test('ping / ack / gossip / alert_request ne polluent pas le backlog', () => {
  assert.equal(store.addMeshMessage({ kind: 'ping', id: 'sp-x' }), null);
  assert.equal(store.addMeshMessage({ kind: 'ack', mid: 'm-1' }), null);
  assert.equal(store.addMeshMessage({ kind: 'gossip', ids: ['a'] }), null);
  assert.equal(store.addMeshMessage({ kind: 'alert_request', ids: ['a'] }), null);
  assert.equal(store.meshMessages.length, 0);
  assert.equal(store.meshSeq, 0);
});

test('les messages chat et alertes restent dans le backlog', () => {
  const chat = store.addMeshMessage({
    kind: 'hive_p2p_message',
    payload: { id: 'm-chat-1', content: 'salut' },
    sender_id: 'sp-1',
  });
  const envelope = store.addMeshMessage({
    v: 1,
    mid: 'm-env-1',
    kind: 'alert',
    d: { id: 'alert-1' },
    sender_id: 'sp-2',
  });
  assert.ok(chat, 'un message chat doit être persisté (rattrapage)');
  assert.ok(envelope, 'une enveloppe fiable d\'alerte doit être persistée');
  assert.equal(store.meshMessages.length, 2);
  assert.equal(store.meshMessages[0].kind, 'hive_p2p_message');
  assert.equal(store.meshMessages[1].kind, 'alert');
});

test('getMeshMessagesSince retient le chat pour le welcome', () => {
  store.addMeshMessage({ kind: 'ping', id: 'sp-1' });
  store.addMeshMessage({
    kind: 'hive_p2p_message',
    payload: { id: 'm-chat-2', content: 'coucou' },
    sender_id: 'sp-1',
  });
  const missed = store.getMeshMessagesSinceSeq(0);
  assert.equal(missed.length, 1);
  assert.equal(missed[0].kind, 'hive_p2p_message');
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
