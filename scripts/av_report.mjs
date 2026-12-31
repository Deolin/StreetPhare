#!/usr/bin/env node
// scripts/av_report.mjs
//
// Rapport d'analyse antivirus et empreintes SHA-256 des fichiers d'une release.
//
// Usage :
//   node scripts/av_report.mjs generate <dossier-des-assets> <tag>
//   node scripts/av_report.mjs attach   <tag>
//
// Mode `generate` (job `release`, AVANT la publication) :
//   1. calcule la taille et l'empreinte SHA-256 de chaque fichier `streetphare-*` ;
//   2. lit le résultat ClamAV (`clamav-status.txt` / `clamav-scan.log`, produits
//      par `scripts/av_clamav_scan.sh`) ;
//   3. interroge VirusTotal si le secret `VIRUSTOTAL_API_KEY` est configuré
//      (rapport par empreinte, sinon téléversement puis attente de l'analyse) ;
//   4. écrit `SHA256SUMS.txt` et `antivirus-report.txt` (assets publiés dans la
//      release) ainsi que `av-section.md` (section Markdown des notes).
//
//   Code de sortie 1 (publication bloquée) si :
//     - ClamAV a détecté un fichier infecté ;
//     - VirusTotal remonte >= 3 moteurs « malicious » (seuil : les faux positifs
//       d'un moteur isolé sont fréquents sur un binaire non signé).
//
// Mode `attach` (APRÈS la création de la release) : insère `av-section.md` dans
// les notes de release, entre les marqueurs `<!-- AV-SCAN:START -->` et
// `<!-- AV-SCAN:END -->`. Idempotent : une ré-exécution remplace la section
// précédente au lieu de la dupliquer.
//
// Aucune dépendance externe : `node:fs`, `node:crypto`, `node:path`,
// `node:child_process` et `fetch` (Node >= 18). La CLI `gh` (pré-installée sur
// les runners GitHub) n'est utilisée qu'en mode `attach`.

import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

/// Seuls les fichiers publiés nous intéressent (les rapports ne se scannent pas).
const ASSET_PATTERN = /^streetphare-/;
const REPORT_FILES = new Set(['SHA256SUMS.txt', 'antivirus-report.txt']);

const CHECKSUM_FILE = 'SHA256SUMS.txt';
const REPORT_FILE = 'antivirus-report.txt';
const SECTION_FILE = 'av-section.md';

const START_MARKER = '<!-- AV-SCAN:START -->';
const END_MARKER = '<!-- AV-SCAN:END -->';

/// VirusTotal — API publique gratuite (sans compte payant) :
/// 4 requêtes/minute, 500/jour, fichier <= 650 Mo. Au-delà de 32 Mo il faut
/// passer par `/files/upload_url` (téléversement en deux temps).
const VT_API = 'https://www.virustotal.com/api/v3';
const VT_RATE_LIMIT_MS = 16_000;
const VT_DIRECT_UPLOAD_MAX = 32 * 1024 * 1024;
/// Attente maximale de la fin d'une analyse (une par fichier).
const VT_ANALYSIS_TIMEOUT_MS = 3 * 60 * 1000;
/// Budget TOTAL consacré à VirusTotal pour une release : au-delà, les fichiers
/// restants sont marqués « délai dépassé » et le job continue. Sans ce plafond,
/// une file d'attente VirusTotal lente ferait expirer le job `release`
/// (timeout 35 min) et bloquerait la publication de la release.
///
/// Mesuré sur v0.7.1-alpha (6 fichiers, API publique 4 req/min) : ~2 min 30 par
/// fichier (rapport + téléversement + attente de l'analyse) → 12 min couvrent
/// les 6 fichiers.
const VT_TOTAL_BUDGET_MS = 12 * 60 * 1000;
const VT_MAX_MALICIOUS = 3;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/// Empreinte SHA-256 d'un fichier, lue en flux (les APK dépassent 30 Mo).
function sha256File(file) {
  const hash = crypto.createHash('sha256');
  const fd = fs.openSync(file, 'r');
  try {
    const buffer = Buffer.allocUnsafe(1024 * 1024);
    let read;
    while ((read = fs.readSync(fd, buffer, 0, buffer.length, null)) > 0) {
      hash.update(buffer.subarray(0, read));
    }
  } finally {
    fs.closeSync(fd);
  }
  return hash.digest('hex');
}

