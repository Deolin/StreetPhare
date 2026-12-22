// test/local_first_tile_provider_test.dart
//
// Identité (== / hashCode) des ImageProvider de tuiles exposés par
// LocalFirstTileProvider : `obtainKey` renvoie le provider lui-même, donc
// cette égalité EST la clé du cache d'images de Flutter
// (`PaintingBinding.instance.imageCache`). Sans égalité par valeur, chaque
// `getImage()` produit une clé unique → aucun hit de cache et re-décodage du
// PNG de la tuile à chaque reconstruction du widget tuile.
//
// Vérifie aussi le layout du cache disque (`tileCacheFilePath`), qui doit
// rester aligné avec le natif Android (`MapTileDownloadPlugin`), l'élagage
// du cache disque (`pruneTileCacheDirectorySync`) et la clé de cache des
// chargements annulables (`supportsCancelLoading`).

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_streetphare/features/map/local_first_tile_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Nécessaire car le constructeur de LocalFirstTileProvider déclenche en
  // arrière-plan une résolution du dossier de cache (élagage disque) via
  // MethodChannel.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LocalFirstTileProvider.getImage — clé ImageCache', () {
    late LocalFirstTileProvider provider;
    late TileLayer layer;

    const coords = TileCoordinates(3, 5, 8); // x=3, y=5, z=8

    setUp(() {
      provider = LocalFirstTileProvider(
        // Map mutable : TileLayer ajoute « User-Agent » via putIfAbsent.
        headers: <String, String>{'User-Agent': 'streetphare-test'},
      );
      layer = TileLayer(
        urlTemplate: 'https://tiles.example.test/{z}/{x}/{y}.png',
        fallbackUrl: 'https://osm.example.test/{z}/{x}/{y}.png',
        tileProvider: provider,
      );
    });

    tearDown(() => provider.dispose());

    test('deux providers de la même tuile sont égaux (hit de cache possible)',
        () {
      final a = provider.getImage(coords, layer);
      final b = provider.getImage(coords, layer);

      expect(identical(a, b), isFalse, reason: 'instances distinctes');
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    test('des coordonnées différentes ne sont pas égales', () {
      final a = provider.getImage(coords, layer);
      final otherX = provider.getImage(const TileCoordinates(4, 5, 8), layer);
      final otherY = provider.getImage(const TileCoordinates(3, 6, 8), layer);
      final otherZ = provider.getImage(const TileCoordinates(3, 5, 9), layer);

      expect(a, isNot(equals(otherX)));
      expect(a, isNot(equals(otherY)));
      expect(a, isNot(equals(otherZ)));
    });

    test('une URL primaire différente (serveur/thème) rend les clés inégales',
        () {
      final a = provider.getImage(coords, layer);
      final otherLayer = TileLayer(
        urlTemplate: 'https://other.example.test/{z}/{x}/{y}.png',
        fallbackUrl: 'https://osm.example.test/{z}/{x}/{y}.png',
        tileProvider: provider,
      );
      final b = provider.getImage(coords, otherLayer);

      expect(a, isNot(equals(b)));
    });

    test('une URL de repli différente rend les clés inégales', () {
      final a = provider.getImage(coords, layer);
      final otherLayer = TileLayer(
        urlTemplate: 'https://tiles.example.test/{z}/{x}/{y}.png',
        fallbackUrl: 'https://other-osm.example.test/{z}/{x}/{y}.png',
        tileProvider: provider,
      );
      final b = provider.getImage(coords, otherLayer);

      expect(a, isNot(equals(b)));
    });

    test('la clé repose sur l\'URL résolue (ex : tms change la tuile)', () {
      final a = provider.getImage(coords, layer);
      final tmsLayer = TileLayer(
        urlTemplate: 'https://tiles.example.test/{z}/{x}/{y}.png',
        fallbackUrl: 'https://osm.example.test/{z}/{x}/{y}.png',
        tms: true,
        tileProvider: provider,
      );
      final b = provider.getImage(coords, tmsLayer);

      expect(a, isNot(equals(b)));
    });

    test('sans URL de repli, deux clés de la même tuile restent égales', () {
      final noFallbackLayer = TileLayer(
        urlTemplate: 'https://tiles.example.test/{z}/{x}/{y}.png',
        tileProvider: provider,
      );
      final a = provider.getImage(coords, noFallbackLayer);
      final b = provider.getImage(coords, noFallbackLayer);

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });
  });

  group('tileCacheFilePath', () {
    test('respecte le layout natif <cacheDir>/z/x/y.png', () {
      expect(
        tileCacheFilePath('/data/tiles', const TileCoordinates(3, 5, 8)),
        '/data/tiles/8/3/5.png',
      );
    });

    test('deux tuiles distinctes → deux chemins distincts', () {
      const a = TileCoordinates(3, 5, 8);
      const b = TileCoordinates(4, 5, 8);
      expect(
        tileCacheFilePath('/cache', a),
        isNot(equals(tileCacheFilePath('/cache', b))),
      );
    });
  });

  group('cache mémoire LRU des tuiles', () {
    late LocalFirstTileProvider provider;

    setUp(() {
      provider = LocalFirstTileProvider(
        headers: <String, String>{'User-Agent': 'streetphare-test'},
      );
    });

    tearDown(() => provider.dispose());

    // Coordonnées uniques pour i ∈ [0, 512] (grille 64 × 9 à z = 12).
    TileCoordinates tile(int i) => TileCoordinates(i % 64, i ~/ 64, 12);
    Uint8List tileBytes(int i) => Uint8List.fromList(<int>[i & 0xFF]);

    test('à saturation : seule la plus ancienne est évincée (pas de clear)',
        () {
      const int n = LocalFirstTileProvider.maxMemoryTiles;
      for (var i = 0; i < n; i++) {
        provider.debugPutMemoryTile(tile(i), tileBytes(i));
      }
      expect(provider.debugMemoryTileCount, n);

      provider.debugPutMemoryTile(tile(n), tileBytes(n));

      expect(provider.debugMemoryTileCount, n);
      expect(provider.debugGetMemoryTile(tile(0)), isNull,
          reason: 'la plus ancienne est évincée');
      expect(provider.debugGetMemoryTile(tile(1)), isNotNull,
          reason: 'pas de vidage complet du cache');
      expect(provider.debugGetMemoryTile(tile(n)), isNotNull);
    });

    test('une lecture récente protège l\'entrée de l\'éviction (LRU)', () {
      const int n = LocalFirstTileProvider.maxMemoryTiles;
      for (var i = 0; i < n; i++) {
        provider.debugPutMemoryTile(tile(i), tileBytes(i));
      }

      // « Touche » la plus ancienne : elle devient la plus récemment utilisée.
      expect(provider.debugGetMemoryTile(tile(0)), isNotNull);

      provider.debugPutMemoryTile(tile(n), tileBytes(n));

      expect(provider.debugGetMemoryTile(tile(0)), isNotNull,
          reason: 'entrée relue récemment → protégée de l\'éviction');
      expect(provider.debugGetMemoryTile(tile(1)), isNull,
          reason: 'désormais la plus ancienne → évincée');
      expect(provider.debugMemoryTileCount, n);
    });

    test('re-put d\'une tuile existante : pas de doublon', () {
      provider.debugPutMemoryTile(tile(7), tileBytes(1));
      provider.debugPutMemoryTile(tile(7), tileBytes(2));

      expect(provider.debugMemoryTileCount, 1);
      expect(provider.debugGetMemoryTile(tile(7)), equals(tileBytes(2)));
    });
  });

  group('annulation des chargements (supportsCancelLoading)', () {
    late LocalFirstTileProvider provider;
    late TileLayer layer;

    setUp(() {
      provider = LocalFirstTileProvider(
        headers: <String, String>{'User-Agent': 'streetphare-test'},
      );
      layer = TileLayer(
        urlTemplate: 'https://tiles.example.test/{z}/{x}/{y}.png',
        tileProvider: provider,
      );
    });

    tearDown(() => provider.dispose());

    test('activé ; clé de cache identique à getImage pour la même tuile', () {
      const coords = TileCoordinates(3, 5, 8);
      expect(provider.supportsCancelLoading, isTrue);

      final a = provider.getImage(coords, layer);
      final b = provider.getImageWithCancelLoadingSupport(
        coords,
        layer,
        Future<void>.delayed(Duration.zero),
      );

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });
  });

  group('élagage du cache disque (pruneTileCacheDirectorySync)', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('sp_tile_cache_test_');
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    File writeTile(String relPath, int size, DateTime modified) {
      final File f = File('${root.path}/$relPath');
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(List<int>.filled(size, 7));
      f.setLastModifiedSync(modified);
      return f;
    }

    test('cache sous le budget → aucun fichier supprimé', () {
      writeTile('8/3/5.png', 100, DateTime(2026, 1, 1));
      writeTile('8/3/6.png', 100, DateTime(2026, 1, 2));

      final freed = pruneTileCacheDirectorySync(root.path, 1000);

      expect(freed, 0);
      expect(File('${root.path}/8/3/5.png').existsSync(), isTrue);
      expect(File('${root.path}/8/3/6.png').existsSync(), isTrue);
    });

    test(
        'au-dessus du budget → supprime les plus anciens (mtime) jusqu\'à '
        '80 % du budget', () {
      final File old1 = writeTile('8/3/1.png', 400, DateTime(2026, 1, 1));
      final File old2 = writeTile('8/3/2.png', 400, DateTime(2026, 1, 2));
      final File recent = writeTile('8/4/1.png', 400, DateTime(2026, 1, 3));

      // Total = 1200, budget = 1000 → cible = 800 : un seul fichier (le plus
      // ancien) doit être supprimé.
      final freed = pruneTileCacheDirectorySync(root.path, 1000);

      expect(freed, 400);
      expect(old1.existsSync(), isFalse);
      expect(old2.existsSync(), isTrue);
      expect(recent.existsSync(), isTrue);
    });

    test('dossier inexistant → 0 sans erreur', () {
      expect(
        pruneTileCacheDirectorySync('${root.path}/absent', 1000),
        equals(0),
      );
    });

    test('supprime les dossiers devenus vides', () {
      writeTile('10/2/1.png', 600, DateTime(2026, 1, 1));
      writeTile('10/3/1.png', 600, DateTime(2026, 1, 2));

      // Budget 800 → cible 640 → le plus ancien (10/2/1.png) part ; le dossier
      // 10/2 devient vide et doit être supprimé.
      final freed = pruneTileCacheDirectorySync(root.path, 800);

      expect(freed, 600);
      expect(Directory('${root.path}/10/2').existsSync(), isFalse);
      expect(Directory('${root.path}/10/3').existsSync(), isTrue);
      expect(File('${root.path}/10/3/1.png').existsSync(), isTrue);
    });
  });
}
