// server/scripts/build-sea.js
// Build Node.js Single Executable Application (SEA) — remplace pkg.
//
// Usage : node scripts/build-sea.js primary|backup
//
// Étapes :
//   1. Bundle le point d'entrée avec esbuild (API programmatique, CommonJS).
//   2. Génère le blob SEA via node --experimental-sea-config.
//   3. Copie l'exécutable Node.js courant et injecte le blob via postject.
//
// Prérequis : Node.js ≥ 21, esbuild en devDependencies.
// Optionnel  : signtool.exe (SDK Windows) pour retirer la signature Authenticode
//              de node.exe avant l'injection (cf. findSignTool()).

const { execSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const target = process.argv[2];
if (!['primary', 'backup'].includes(target)) {
  console.error('Usage: node scripts/build-sea.js primary|backup');
  process.exit(1);
}

const root = path.resolve(__dirname, '..');
const distDir = path.join(root, 'dist');
const buildDir = path.join(root, 'build');
const entryFile = path.join(root, 'src', `${target}.js`);
const bundleFile = path.join(distDir, `${target}.bundle.cjs`);

// Résolution d'esbuild : peut être dans server/node_modules ou hoisté à la racine workspace.
function resolveEsbuild() {
  const candidates = [
    path.join(root, 'node_modules', 'esbuild'),
    path.join(root, '..', 'node_modules', 'esbuild'),
  ];
  for (const c of candidates) {
    try {
      return require(path.join(c, 'lib', 'main'));
    } catch (_) {}
  }
  console.error('[SEA] esbuild not found. Run `npm install` first.');
  process.exit(1);
}

// Résolution de signtool.exe (SDK Windows). Il n'est pas dans le PATH par défaut :
// le SDK n'ajoute son dossier `bin\<version>\<arch>` que dans le Developer Command
// Prompt. Retourne null si introuvable — le retrait de signature est optionnel.
function findSignTool() {
  if (process.env.SIGNTOOL) return process.env.SIGNTOOL;
  if (process.platform !== 'win32') return null;

  const arch = { ia32: 'x86', x64: 'x64', arm64: 'arm64' }[process.arch] || 'x64';

  // 1. SDK Windows : %ProgramFiles(x86)%\Windows Kits\10\bin\<version>\<arch>
  const kitsDir = path.join(
    process.env['ProgramFiles(x86)'] || 'C:\\Program Files (x86)',
    'Windows Kits',
    '10',
    'bin',
  );
  try {
    const versions = fs
      .readdirSync(kitsDir)
      .sort((a, b) => b.localeCompare(a, undefined, { numeric: true })); // la plus récente d'abord
    for (const version of versions) {
      const candidate = path.join(kitsDir, version, arch, 'signtool.exe');
      if (fs.existsSync(candidate)) return candidate;
    }
  } catch (_) {
    // SDK absent → tentative via le PATH ci-dessous.
  }

  // 2. PATH (Developer Command Prompt, CI Windows avec SDK pré-installé).
  for (const dir of (process.env.PATH || '').split(path.delimiter)) {
    if (!dir) continue;
    const candidate = path.join(dir, 'signtool.exe');
    if (fs.existsSync(candidate)) return candidate;
  }

  return null;
}

const esbuild = resolveEsbuild();

(async () => {
  // ── Étape 1 : Bundle CommonJS avec esbuild ─────────────────────────
  console.log(`[SEA] Bundling ${target} → ${bundleFile} ...`);
  fs.mkdirSync(distDir, { recursive: true });

  try {
    await esbuild.build({
      entryPoints: [entryFile],
      bundle: true,
      platform: 'node',
      format: 'cjs',
      outfile: bundleFile,
      minify: false, // SEA nécessite un bundle lisible
    });
  } catch (e) {
    console.error('[SEA] esbuild failed:', e.stack || e.message || e);
    process.exit(1);
  }

  // ── Étape 2 : Génération du blob SEA ──────────────────────────────
  const configFile = path.join(root, `sea-config-${target}.json`);
  console.log(`[SEA] Generating blob for ${target} ...`);
  try {
    execSync(`node --experimental-sea-config "${configFile}"`, {
      cwd: root,
      stdio: 'inherit',
    });
  } catch (e) {
    console.error('[SEA] Blob generation failed:', e.stderr || e.message || e);
    process.exit(1);
  }

  // ── Étape 3 : Copie et injection ──────────────────────────────────
  const exeName = `streetphare-${target}.exe`;
  const exePath = path.join(buildDir, exeName);
  const blobPath = path.join(distDir, `sea-prep-${target}.blob`);

  fs.mkdirSync(buildDir, { recursive: true });

  // Suppression d'un ancien build si présent
  try {
    if (fs.existsSync(exePath)) fs.unlinkSync(exePath);
  } catch (_) {}

  console.log(`[SEA] Copying node binary → ${exePath} ...`);
  fs.copyFileSync(process.execPath, exePath);

  // Retrait de la signature Authenticode d'origine de node.exe (OpenJS Foundation).
  // Node.js documente cette étape comme optionnelle sur Windows : si elle est
  // ignorée, postject affiche « warning: The signature seems corrupted! » et
  // l'exécutable produit est de toute façon « NotSigned » (la table de certificats
  // du PE n'est pas conservée). On la fait donc dès que signtool est disponible,
  // et on l'ignore sans bruit sinon.
  const signtool = findSignTool();
  if (signtool) {
    console.log(`[SEA] Removing original signature (${signtool}) ...`);
    try {
      execSync(`"${signtool}" remove /s "${exePath}"`, { stdio: 'pipe' });
    } catch (err) {
      console.log(`[SEA] signtool a échoué (${err.message || err}) — étape ignorée.`);
    }
  } else {
    console.log('[SEA] signtool introuvable — signature non retirée (étape optionnelle).');
  }
  // Injection du blob via postject.
  console.log(`[SEA] Injecting blob into ${exeName} ...`);
  try {
    execSync(
      `npx --yes postject "${exePath}" NODE_SEA_BLOB "${blobPath}" ` +
      `--sentinel-fuse NODE_SEA_FUSE_fce680ab2cc467b6e072b8b5df1996b2`,
      { cwd: root, stdio: 'inherit' }
    );
  } catch (e) {
    console.error('[SEA] postject injection failed:', e.stderr || e.message || e);
    process.exit(1);
  }

  console.log(`[SEA] Build complete: ${exePath}`);
})().catch((e) => {
  console.error('[SEA] Unexpected error:', e.stack || e.message || e);
  process.exit(1);
});