/// Taille lisible (Mo, une décimale) — utilisée dans le rapport et les notes.
function humanSize(bytes) {
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} Mo`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(0)} Ko`;
  return `${bytes} o`;
}

/// Liste triée des assets à analyser.
function listAssets(dir) {
  return fs
    .readdirSync(dir, { withFileTypes: true })
    .filter((entry) => entry.isFile() && ASSET_PATTERN.test(entry.name) && !REPORT_FILES.has(entry.name))
    .map((entry) => entry.name)
    .sort();
}

/// Lit `clamav-status.txt` + `clamav-scan.log` (cf. scripts/av_clamav_scan.sh).
/// `results` associe le nom du fichier à la ligne rendue par clamscan
/// (« OK », « Eicar-Test-Signature FOUND », …).
function readClamav(statusFile = 'clamav-status.txt', logFile = 'clamav-scan.log') {
  const status = { exitCode: null, engine: '', signatures: '', date: '', results: new Map() };

  if (fs.existsSync(statusFile)) {
    for (const line of fs.readFileSync(statusFile, 'utf8').split(/\r?\n/)) {
      const match = /^([a-z_]+)=(.*)$/.exec(line.trim());
      if (!match) continue;
      const [, key, value] = match;
      if (key === 'exit_code') status.exitCode = Number(value);
      if (key === 'engine') status.engine = value;
      if (key === 'signatures') status.signatures = value;
      if (key === 'signature_date') status.date = value;
    }
  }

  if (fs.existsSync(logFile)) {
    for (const line of fs.readFileSync(logFile, 'utf8').split(/\r?\n/)) {
      const match = /^(.+): (OK|.*FOUND)\s*$/.exec(line);
      if (match) status.results.set(path.basename(match[1].trim()), match[2].trim());
    }
  }

  // 0 = propre, 1 = infection détectée ; 2 ou absent = analyse non exécutée.
  status.executed = status.exitCode === 0 || status.exitCode === 1;
  status.infected = status.exitCode === 1;
  return status;
}

/// Espacement des appels VirusTotal (quota de l'API publique : 4/minute).
let lastVtCall = 0;

async function vtFetch(url, options = {}) {
  const wait = VT_RATE_LIMIT_MS - (Date.now() - lastVtCall);
  if (wait > 0) await sleep(wait);
  lastVtCall = Date.now();
  return fetch(url, {
    ...options,
    headers: { 'x-apikey': process.env.VIRUSTOTAL_API_KEY, ...(options.headers || {}) },
  });
}

/// Statistiques d'analyse, quel que soit l'objet source :
/// `/analyses/{id}` expose `stats`, `/files/{hash}` expose `last_analysis_stats`.
function vtSummary(attributes) {
  const stats = attributes.stats || attributes.last_analysis_stats || {};
  const malicious = stats.malicious || 0;
  const suspicious = stats.suspicious || 0;
  const undetected = stats.undetected || 0;
  const harmless = stats.harmless || 0;
  return { malicious, suspicious, undetected, harmless, total: malicious + suspicious + undetected + harmless };
}

