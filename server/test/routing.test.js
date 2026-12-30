// server/test/routing.test.js
//
// Tests du moteur de routage serveur (Dijkstra en mémoire).
// Lancement : node --test server/test/routing.test.js
//
// Le graphe Fleurus (`server/data/fleurus.graph.json` +
// `fleurus.car.graph.json`) n'est PAS versionné (données d'exécution, cf.
// `.gitignore`) : il est donc absent en CI. Les tests construisent ici un
// graphe de test DÉTERMINISTE à partir d'un extrait OSM XML embarqué, via
// `parseOsmGraphsFromXml` (le même constructeur que
// `scripts/build_routing_graph.js`), l'écrivent dans un dossier temporaire et
// le chargent dans un `RoutingEngine` dédié (`graphDir`). Aucun accès réseau,
// aucune dépendance à `server/data`.

const test = require('node:test');
const { after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const { parseOsmGraphsFromXml } = require('../src/services/osmGraphBuilder');
const {
  RoutingEngine,
  routeCrossesAvoid,
  minDistancePointToPolyline,
} = require('../src/services/routing');

// ── Graphe de test ─────────────────────────────────────────────────────────
//
//   A (50.470,4.530) ───[residential]─── B (50.470,4.540)
//   │ ╲                                    │
//   │  ╲ [footway : piéton seul]           F (50.475,4.540) ← milieu de B–C
//   │   ╲                                  │
//   D (50.480,4.530) ───[residential]─── C (50.480,4.540)
//   │
//   E (50.460,4.535)  ← cul-de-sac relié uniquement à A (point de coupure)
//
// Les côtés de la boucle sont `residential` (piéton + voiture) ; la diagonale
// A–C est un `footway` (piéton seul) : elle matérialise la différence de
// profil piéton / voiture. `E` n'a qu'un seul lien (vers `A`) : c'est un point
// de coupure, aucun détour n'existe depuis E.

const G = {
  A: [50.47, 4.53],
  B: [50.47, 4.54],
  C: [50.48, 4.54],
  D: [50.48, 4.53],
  E: [50.46, 4.535],
  F: [50.475, 4.54],
};
const NODE_NAMES = ['A', 'B', 'C', 'D', 'E', 'F']; // nœud OSM id = index + 1
const nid = (name) => NODE_NAMES.indexOf(name) + 1;

function fixtureOsmXml() {
  const lines = ['<?xml version="1.0" encoding="UTF-8"?>', '<osm version="0.6">'];
  NODE_NAMES.forEach((name, i) => {
    lines.push(`  <node id="${i + 1}" lat="${G[name][0]}" lon="${G[name][1]}"/>`);
  });
  const ways = [
    { id: 100, refs: ['A', 'B'], highway: 'residential' },
    { id: 101, refs: ['B', 'F', 'C'], highway: 'residential' },
    { id: 102, refs: ['C', 'D'], highway: 'residential' },
    { id: 103, refs: ['D', 'A'], highway: 'residential' },
    { id: 104, refs: ['E', 'A'], highway: 'residential' },
    { id: 105, refs: ['A', 'C'], highway: 'footway' }, // piéton seul
  ];
  for (const w of ways) {
    lines.push(`  <way id="${w.id}">`);
    for (const ref of w.refs) lines.push(`    <nd ref="${nid(ref)}"/>`);
    lines.push(`    <tag k="highway" v="${w.highway}"/>`);
    lines.push('  </way>');
  }
  lines.push('</osm>');
  return lines.join('\n');
}

// Dossier de graphe ISOLÉ : ne touche jamais au vrai `server/data`.
const GRAPH_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'sp-routing-'));
{
  const { foot, car } = parseOsmGraphsFromXml(fixtureOsmXml());
  fs.writeFileSync(
    path.join(GRAPH_DIR, 'fleurus.graph.json'),
    JSON.stringify(foot),
  );
  fs.writeFileSync(
    path.join(GRAPH_DIR, 'fleurus.car.graph.json'),
    JSON.stringify(car),
  );
}

const engine = new RoutingEngine({ graphDir: GRAPH_DIR });
engine.load(); // charge piéton + voiture (idempotent)

after(() => {
  fs.rmSync(GRAPH_DIR, { recursive: true, force: true });
});

// Points hors zone couverte (aucun nœud du graphe à moins de 500 m).
const CHARLEROI = { lat: 50.4108, lon: 4.4446 };
const CHARLEROI_2 = { lat: 50.4118, lon: 4.4466 };
const GEMBLOUX = { lat: 50.56, lon: 4.69 };

test('load() : graphe absent → erreur explicite (repli tuiles/OSRM ensuite)', () => {
  const emptyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sp-routing-vide-'));
  try {
    const e = new RoutingEngine({ graphDir: emptyDir });
    assert.equal(e.isReady(), false, 'aucun graphe chargé');
    assert.throws(
      () => e.load(),
      /Graphe de routage absent.*build_routing_graph\.js/,
    );
  } finally {
    fs.rmSync(emptyDir, { recursive: true, force: true });
  }
});

