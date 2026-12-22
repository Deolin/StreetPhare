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
}
