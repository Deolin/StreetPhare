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
// rester aligné avec le natif Android (`MapTileDownloadPlugin`).

import 'dart:typed_data';

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_streetphare/features/map/local_first_tile_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