/// Rapport VirusTotal d'un fichier : d'abord par empreinte (gratuit, instantané
/// si le fichier est déjà connu), sinon téléversement + attente de l'analyse.
async function vtScanFile(file, sha256) {
  const report = await vtFetch(`${VT_API}/files/${sha256}`);
  if (report.ok) {
    return vtSummary((await report.json()).data.attributes);
  }
  if (report.status !== 404) {
    throw new Error(`VirusTotal GET /files/${sha256} → HTTP ${report.status}`);
  }

  const { size } = fs.statSync(file);
  let uploadUrl = `${VT_API}/files`;
  if (size > VT_DIRECT_UPLOAD_MAX) {
    const urlResponse = await vtFetch(`${VT_API}/files/upload_url`);
    if (!urlResponse.ok) throw new Error(`VirusTotal GET /files/upload_url → HTTP ${urlResponse.status}`);
    uploadUrl = (await urlResponse.json()).data;
  }

  const form = new FormData();
  form.append('file', new Blob([fs.readFileSync(file)]), path.basename(file));
  const uploadResponse = await vtFetch(uploadUrl, { method: 'POST', body: form });
  if (!uploadResponse.ok) {
    throw new Error(`VirusTotal POST ${path.basename(file)} → HTTP ${uploadResponse.status}`);
  }
  const analysisId = (await uploadResponse.json()).data.id;

  const deadline = Date.now() + VT_ANALYSIS_TIMEOUT_MS;
  while (Date.now() < deadline) {
    const analysis = await vtFetch(`${VT_API}/analyses/${analysisId}`);
    if (analysis.ok) {
      const data = (await analysis.json()).data;
      if (data.attributes.status === 'completed') return vtSummary(data.attributes);
    }
  }
  throw new Error(`VirusTotal : analyse de ${path.basename(file)} non terminée dans le délai imparti`);
}

/// Analyse VirusTotal de tous les assets. Retourne une Map nom → résultat, ou
/// `null` si le secret `VIRUSTOTAL_API_KEY` n'est pas configuré (le rapport
/// l'indique explicitement, plutôt que de laisser croire à une analyse).
async function virustotalScan(assets, dir) {
  if (!process.env.VIRUSTOTAL_API_KEY) return null;

  const results = new Map();
  const deadline = Date.now() + VT_TOTAL_BUDGET_MS;
  for (const asset of assets) {
    if (Date.now() >= deadline) {
      results.set(asset.name, { ok: false, error: 'budget de temps VirusTotal épuisé' });
      console.log(`::warning::VirusTotal ${asset.name} : budget de temps épuisé (non analysé)`);
      continue;
    }
    try {
      const summary = await vtScanFile(path.join(dir, asset.name), asset.sha256);
      results.set(asset.name, { ok: true, ...summary });
      console.log(
        `[AV] VirusTotal ${asset.name} : ${summary.malicious}/${summary.total} détection(s)` +
          ` (${summary.suspicious} suspect, ${summary.undetected} non détecté)`,
      );
    } catch (error) {
      // Une erreur VirusTotal (quota, délai, réseau) ne bloque pas la release :
      // elle est consignée dans le rapport.
      results.set(asset.name, { ok: false, error: error.message });
      console.log(`::warning::VirusTotal ${asset.name} : ${error.message}`);
    }
  }
  return results;
}


/// Libellé ClamAV d'un fichier (« OK », « Eicar-Test-Signature FOUND », …).
function clamavLabel(result) {
  if (!result) return 'non analysé';
  return result;
}

/// Phrase de synthèse ClamAV (identique dans le rapport texte et les notes).
function clamavSummary(clamav) {
  if (clamav.executed) {
    const detections = [...clamav.results.values()].filter((result) => result !== 'OK');
    const base = clamav.signatures
      ? `base virale ${clamav.signatures}${clamav.date ? `, ${clamav.date}` : ''}`
      : 'base virale inconnue';
    const verdict = detections.length === 0 ? '✅ 0 détection' : `⛔ ${detections.length} détection(s)`;
    // `clamscan --version` renvoie « ClamAV 1.4.5 » : on retire le préfixe pour
    // ne pas écrire « ClamAV ClamAV 1.4.5 » dans la synthèse.
    const version = (clamav.engine || '').replace(/^ClamAV\s*/i, '').trim();
    return `**ClamAV**${version ? ` ${version}` : ''} (${base}) : ${verdict} sur ${clamav.results.size} fichier(s) analysé(s).`;
  }
  const reason =
    clamav.exitCode === null
      ? "script d'analyse non exécuté"
      : clamav.exitCode === 2 && !clamav.signatures
        ? 'base virale indisponible'
        : `erreur du moteur (code ${clamav.exitCode})`;
  return `**ClamAV** : ⚠️ analyse non exécutée (${reason}).`;
}

