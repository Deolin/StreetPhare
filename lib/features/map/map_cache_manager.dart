// lib/features/map/map_cache_manager.dart
//
// Gestionnaire de cache des tuiles cartographiques.
//
// Règles métier :
//   - Durée minimale de rétention : 7 jours.
//   - Durée maximale de rétention : 30 jours (strict).
//   - La valeur est pilotée par `AppPreferencesStore.mapCacheMaxAgeDays`
//     (plage 7–30, défaut 7).
//   - Les tuiles au-delà de la durée configurée sont signalées
//     comme expirées.
//   - Un avertissement proactif est levé si un événement est planifié
//     à plus de 30 jours (cf. events_screen.dart).
//
// v2.3 — Intégration avec MapTileDownloadService :
//   `preloadZone()` déclenche désormais de vrais téléchargements natifs
//   via le DownloadManager Android (fallback automatique OSM si le
//   serveur privé est inaccessible).

import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../debug/debug_log.dart';
import '../../services/map_tile_download_service.dart';
import '../settings/data/app_preferences_store.dart';

/// Supprime (synchrone — exécutée dans un isolate dédié) les fichiers du cache
/// plus vieux que [cutoffMillis], puis nettoie les dossiers devenus vides.
({int purgedCount, int freedBytes}) _purgeExpiredSync(
  String dirPath,
  int cutoffMillis,
) {
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return (purgedCount: 0, freedBytes: 0);

  var purgedCount = 0;
  var freedBytes = 0;
  try {
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is! File) continue;
      try {
        final stat = entity.statSync();
        if (stat.modified.millisecondsSinceEpoch < cutoffMillis) {
          entity.deleteSync();
          purgedCount++;
          freedBytes += stat.size;
        }
      } catch (_) {
        // Fichier verrouillé ou supprimé entre-temps : on continue.
      }
    }
    _cleanEmptyDirsSync(dir);
  } catch (_) {
    // Répertoire illisible : rien de plus à faire.
  }
  return (purgedCount: purgedCount, freedBytes: freedBytes);
}

/// Supprime récursivement les dossiers vides.
void _cleanEmptyDirsSync(Directory dir) {
  try {
    for (final entity in dir.listSync()) {
      if (entity is! Directory) continue;
      _cleanEmptyDirsSync(entity);
      try {
        if (entity.listSync().isEmpty) entity.deleteSync();
      } catch (_) {
        // Dossier non supprimable : ignoré.
      }
    }
  } catch (e) {
    debugIgnored('map_cache_manager', e);
  }
}

/// Vrai si [dirPath] contient au moins un fichier (synchrone — isolate dédié).
bool _containsFileSync(String dirPath) {
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return false;
  try {
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is File) return true;
    }
  } catch (e) {
    debugIgnored('map_cache_manager', e);
  }
  return false;
}

/// Taille totale (octets) des fichiers de [dirPath] (synchrone — isolate dédié).
int _totalSizeSync(String dirPath) {
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return 0;
  var total = 0;
  try {
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is! File) continue;
      try {
        total += entity.lengthSync();
      } catch (e) {
        debugIgnored('map_cache_manager', e);
      }
    }
  } catch (e) {
    debugIgnored('map_cache_manager', e);
  }
  return total;
}

/// Gestionnaire singleton du cache de tuiles cartographiques.
class MapCacheManager {
  MapCacheManager._();
  static final MapCacheManager instance = MapCacheManager._();

  /// Durée minimale de rétention du cache (en jours).
  static const int minCacheDays = 7;

  /// Durée maximale de rétention du cache (en jours).
  static const int maxCacheDays = 30;

  /// Durée par défaut (en jours).
  static const int defaultCacheDays = 7;

  /// Clé SharedPreferences pour l'horodatage du dernier nettoyage.
  static const String _keyLastPurge = 'map_cache_last_purge';

  Directory? _cacheDir;

  /// Force le répertoire de cache (tests uniquement).
  @visibleForTesting
  void setCacheDirForTesting(Directory dir) => _cacheDir = dir;

