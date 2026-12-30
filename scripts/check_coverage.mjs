#!/usr/bin/env node
// scripts/check_coverage.mjs
//
// Contrôle du seuil de couverture de lignes du client Flutter.
//
// Lit `coverage/lcov.info` (produit par `flutter test --coverage`) et échoue
// (exit 1) si la couverture de lignes est inférieure au seuil demandé.
//
// Usage :
//   node scripts/check_coverage.mjs <seuil>        # ex. 30  (pourcentage)
//   node scripts/check_coverage.mjs                # seuil par défaut (35)
//
// Le seuil est un CLIQUET : il ne doit jamais baisser dans la CI (le relever
// quand la couverture progresse). Les fichiers générés (`lib/l10n/*`) sont
// exclus du calcul.

import fs from 'node:fs';
import path from 'node:path';

const DEFAULT_THRESHOLD = 35;
const LCOV_PATH = path.join(process.cwd(), 'coverage', 'lcov.info');

/// Chemins exclus du calcul (code généré).
const EXCLUDED_PATH_PARTS = [`${path.sep}lib${path.sep}l10n${path.sep}`];

const arg = process.argv[2];
const threshold = arg ? Number(arg) : DEFAULT_THRESHOLD;

if (!Number.isFinite(threshold) || threshold < 0 || threshold > 100) {
  console.error(`Seuil invalide : « ${arg} » (attendu : nombre entre 0 et 100)`);
  process.exit(2);
}

if (!fs.existsSync(LCOV_PATH)) {
  console.error(`Fichier introuvable : ${LCOV_PATH}`);
  console.error('Lancez d\'abord : flutter test --coverage');
  process.exit(2);
}

const lines = fs.readFileSync(LCOV_PATH, 'utf-8').split(/\r?\n/);

let currentFile = null;
let excludeCurrent = false;
let linesFound = 0;
let linesHit = 0;
const perFile = [];

for (const line of lines) {
  if (line.startsWith('SF:')) {
    currentFile = line.slice(3).trim();
    excludeCurrent = EXCLUDED_PATH_PARTS.some((part) => currentFile.includes(part));
    continue;
  }
  if (line.startsWith('LF:')) {
    if (!excludeCurrent) linesFound += Number(line.slice(3));
    continue;
  }
  if (line.startsWith('LH:')) {
    if (!excludeCurrent) linesHit += Number(line.slice(3));
    continue;
  }
  if (line === 'end_of_record') {
    // (agrégats par fichier calculés après la boucle si besoin)
    perFile.push({ file: currentFile, exclude: excludeCurrent });
    currentFile = null;
    excludeCurrent = false;
  }
}

const pct = linesFound > 0 ? (linesHit / linesFound) * 100 : 0;
const shown = pct.toFixed(2);

console.log(`Couverture de lignes (hors lib/l10n) : ${shown} % (${linesHit}/${linesFound})`);
console.log(`Seuil requis : ${threshold} %`);

if (pct < threshold) {
  console.error(`✖ Couverture insuffisante : ${shown} % < ${threshold} %`);
  process.exit(1);
}
console.log('✔ Seuil de couverture respecté.');