/// Phrase de synthèse VirusTotal.
function virustotalSummary(virustotal) {
  const ok = [...virustotal.values()].filter((result) => result.ok);
  const failed = [...virustotal.values()].filter((result) => !result.ok);
  if (ok.length === 0) return '⚠️ aucun fichier analysé (API indisponible ou quota dépassé).';
  const detections = ok.reduce((sum, result) => sum + result.malicious + result.suspicious, 0);
  const engines = Math.max(...ok.map((result) => result.total));
  const verdict = detections === 0 ? '✅ 0 détection' : `⚠️ ${detections} détection(s)`;
  return `${verdict} sur ${ok.length} fichier(s), ${engines} moteurs${failed.length ? ` · ${failed.length} en échec` : ''}.`;
}

const vtLink = (sha256) => `https://www.virustotal.com/gui/file/${sha256}`;
const nowIso = () => new Date().toISOString().replace(/\.\d+Z$/, 'Z');

/// Dépôt GitHub courant (`owner/repo`) — libellé neutre hors Actions.
const releaseRepo = () => process.env.GITHUB_REPOSITORY || '<owner>/<repo>';

/// Lien vers l'exécution GitHub Actions courante (vide hors Actions).
function currentRunUrl() {
  const { GITHUB_SERVER_URL, GITHUB_REPOSITORY, GITHUB_RUN_ID } = process.env;
  if (!GITHUB_SERVER_URL || !GITHUB_REPOSITORY || !GITHUB_RUN_ID) return '';
  return `${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}`;
}

/// Section Markdown insérée dans les notes de release (ce que voient les
/// utilisateurs sur la page de la release).
function buildSection({ tag, assets, clamav, virustotal, generatedAt, runUrl }) {
  const date = generatedAt.replace('T', ' ').replace('Z', ' UTC');
  const rows = assets.map((asset) => {
    const clamavResult = clamav.executed ? clamavLabel(clamav.results.get(asset.name)) : 'non exécuté';
    const clamavCell = clamavResult === 'OK' ? '✅ OK' : `⚠️ ${clamavResult}`;

    let virustotalCell = '—';
    const vt = virustotal ? virustotal.get(asset.name) : null;
    if (vt && vt.ok) {
      const icon = vt.malicious > 0 || vt.suspicious > 0 ? '⚠️' : '✅';
      virustotalCell = `${icon} ${vt.malicious}/${vt.total} · [rapport](${vtLink(asset.sha256)})`;
    } else if (vt) {
      virustotalCell = '⚠️ erreur API';
    }

    return `| \`${asset.name}\` | ${humanSize(asset.size)} | \`${asset.sha256.slice(0, 16)}…\` | ${clamavCell} | ${virustotalCell} |`;
  });

  const lines = [
    START_MARKER,
    '## 🛡️ Analyse antivirus',
    '',
    `Analyse automatique exécutée par GitHub Actions le **${date}**` +
      (runUrl ? ` ([journal du run](${runUrl}))` : '') +
      `. Release : \`${tag}\`.`,
    '',
    '| Fichier | Taille | SHA-256 | ClamAV | VirusTotal |',
    '| --- | --- | --- | --- | --- |',
    ...rows,
    '',
    `- ${clamavSummary(clamav)}`,
    virustotal
      ? `- **VirusTotal** (API publique, ~70 moteurs) : ${virustotalSummary(virustotal)}`
      : '- **VirusTotal** : non exécuté (secret `VIRUSTOTAL_API_KEY` absent du dépôt).',
    '- Empreintes complètes : `SHA256SUMS.txt` · rapport détaillé : `antivirus-report.txt` (assets de cette release).',
    `- **Provenance** : chaque fichier est attesté par GitHub Actions — vérifiable avec \`gh attestation verify <fichier> --repo ${releaseRepo()}\`.`,
    '',
    "> ℹ️ Analyses **informatives** : aucun antivirus ne garantit l'absence de faux positif ou de faux négatif.",
    "> Vérifiez l'empreinte SHA-256 du fichier téléchargé (voir `README.md` → « Vérifier un téléchargement »).",
    END_MARKER,
  ];
  return `${lines.join('\n')}\n`;
}


