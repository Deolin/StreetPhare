// test/startup_resilience_test.dart
//
// Robustesse du démarrage à froid :
//   * `CacheManager.purge()` ne doit JAMAIS effacer les réglages utilisateur,
//     l'identité P2P ou les drapeaux de premier lancement (l'ancien
//     `prefs.clear()` réinitialisait l'app après 24 h sans ouverture) ;
//   * la chaîne de secours chiffrée est persistée puis réutilisée (pas de
//     re-chiffrement PBKDF2 à chaque lancement), et invalidée si la clé
//     maîtresse change (keystore réinitialisé) ;
//   * la purge du cache de tuiles s'exécute dans un isolate et supprime
//     uniquement les fichiers trop anciens.

import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_streetphare/core/cache/cache_manager.dart';
import 'package:flutter_streetphare/features/map/map_cache_manager.dart';
import 'package:flutter_streetphare/network/bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CacheManager.purge — préserve les réglages utilisateur', () {
    test('efface uniquement les clés de cache', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'last_open_timestamp': 1234567890,
        'map_cache_last_purge': 42,
        'map_cache_preloaded_zones': <String>['Bruxelles'],
        // Réglages / identité à NE PAS toucher :
        'streetphare.peer_id': 'sp-identite-stable',
        'streetphare_apk_backup_path_v1': '/data/app/backup.apk',
      });

      await CacheManager.instance.purge();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('last_open_timestamp'), isNull);
      expect(prefs.getInt('map_cache_last_purge'), isNull);
      expect(prefs.getStringList('map_cache_preloaded_zones'), isNull);
      // Conservés :
      expect(prefs.getString('streetphare.peer_id'), 'sp-identite-stable');
      expect(prefs.getString('streetphare_apk_backup_path_v1'),
          '/data/app/backup.apk');
    });
  });

  group('Chaîne de secours persistée (bootstrap)', () {
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

    test('persistée puis relue avec la même clé maîtresse', () async {
      final masterKey = SecretKey(List<int>.filled(32, 0x11));
      const chain = <String>['cipher-1', 'cipher-2'];

      await persistBackupChain(chain, masterKey: masterKey);

      final loaded = await loadPersistedBackupChain(masterKey: masterKey);
      expect(loaded, chain);
    });

    test('ignorée si la clé maîtresse a changé (keystore réinitialisé)',
        () async {
      final oldKey = SecretKey(List<int>.filled(32, 0x11));
      final newKey = SecretKey(List<int>.filled(32, 0x22));

      await persistBackupChain(const ['cipher-1'], masterKey: oldKey);

      // Nouvelle clé → la chaîne n'est pas réutilisée (elle serait
      // indéchiffrable) : l'appelant doit la régénérer.
      final loaded = await loadPersistedBackupChain(masterKey: newKey);
      expect(loaded, isEmpty);
    });

    test('vide si rien n\'est persisté', () async {
      final masterKey = SecretKey(List<int>.filled(32, 0x11));
      expect(await loadPersistedBackupChain(masterKey: masterKey), isEmpty);
    });
  });

  group('MapCacheManager — purge du cache de tuiles', () {
    late Directory cacheDir;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      cacheDir = await Directory.systemTemp.createTemp('sp_tiles_test_');
      MapCacheManager.instance.setCacheDirForTesting(cacheDir);
    });

    tearDown(() async {
      if (await cacheDir.exists()) {
        await cacheDir.delete(recursive: true);
      }
    });

    test('supprime les tuiles expirées et conserve les récentes', () async {
      final oldFile = File('${cacheDir.path}/old_tile.png')
        ..writeAsBytesSync(List<int>.filled(16, 1));
      oldFile.setLastModifiedSync(
          DateTime.now().subtract(const Duration(days: 30)));

      final recentFile = File('${cacheDir.path}/recent_tile.png')
        ..writeAsBytesSync(List<int>.filled(16, 2));

      await MapCacheManager.instance.purgeExpired();

      expect(oldFile.existsSync(), isFalse);
      expect(recentFile.existsSync(), isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('map_cache_last_purge'), isNotNull);
    });

    test('hasCachedTiles détecte la présence de tuiles', () async {
      expect(await MapCacheManager.instance.hasCachedTiles(), isFalse);

      File('${cacheDir.path}/tile.png').writeAsBytesSync(<int>[1, 2, 3]);
      expect(await MapCacheManager.instance.hasCachedTiles(), isTrue);
    });
  });
}