test('piéton : itinéraire routable (la voirie est suivie)', () => {
  const r = engine.route(G.B[0], G.B[1], G.D[0], G.D[1], [], 'foot');
  assert.ok(r, 'une route piétonne doit être trouvée');
  assert.ok(r.distanceMeters > 100);
  assert.ok(r.durationSeconds > 0);
  assert.ok(
    r.points.length > 2,
    'la route doit suivre la voirie (nœuds intermédiaires)',
  );
});

test('voiture : profil carrossable distinct du piéton', () => {
  const foot = engine.route(G.A[0], G.A[1], G.C[0], G.C[1], [], 'foot');
  const car = engine.route(G.A[0], G.A[1], G.C[0], G.C[1], [], 'car');
  assert.ok(foot, 'une route piétonne doit être trouvée');
  assert.ok(car, 'une route voiture doit être trouvée');
  assert.notEqual(
    car.distanceMeters,
    foot.distanceMeters,
    'le graphe voiture ne doit pas être le graphe piéton',
  );
  assert.ok(
    car.distanceMeters > foot.distanceMeters,
    'la diagonale footway (piéton seul) ne doit pas être empruntée par la voiture',
  );
});

test('hors zone (Charleroi) : refus, pas de ligne droite de 2 points', () => {
  for (const profile of ['foot', 'car']) {
    const r = engine.route(
      CHARLEROI.lat, CHARLEROI.lon,
      CHARLEROI_2.lat, CHARLEROI_2.lon,
      [], profile,
    );
    assert.equal(r, null, `profil ${profile} : hors zone → null (HTTP 404)`);
  }
});

test('hors zone (Charleroi → Gembloux) : refus, pas de tracé « téléporté »', () => {
  for (const profile of ['foot', 'car']) {
    const r = engine.route(
      CHARLEROI.lat, CHARLEROI.lon,
      GEMBLOUX.lat, GEMBLOUX.lon,
      [], profile,
    );
    assert.equal(r, null, `profil ${profile} : hors zone → null (HTTP 404)`);
  }
});

test('deux points très proches : trajet trivial accepté (même nœud)', () => {
  // ~25 m au nord-est de B : les deux points aimantent le même nœud.
  const r = engine.route(
    G.B[0], G.B[1],
    G.B[0] + 0.0002, G.B[1] + 0.0002,
    [], 'foot',
  );
  assert.ok(r, 'un déplacement de quelques mètres doit être routé');
  assert.equal(r.points.length, 2);
  assert.ok(r.distanceMeters >= 0 && r.distanceMeters < 50);
});

// ── Évitement des zones de danger : détection « traverse encore un danger » ──

test('routeCrossesAvoid : détecte un tracé qui passe dans le rayon d\'un danger', () => {
  const route = { points: [[50.48, 4.54], [50.4836, 4.54]] };
  // Danger à ~14 m du tracé → dans le rayon 25 m.
  assert.equal(
    routeCrossesAvoid(route, [{ lat: 50.48, lon: 4.5402, radius: 25 }]),
    true,
  );
  // Danger à ~350 m du tracé → hors rayon.
  assert.equal(
    routeCrossesAvoid(route, [{ lat: 50.482, lon: 4.545, radius: 25 }]),
    false,
  );
  // Sans zone à éviter → jamais de traversée.
  assert.equal(routeCrossesAvoid(route, []), false);
});

test('minDistancePointToPolyline : distance point → segment correcte', () => {
  // Le point est à ~55 m au nord de l'extrémité du segment.
  const d = minDistancePointToPolyline(
    50.0005, 4.0, [[50.0, 4.0], [50.0, 4.0016]],
  );
  assert.ok(d > 45 && d < 65, `distance attendue ~55 m, obtenu ${Math.round(d)} m`);
});

test('voiture : danger sur un point de coupure du graphe → traversée détectée', () => {
  // `E` n'est relié qu'à `A` (aucun détour possible) : même avec une pénalité
  // ×1e6, l'itinéraire passe par `A`. Le moteur renvoie donc un tracé qui
  // traverse la zone → /api/route tente alors les tuiles OSM dynamiques.
  const avoid = [{ lat: G.A[0], lon: G.A[1], radius: 25, weight: 1e6 }];
  const r = engine.route(G.E[0], G.E[1], G.C[0], G.C[1], avoid, 'car');
  assert.ok(r, 'une route voiture doit exister');
  assert.equal(routeCrossesAvoid(r, avoid), true);
});

test('voiture : danger évitable → aucun tracé ne traverse la zone', () => {
  const direct = engine.route(G.A[0], G.A[1], G.C[0], G.C[1], [], 'car');
  assert.ok(direct);
  const mid = direct.points[Math.floor(direct.points.length / 2)];
  const avoid = [{ lat: mid[0], lon: mid[1], radius: 25, weight: 1e6 }];
  const r = engine.route(G.A[0], G.A[1], G.C[0], G.C[1], avoid, 'car');
  assert.ok(r);
  assert.equal(
    routeCrossesAvoid(r, avoid),
    false,
    'le détour voiture doit rester hors de la zone de danger (autre côté de la boucle)',
  );
});