/// Rapport texte détaillé, publié comme asset `antivirus-report.txt`.
function buildReport({ tag, assets, clamav, virustotal, generatedAt, runUrl }) {
  const lines = [
    "StreetPhare — rapport d'analyse antivirus et d'intégrité",
    '==========================================================',
    `Release    : ${tag}`,
    `Généré le  : ${generatedAt}`,
  ];
  if (runUrl) lines.push(`Workflow   : ${runUrl}`);

  lines.push('', `Fichiers publiés (${assets.length})`, '------------------------');
  for (const asset of assets) {
    lines.push(`${asset.name}`);
    lines.push(`  taille : ${humanSize(asset.size)} (${asset.size} octets)`);
    lines.push(`  sha256 : ${asset.sha256}`);
  }

  lines.push('', 'ClamAV', '------');
  lines.push(`Moteur      : ${clamav.engine || 'inconnu'}`);
  lines.push(`Base virale : ${clamav.signatures || 'inconnue'}${clamav.date ? ` (${clamav.date})` : ''}`);
  if (clamav.executed) {
    for (const asset of assets) {
      lines.push(`  ${clamavLabel(clamav.results.get(asset.name)).padEnd(40)} ${asset.name}`);
    }
  } else {
    lines.push('Analyse non exécutée (moteur ou base virale indisponible) — voir les journaux du workflow.');
  }

  lines.push('', 'VirusTotal (API publique, ~70 moteurs)', '--------------------------------------');
  if (!virustotal) {
    lines.push("Non exécuté : le secret VIRUSTOTAL_API_KEY n'est pas configuré sur le dépôt.");
    lines.push("Pour l'activer : https://www.virustotal.com/gui/my-apikey (offre gratuite).");
  } else {
    for (const asset of assets) {
      const vt = virustotal.get(asset.name);
      if (vt && vt.ok) {
        lines.push(`  ${`${vt.malicious}/${vt.total}`.padEnd(10)} ${asset.name}`);
        lines.push(`  ${' '.repeat(10)} ${vtLink(asset.sha256)}`);
      } else {
        lines.push(`  ${'erreur'.padEnd(10)} ${asset.name} — ${vt ? vt.error : 'non analysé'}`);
      }
    }
  }

  lines.push('', 'Verdict', '-------');
  lines.push(clamavSummary(clamav).replace(/\*\*/g, ''));
  lines.push(
    virustotal ? `VirusTotal : ${virustotalSummary(virustotal).replace(/\*\*/g, '')}` : 'VirusTotal : non exécuté.',
  );
  lines.push('');
  lines.push('Vérification manuelle : téléchargez SHA256SUMS.txt puis, dans le dossier des');
  lines.push('fichiers téléchargés :  sha256sum -c SHA256SUMS.txt   (Linux/macOS)');
  lines.push('                        Get-FileHash <fichier> -Algorithm SHA256   (Windows)');
  lines.push('');
  lines.push('Provenance (attestation GitHub Actions, gratuit sur dépôt public) :');
  lines.push(`  gh attestation verify <fichier> --repo ${releaseRepo()}`);
  return `${lines.join('\n')}\n`;
}


/// Fusionne la section antivirus dans le corps des notes de release, en
/// remplaçant une éventuelle section précédente (marqueurs HTML).
function mergeSection(body, section) {
  const start = body.indexOf(START_MARKER);
  const end = body.indexOf(END_MARKER);
  if (start !== -1 && end > start) {
    return `${body.slice(0, start)}${section}${body.slice(end + END_MARKER.length)}`
      .replace(/\n{3,}/g, '\n\n')
      .trim()
      .concat('\n');
  }
  return `${body.trim()}\n\n${section}`.trim().concat('\n');
}

