// server/eslint.config.js
//
// Configuration ESLint (flat config, ESLint 9+) du serveur Node.js.
//
// Périmètre volontairement minimal (audit §3.4) : détecter les erreurs
// réelles sans imposer un style (aucune règle de mise en forme).
//
//   npm run lint        → vérifie server/ (src, test, scripts, configs)
//   npm run lint:fix    → corrige ce qui est auto-corrigeable
//
// Le job CI `Lint des scripts & workflows` exécute `npm run lint`.

const globals = require('globals');

module.exports = [
  {
    // Dossiers générés / données d'exécution / dépendances.
    ignores: ['node_modules/**', 'dist/**', 'build/**', 'data/**', 'logs/**', 'otp/**'],
  },
  {
    files: ['**/*.js'],
    languageOptions: {
      ecmaVersion: 2024,
      sourceType: 'commonjs',
      globals: { ...globals.node },
    },
    rules: {
      // ── Erreurs réelles ────────────────────────────────────────────────
      'no-undef': 'error',
      'no-unused-vars': [
        'error',
        {
          args: 'after-used',
          argsIgnorePattern: '^_', // `(req, res, _next, options)` d'Express
          varsIgnorePattern: '^_',
          caughtErrors: 'none', // `catch (_) {}` volontaire reste permis
          ignoreRestSiblings: true,
        },
      ],
      'no-prototype-builtins': 'error',
      'no-eval': 'error',
      'no-implied-eval': 'error',
      'no-var': 'error',
      'no-dupe-keys': 'error',
      'no-dupe-args': 'error',
      'no-unreachable': 'error',
      'no-const-assign': 'error',
      'no-self-assign': 'error',
      'no-cond-assign': 'error',
      // `==` toléré uniquement pour `== null` / `!= null` (test null-ou-undef).
      eqeqeq: ['error', 'smart'],
    },
  },
  {
    // Scripts du dashboard d'administration : scripts « classiques » exécutés
    // dans le navigateur (pas des modules). Beaucoup de fonctions de premier
    // niveau sont appelées depuis des attributs `onclick="…"` générés dans des
    // chaînes HTML (`events-editor.js`) : elles sont donc « globales » et
    // ESLint ne peut pas voir l'appel. On ne signale que les variables LOCALES
    // inutilisées.
    files: ['public/**/*.js'],
    languageOptions: {
      ecmaVersion: 2024,
      sourceType: 'script',
      globals: {
        ...globals.browser,
        // Globals fournis par la page qui charge le script :
        L: 'readonly', // bibliothèque Leaflet (balise <script> de admin/index.html)
        escapeHtml: 'readonly', // admin/index.html:1944
        notify: 'readonly', // admin/index.html:847
        map: 'writable', // instance Leaflet — admin/index.html:524
        adminToken: 'writable', // jeton d'admin — admin/index.html:523, config.html:96
      },
    },
    rules: {
      'no-unused-vars': [
        'error',
        { vars: 'local', args: 'after-used', argsIgnorePattern: '^_', caughtErrors: 'none' },
      ],
    },
  },
];
