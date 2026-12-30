#!/usr/bin/env node
// scripts/dev.mjs
//
// Point d'entrée UNIQUE et cross-platform (Windows / Linux / macOS) pour les
// tâches de développement courantes de StreetPhare.
//
// Remplace la demi-douzaine de scripts `.sh` (Linux/macOS uniquement) et
// `.ps1` (Windows uniquement) qui faisaient la même chose, ainsi que les
// entrées équivalentes de `.vscode/tasks.json`.
//
// Usage :
//   node scripts/dev.mjs <commande> [options]
//   node scripts/dev.mjs --help
//
// Aucune dépendance : uniquement `node:child_process`.

import { spawnSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const isWindows = process.platform === 'win32';

/// Lance une commande dans [cwd] (hérite de la sortie), retourne son code.
function run(cmd, args, cwd = ROOT) {
  const res = spawnSync(cmd, args, {
    cwd,
    stdio: 'inherit',
    shell: isWindows, // flutter/dart/npm sont des .bat/.cmd sous Windows
  });
  if (res.error) {
    console.error(`✖ Impossible de lancer « ${cmd} » : ${res.error.message}`);
    console.error('  Vérifiez que Flutter / Dart / Node sont installés et dans le PATH.');
    return 127;
  }
  return res.status ?? 1;
}

/// Exécute une suite d'étapes [ { label, run: () => code } ] et s'arrête à la
/// première en échec. Retourne le code final (0 si tout est vert).
function pipeline(steps) {
  for (const step of steps) {
    console.log(`\n▶ ${step.label}`);
    const code = step.run();
    if (code !== 0) {
      console.error(`\n✖ Échec : ${step.label} (code ${code})`);
      return code;
    }
  }
  console.log('\n✔ Toutes les étapes sont vertes.');
  return 0;
}

const HELP = `
StreetPhare — scripts/dev.mjs

  node scripts/dev.mjs <commande> [options]

Commandes
  format [--check]      Formate lib/ et test/ (dart format) ; --check : échoue si
                        un fichier doit être reformaté (mode CI)
  analyze [--strict]    Analyse statique (flutter analyze) ; --strict ajoute
                        --fatal-infos
  test [-- <args>]      Tests Flutter (flutter test) ; args transmis tels quels
  coverage [seuil]      Tests + rapport lcov + contrôle du seuil de couverture
                        (cliquet, défaut 18 %, cf. scripts/check_coverage.mjs)
  l10n                  Régénère les traductions (flutter gen-l10n) PUIS
                        reformate lib/l10n (obligatoire pour la CI)
  gen                   flutter pub get + build_runner build
                        --delete-conflicting-outputs (adaptateurs Hive…)
  branding [--check]    Synchronise/vérifie le branding (scripts/sync_branding.js)
  server:lint           ESLint du serveur Node.js (server/, npm run lint)
  server:test           Tests du serveur Node.js (server/, npm test)
  check                 Contrôles rapides : format --check + analyze + branding --check
  ci                    Tout ce que fait la CI : check + tests client avec seuil
                        de couverture + lint + tests serveur

Par défaut : affiche cette aide et sort en code 1.
`.trim();

const [, , command, ...rest] = process.argv;

if (!command || command === '--help' || command === '-h' || command === 'help') {
  console.log(HELP);
  process.exit(command ? 0 : 1);
}

switch (command) {
  case 'format': {
    const check = rest.includes('--check');
    const args = check
      ? ['format', '--output=none', '--set-exit-if-changed', 'lib', 'test']
      : ['format', 'lib', 'test'];
    process.exit(run('dart', args));
    break;
  }

  case 'analyze': {
    const strict = rest.includes('--strict');
    const args = ['analyze', ...(strict ? ['--fatal-infos'] : [])];
    process.exit(run('flutter', args));
    break;
  }

  case 'test': {
    const extra = rest[0] === '--' ? rest.slice(1) : rest;
    process.exit(run('flutter', ['test', ...extra]));
    break;
  }

  case 'coverage': {
    const threshold = rest[0] && !rest[0].startsWith('-') ? rest[0] : '18';
    process.exit(pipeline([
      {
        label: 'Tests Flutter avec couverture (flutter test --coverage)',
        run: () => run('flutter', ['test', '--coverage']),
      },
      {
        label: `Contrôle du seuil de couverture (${threshold} %)`,
        run: () => run('node', ['scripts/check_coverage.mjs', threshold]),
      },
    ]));
    break;
  }

  case 'l10n': {
    process.exit(pipeline([
      { label: 'Génération des traductions (flutter gen-l10n)', run: () => run('flutter', ['gen-l10n']) },
      // Le générateur n'applique pas `dart format` : sans cette étape, le
      // contrôle CI `dart format --set-exit-if-changed` échoue (cf. l10n.yaml).
      { label: 'Reformatage de lib/l10n (dart format)', run: () => run('dart', ['format', 'lib/l10n']) },
    ]));
    break;
  }

  case 'gen': {
    process.exit(pipeline([
      { label: 'Dépendances (flutter pub get)', run: () => run('flutter', ['pub', 'get']) },
      {
        label: 'Génération de code (build_runner)',
        run: () => run('dart', ['run', 'build_runner', 'build', '--delete-conflicting-outputs']),
      },
    ]));
    break;
  }

  case 'branding': {
    const args = ['scripts/sync_branding.js', ...(rest.includes('--check') ? ['--check'] : [])];
    process.exit(run('node', args));
    break;
  }

  case 'server:lint':
  case 'server:test': {
    const script = command === 'server:lint' ? 'lint' : 'test';
    process.exit(run('npm', ['run', script], path.join(ROOT, 'server')));
    break;
  }

  case 'check': {
    process.exit(pipeline([
      {
        label: 'Format (vérification)',
        run: () => run('dart', ['format', '--output=none', '--set-exit-if-changed', 'lib', 'test']),
      },
      { label: 'Analyse statique', run: () => run('flutter', ['analyze']) },
      { label: 'Branding (vérification)', run: () => run('node', ['scripts/sync_branding.js', '--check']) },
    ]));
    break;
  }

  case 'ci': {
    process.exit(pipeline([
      {
        label: 'Format (vérification)',
        run: () => run('dart', ['format', '--output=none', '--set-exit-if-changed', 'lib', 'test']),
      },
      { label: 'Analyse statique', run: () => run('flutter', ['analyze']) },
      { label: 'Branding (vérification)', run: () => run('node', ['scripts/sync_branding.js', '--check']) },
      { label: 'Tests Flutter avec couverture', run: () => run('flutter', ['test', '--coverage']) },
      {
        label: 'Contrôle du seuil de couverture (18 %)',
        run: () => run('node', ['scripts/check_coverage.mjs', '18']),
      },
      { label: 'ESLint serveur', run: () => run('npm', ['run', 'lint'], path.join(ROOT, 'server')) },
      { label: 'Tests serveur', run: () => run('npm', ['run', 'test'], path.join(ROOT, 'server')) },
    ]));
    break;
  }

  default: {
    console.error(`Commande inconnue : « ${command} »\n`);
    console.log(HELP);
    process.exit(1);
  }
}