/// Mode `generate` : empreintes + analyses + fichiers de rapport.
/// Retourne `true` si la publication doit être bloquée.
async function generate(dir, tag) {
  if (!fs.existsSync(dir)) {
    console.error(`[AV] Dossier introuvable : ${dir}`);
    process.exit(2);
  }
  const names = listAssets(dir);
  if (names.length === 0) {
    console.error(`[AV] Aucun fichier « streetphare-* » dans ${dir}`);
    process.exit(2);
  }

  console.log(`[AV] Empreintes SHA-256 de ${names.length} fichier(s)…`);
  const assets = names.map((name) => {
    const file = path.join(dir, name);
    const { size } = fs.statSync(file);
    const sha256 = sha256File(file);
    console.log(`[AV]   ${name} — ${humanSize(size)} — ${sha256}`);
    return { name, size, sha256 };
  });

  const clamav = readClamav();
  if (!clamav.executed) {
    console.log('::warning::ClamAV : analyse non exécutée (base virale ou moteur indisponible).');
  }

  const virustotal = await virustotalScan(assets, dir);

  const context = { tag, assets, clamav, virustotal, generatedAt: nowIso(), runUrl: currentRunUrl() };

  // `sha256sum -c` attend « <empreinte>  <nom> » (deux espaces = mode binaire).
  fs.writeFileSync(
    path.join(dir, CHECKSUM_FILE),
    `${assets.map((asset) => `${asset.sha256}  ${asset.name}`).join('\n')}\n`,
    'utf8',
  );
  fs.writeFileSync(path.join(dir, REPORT_FILE), buildReport(context), 'utf8');
  fs.writeFileSync(SECTION_FILE, buildSection(context), 'utf8');
  console.log(`[AV] Écrit : ${path.join(dir, CHECKSUM_FILE)}, ${path.join(dir, REPORT_FILE)}, ${SECTION_FILE}`);

  if (clamav.infected) {
    console.error('::error::ClamAV a détecté au moins un fichier infecté — publication bloquée.');
    return true;
  }
  if (virustotal) {
    const flagged = assets.filter((asset) => {
      const vt = virustotal.get(asset.name);
      return vt && vt.ok && vt.malicious >= VT_MAX_MALICIOUS;
    });
    if (flagged.length > 0) {
      console.error(
        `::error::VirusTotal remonte >= ${VT_MAX_MALICIOUS} moteurs « malicious » pour : ` +
          `${flagged.map((asset) => asset.name).join(', ')} — publication bloquée.`,
      );
      return true;
    }
  }
  console.log('[AV] ✅ Aucune détection.');
  return false;
}


/// Mode `attach` : insère la section dans les notes de la release publiée.
function attach(tag) {
  if (!fs.existsSync(SECTION_FILE)) {
    console.error(`[AV] Section introuvable : ${SECTION_FILE}`);
    process.exit(2);
  }
  const section = fs.readFileSync(SECTION_FILE, 'utf8').trim();
  const repoArgs = process.env.GITHUB_REPOSITORY ? ['--repo', process.env.GITHUB_REPOSITORY] : [];

  const current = execFileSync('gh', ['release', 'view', tag, '--json', 'body', '--jq', '.body', ...repoArgs], {
    encoding: 'utf8',
  });
  const body = current.trim() === 'null' ? '' : current;

  const tmp = path.join(process.cwd(), 'release-notes.tmp.md');
  fs.writeFileSync(tmp, mergeSection(body, section), 'utf8');
  try {
    execFileSync('gh', ['release', 'edit', tag, '--notes-file', tmp, ...repoArgs], { stdio: 'inherit' });
  } finally {
    fs.unlinkSync(tmp);
  }
  console.log(`[AV] Notes de la release ${tag} mises à jour (section « Analyse antivirus »).`);
}

function usage() {
  console.error('Usage :');
  console.error('  node scripts/av_report.mjs generate <dossier-des-assets> <tag>');
  console.error('  node scripts/av_report.mjs attach   <tag>');
  process.exit(2);
}

const [command, ...args] = process.argv.slice(2);

if (command === 'generate') {
  if (args.length < 2) usage();
  generate(args[0], args[1])
    .then((blocked) => process.exit(blocked ? 1 : 0))
    .catch((error) => {
      console.error(`[AV] Échec de la génération du rapport : ${error.stack || error.message || error}`);
      process.exit(2);
    });
} else if (command === 'attach') {
  if (args.length < 1) usage();
  attach(args[0]);
} else {
  usage();
}