  /// Expose la durée actuelle de rétention depuis les préférences,
  /// clampée entre [minCacheDays] et [maxCacheDays].
  int get currentMaxAgeDays {
    final prefs = AppPreferencesStore.instance.value;
    return prefs.mapCacheMaxAgeDays.clamp(minCacheDays, maxCacheDays);
  }

  /// Initialise le gestionnaire de cache de tuiles.
  ///
  /// Localise le répertoire de cache des tuiles et purge
  /// les entrées expirées.
  Future<void> init() async {
    try {
      // Répertoire PERSISTANT des tuiles : on interroge le natif (Android
      // `getExternalFilesDir`, non effacé par « vider le cache »). Repli sur
      // le dossier documents de l'app si le canal natif est indisponible.
      final nativeDir = await MapTileDownloadService.instance.getTileCacheDir();
      if (nativeDir != null && nativeDir.isNotEmpty) {
        _cacheDir = Directory(nativeDir);
      } else {
        final appDir = await getApplicationDocumentsDirectory();
        _cacheDir = Directory('${appDir.path}/map_tiles_cache');
      }
      if (!_cacheDir!.existsSync()) {
        _cacheDir!.createSync(recursive: true);
      }

      if (kDebugMode) {
        debugPrint(
          '[MapCacheManager] Cache tuiles initialisé '
          '(TTL = $currentMaxAgeDays jours, '
          'répertoire: ${_cacheDir!.path}).',
        );
      }

      await purgeExpired();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[MapCacheManager] Erreur initialisation: $e');
      }
    }
  }

  /// Met à jour la durée de rétention du cache suite à un changement
  /// des préférences utilisateur (via le slider des paramètres).
  Future<void> updateRetention(int days) async {
    final clamped = days.clamp(minCacheDays, maxCacheDays);
    await AppPreferencesStore.instance.setMapCacheMaxAgeDays(clamped);

    if (kDebugMode) {
      debugPrint('[MapCacheManager] TTL mis à jour → $clamped jours.');
    }

    await purgeExpired();
  }

  /// Purge les tuiles dont l'âge dépasse la durée configurée.
  ///
  /// Le parcours du répertoire (potentiellement des milliers de fichiers) et
  /// les suppressions sont exécutés dans un ISOLATE dédié : le
  /// `listSync(recursive: true)` + `stat()` par fichier figeaient sinon
  /// l'isolate UI au démarrage (splash) et à l'ouverture des réglages.
  ///
  /// Parcourt le répertoire de cache local et supprime les fichiers
  /// plus vieux que [currentMaxAgeDays] jours.
  Future<void> purgeExpired() async {
    final cacheDir = _cacheDir;
    if (cacheDir == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final lastPurgeMillis = prefs.getInt(_keyLastPurge);
      final now = DateTime.now();

      // Ne purge pas plus d'une fois par jour pour éviter
      // des opérations disque trop fréquentes.
      if (lastPurgeMillis != null) {
        final lastPurge = DateTime.fromMillisecondsSinceEpoch(lastPurgeMillis);
        if (now.difference(lastPurge).inHours < 24) {
          return;
        }
      }

      final cutoffMillis = now
          .subtract(Duration(days: currentMaxAgeDays))
          .millisecondsSinceEpoch;
      final dirPath = cacheDir.path;
      final result = await Isolate.run(
        () => _purgeExpiredSync(dirPath, cutoffMillis),
      );

      await prefs.setInt(_keyLastPurge, now.millisecondsSinceEpoch);

      if (kDebugMode && result.purgedCount > 0) {
        debugPrint(
          '[MapCacheManager] Purge terminée : '
          '${result.purgedCount} fichiers supprimés '
          '(${_formatBytes(result.freedBytes)}).',
        );
      }

      if (kDebugMode) {
        debugPrint(
          '[MapCacheManager] Cache nettoyé. '
          'Seuil : $currentMaxAgeDays jours.',
        );
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[MapCacheManager] Erreur purge: $e');
      }
    }
  }

  /// Déclenche un téléchargement d'arrière-plan des tuiles pour la
  /// zone couverte par une commune donnée.
  ///
  /// Utilise le [MapTileDownloadService] qui délègue au
  /// DownloadManager Android natif avec fallback automatique OSM.
  ///
  /// [zoneLabel] : nom de la commune (ex: "Bruxelles").
  /// [centerLat] / [centerLng] : coordonnées du centre approximatif.
  /// [radiusKm] : rayon de couverture en km (défaut 5 km).
  ///
  /// Les tuiles sont téléchargées pour les niveaux de zoom 12 à 15
  /// (échelle région → rue).
  Future<void> preloadZone({
    required String zoneLabel,
    required double centerLat,
    required double centerLng,
    double radiusKm = 5.0,
  }) async {
    if (kDebugMode) {
      debugPrint(
        '[MapCacheManager] Préchargement zone "$zoneLabel" '
        '($radiusKm km autour de $centerLat, $centerLng)…',
      );
    }

    // ── Persistance de la zone dans les préférences ───────────────────
    final prefs = await SharedPreferences.getInstance();
    const zonesKey = 'map_cache_preloaded_zones';
    final existing = prefs.getStringList(zonesKey) ?? [];
    if (!existing.contains(zoneLabel)) {
      existing.add(zoneLabel);
      if (existing.length > 20) existing.removeAt(0);
      await prefs.setStringList(zonesKey, existing);
    }

    // ── Déclenchement des téléchargements via DownloadManager ─────────
    // Calcule le rectangle géographique approximatif.
    const kmPerDeg = 1.0 / 111.32; // 1° ≈ 111.32 km
    final delta = radiusKm * kmPerDeg;
    final swLat = centerLat - delta;
    final swLng = centerLng - delta;
    final neLat = centerLat + delta;
    final neLng = centerLng + delta;

    // Niveaux de zoom : 12 (ville) à 15 (rue).
    const minZoom = 12;
    const maxZoom = 15;

    final service = MapTileDownloadService.instance;
    service.startTracking();

    for (var z = minZoom; z <= maxZoom; z++) {
      final bounds = MapTileDownloadService.tileBoundsForArea(
        swLat: swLat,
        swLng: swLng,
        neLat: neLat,
        neLng: neLng,
        z: z,
      );

      final tileCount =
          (bounds.maxX - bounds.minX + 1) * (bounds.maxY - bounds.minY + 1);

      if (kDebugMode) {
        debugPrint(
          '[MapCacheManager] Zoom $z → $tileCount tuiles '
          '(x:${bounds.minX}–${bounds.maxX}, y:${bounds.minY}–${bounds.maxY})',
        );
      }

      await service.downloadTileBatch(
        minZ: z,
        maxZ: z,
        minX: bounds.minX,
        maxX: bounds.maxX,
        minY: bounds.minY,
        maxY: bounds.maxY,
      );
    }

    if (kDebugMode) {
      debugPrint(
        '[MapCacheManager] ✅ Zone "$zoneLabel" : '
        'téléchargements planifiés (zoom $minZoom–$maxZoom).',
      );
    }
  }

  /// Vérifie si des tuiles sont déjà présentes pour une zone donnée.
  ///
  /// Retourne `true` si le cache contient au moins un fichier (parcours
  /// exécuté dans un isolate dédié pour ne pas figer l'isolate UI).
  Future<bool> hasCachedTiles() async {
    final cacheDir = _cacheDir;
    if (cacheDir == null) return false;
    try {
      final dirPath = cacheDir.path;
      return await Isolate.run(() => _containsFileSync(dirPath));
    } catch (e) {
      debugPrint('[MapCacheManager] ⚠ Erreur vérification tuiles: $e');
      return false;
    }
  }

  /// Retourne la taille totale du cache en octets (calcul dans un isolate).
  Future<int> getCacheSize() async {
    final cacheDir = _cacheDir;
    if (cacheDir == null) return 0;
    try {
      final dirPath = cacheDir.path;
      return await Isolate.run(() => _totalSizeSync(dirPath));
    } catch (e) {
      debugPrint('[MapCacheManager] ⚠ Erreur calcul taille cache: $e');
      return 0;
    }
  }

  /// Formate un nombre d'octets en chaîne lisible.
  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes o';
    if (bytes < 1048576) return '${(bytes / 1024).toStringAsFixed(1)} Ko';
    return '${(bytes / 1048576).toStringAsFixed(1)} Mo';
  }
}
