// server/test/versionCheck.test.js
//
// Kill switch applicatif : contenu de la réponse de `GET /api/version/check`
// (consommée au démarrage par l'application Flutter) et validation runtime
// des paramètres `versionCheck.*` (version minimale semver, URL de mise à
// jour, message, coupe-circuit `enabled`).
//
// Lancement : node --test server/test/versionCheck.test.js
//
// NB : `applyPatch(..., { persist: false })` — les tests ne doivent JAMAIS
// écrire dans `server/data/runtime-config.json` (fichier d'exploitation).

const test = require('node:test');
const assert = require('node:assert/strict');

const runtimeConfig = require('../src/runtimeConfig');
const {
  buildVersionCheckResponse,
  NO_MINIMUM,
} = require('../src/services/versionCheck');

/// Remet la configuration runtime dans un état connu (sans persister).
function reset(overrides = {}) {
  runtimeConfig.applyPatch(
    {
      versionCheck: {
        enabled: true,
        minRequired: NO_MINIMUM,
        updateUrl: 'https://github.com/Deolin/StreetPhare/releases',
        message: '',
        ...overrides,
      },
    },
    { persist: false },
  );
}

test('état par défaut : la réponse ne bloque aucune version', () => {
  reset();
  const res = buildVersionCheckResponse();
  assert.equal(res.min_required, NO_MINIMUM);
  assert.equal(res.enabled, true);
  assert.equal(res.message, '');
  assert.match(res.url, /^https:\/\//);
  assert.ok(!Number.isNaN(Date.parse(res.server_time)));
});

test('minRequired est renvoyé tel quel dans min_required', () => {
  reset({ minRequired: '0.6.2-alpha' });
  assert.equal(buildVersionCheckResponse().min_required, '0.6.2-alpha');
});

test('enabled=false : coupe-circuit → min_required retombe à 0.0.0', () => {
  reset({ minRequired: '9.9.9', enabled: false });
  const res = buildVersionCheckResponse();
  assert.equal(res.enabled, false);
  assert.equal(res.min_required, NO_MINIMUM);
});

test('le message administrateur est transmis au client', () => {
  reset({ minRequired: '0.6.2-alpha', message: 'Faille critique : MAJ obligatoire' });
  assert.equal(buildVersionCheckResponse().message, 'Faille critique : MAJ obligatoire');
});

test('runtimeConfig : semver invalide est ignorée (valeur précédente conservée)', () => {
  reset({ minRequired: '0.6.2-alpha' });
  const { applied } = runtimeConfig.applyPatch(
    { versionCheck: { minRequired: 'pas-une-version' } },
    { persist: false },
  );
  assert.deepEqual(applied, []);
  assert.equal(runtimeConfig.publicConfig().versionCheck.minRequired, '0.6.2-alpha');
});

test('runtimeConfig : préfixe « v » accepté et normalisé', () => {
  reset();
  const { applied } = runtimeConfig.applyPatch(
    { versionCheck: { minRequired: 'v0.7.0' } },
    { persist: false },
  );
  assert.deepEqual(applied, ['versionCheck']);
  assert.equal(runtimeConfig.publicConfig().versionCheck.minRequired, '0.7.0');
});

test('runtimeConfig : URL non http(s) refusée', () => {
  reset({ updateUrl: 'https://ok.example/up' });
  runtimeConfig.applyPatch(
    { versionCheck: { updateUrl: 'javascript:alert(1)' } },
    { persist: false },
  );
  assert.equal(runtimeConfig.publicConfig().versionCheck.updateUrl, 'https://ok.example/up');
});

test('runtimeConfig : message de plus de 300 caractères refusé', () => {
  reset({ message: 'court' });
  runtimeConfig.applyPatch(
    { versionCheck: { message: 'x'.repeat(301) } },
    { persist: false },
  );
  assert.equal(runtimeConfig.publicConfig().versionCheck.message, 'court');
});

test('runtimeConfig : enabled accepte un booléen ou une chaîne', () => {
  reset({ enabled: true });
  runtimeConfig.applyPatch({ versionCheck: { enabled: false } }, { persist: false });
  assert.equal(runtimeConfig.publicConfig().versionCheck.enabled, false);

  runtimeConfig.applyPatch({ versionCheck: { enabled: 'true' } }, { persist: false });
  assert.equal(runtimeConfig.publicConfig().versionCheck.enabled, true);

  runtimeConfig.applyPatch({ versionCheck: { enabled: 'off' } }, { persist: false });
  assert.equal(runtimeConfig.publicConfig().versionCheck.enabled, false);
});
