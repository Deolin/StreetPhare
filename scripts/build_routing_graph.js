#!/usr/bin/env node
// scripts/build_routing_graph.js
//
// Construit les graphes de routage (piéton + voiture) compacts au format
// JSON à partir d'un fichier OSM XML (ex : fleurus.osm issu d'Overpass).
// Le serveur Node.js charge ces JSON pour calculer des itinéraires SANS
// dépendance native (Dijkstra en mémoire).
//
// Le parsing est mutualisé dans server/src/services/osmGraphBuilder.js
// (également utilisé pour les tuiles OSM dynamiques du serveur).
//
// Usage : node scripts/build_routing_graph.js [osmFile] [outFile]

const fs = require('fs');
const path = require('path');

const { parseOsmGraphsFromXml } = require('../server/src/services/osmGraphBuilder');

const OSM_FILE = process.argv[2] || 'android/app/src/main/assets/osm/fleurus.osm';
const OUT_FILE = process.argv[3] || 'server/data/fleurus.graph.json';
const CAR_OUT_FILE = OUT_FILE.replace(/\.graph\.json$/, '.car.graph.json');

function main() {
  if (!fs.existsSync(OSM_FILE)) {
    // Le dépôt versionne désormais l'extrait binaire `fleurus.osm.pbf`
    // (illisible ici, qui parse du XML). Voir le README des assets OSM.
    console.error('[GRAPH] Fichier OSM XML introuvable : ' + OSM_FILE);
    console.error(
      '[GRAPH] Le dépôt fournit `android/app/src/main/assets/osm/fleurus.osm.pbf` (PBF).',
    );
    console.error(
      "[GRAPH] Exportez l'extrait en XML (Overpass Turbo — voir android/app/src/main/assets/osm/README.md)",
    );
    console.error(
      '[GRAPH] puis relancez : node scripts/build_routing_graph.js chemin/vers/fleurus.osm',
    );
    process.exit(1);
  }
  const xml = fs.readFileSync(OSM_FILE, 'utf-8');
  const { foot, car } = parseOsmGraphsFromXml(xml);
  const source = path.basename(OSM_FILE);
  foot.meta.source = source;
  car.meta.source = source;

  fs.mkdirSync(path.dirname(OUT_FILE), { recursive: true });
  fs.writeFileSync(OUT_FILE, JSON.stringify(foot));
  console.log('[GRAPH] OK ' + OUT_FILE + ' (pieton)');
  console.log('[GRAPH] noeuds=' + foot.meta.nodes + ' ways=' + foot.meta.ways + ' aretes=' + foot.meta.edges);
  console.log('[GRAPH] taille=' + (fs.statSync(OUT_FILE).size / 1024 / 1024).toFixed(1) + ' Mo');

  fs.writeFileSync(CAR_OUT_FILE, JSON.stringify(car));
  console.log('[GRAPH] OK ' + CAR_OUT_FILE + ' (voiture)');
  console.log('[GRAPH] noeuds=' + car.meta.nodes + ' ways=' + car.meta.ways + ' aretes=' + car.meta.edges);
}

try {
  main();
} catch (e) {
  console.error('[GRAPH] Erreur :', e && e.message ? e.message : e);
  process.exit(1);
}
