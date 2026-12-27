// lib/features/map/local_first_tile_provider.dart
//
// [TileProvider] flutter_map appliquant, pour CHAQUE tuile, la priorité :
//
//   1. Cache mémoire (session courante) ;
//   2. Cache local PERSISTANT (`getTileCacheDir`/`z/x/y.png`) ;
//   3. Serveur StreetPhare — `TileLayer.urlTemplate` ;
//   4. Internet OpenStreetMap — `TileLayer.fallbackUrl`, en dernier recours.
//
// Tout téléchargement réseau (3 ou 4) est ensuite PERSISTÉ dans le cache
// local : la tuile n'est donc demandée au serveur qu'UNE SEULE fois tant
// qu'elle reste dans le cache, ce qui soulage le serveur StreetPhare.
// En cas de 429 (limite de tuiles), on stoppe et on prévient l'utilisateur
// (voir [onTileRateLimited]) au lieu de contourner la limite.
//
// Optimisations réseau / stockage :
//   - chargements ANNULABLES (`supportsCancelLoading`) : une tuile élaguée ou
//     disposée avant la fin de son chargement abandonne sa requête HTTP
//     (`AbortableRequest`) et n'écrit rien ;
//   - timeout HTTP sur chaque requête de tuile ;
//   - budget du cache disque (`maxTileDiskCacheBytes`) : élagage automatique
//     en arrière-plan (isolate dédié) des tuiles les plus anciennes.

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;

import '../../services/map_tile_download_service.dart';

/// Chemin du fichier de cache disque d'une tuile : `<cacheDir>/<z>/<x>/<y>.png`.
///
/// Doit rester aligné avec le layout natif Android (cf.
/// `MapTileDownloadPlugin.kt` : `File(File(cacheDir, "$z/$x"), "$y.png")`) et
/// avec le pré-téléchargement (`MapTileDownloadService.downloadTile`).
String tileCacheFilePath(String cacheDir, TileCoordinates coordinates) =>
    '$cacheDir/${coordinates.z}/${coordinates.x}/${coordinates.y}.png';

/// Budget maximal du cache disque des tuiles (octets). Au-delà, les tuiles
/// les plus anciennes (date de modification) sont supprimées.
const int maxTileDiskCacheBytes = 200 * 1024 * 1024; // 200 Mio

/// Après élagage, le cache redescend sous cette fraction du budget
/// (hystérésis : évite de ré-élaguer à chaque nouvelle tuile).
const double tileCachePruneTargetRatio = 0.8;

/// Nombre d'écritures de tuiles entre deux élagages (au plus).
const int tileCachePruneEveryNWrites = 128;

/// Élague SYNCHRONEMENT le cache disque de tuiles `cacheDirPath` pour rester
/// sous [maxBytes], en supprimant les fichiers les plus anciens (mtime)
/// jusqu'à redescendre sous [tileCachePruneTargetRatio] × [maxBytes].
///
/// Retourne le nombre d'octets libérés. Fonction `dart:io` pure, destinée à
/// tourner dans un isolate dédié (cf. [pruneTileCacheDirectory]) pour ne
/// jamais bloquer l'isolate UI.
int pruneTileCacheDirectorySync(String cacheDirPath, int maxBytes) {
  final Directory root = Directory(cacheDirPath);
  if (!root.existsSync()) return 0;

  final List<({File file, DateTime modified, int size})> entries =
      <({File file, DateTime modified, int size})>[];
  int total = 0;
  for (final FileSystemEntity entity
      in root.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    try {
      final FileStat stat = entity.statSync();
      entries.add((file: entity, modified: stat.modified, size: stat.size));
      total += stat.size;
    } catch (_) {
      // Fichier disparu entre-temps : ignoré.
    }
  }
  if (total <= maxBytes) return 0;

  entries.sort((a, b) {
    final int byTime = a.modified.compareTo(b.modified);
    return byTime != 0 ? byTime : a.file.path.compareTo(b.file.path);
  });

  final int targetBytes = (maxBytes * tileCachePruneTargetRatio).round();
  int freed = 0;
  for (final e in entries) {
    if (total - freed <= targetBytes) break;
    try {
      e.file.deleteSync();
      freed += e.size;
    } catch (_) {
      // Best-effort (fichier verrouillé…) : on continue avec les suivants.
    }
  }

  // Supprime les sous-dossiers devenus vides (`z` / `z/x`).
  try {
    final List<Directory> dirs = root
        .listSync(recursive: true, followLinks: false)
        .whereType<Directory>()
        .toList()
      ..sort((a, b) => b.path.length.compareTo(a.path.length));
    for (final d in dirs) {
      try {
        if (d.listSync(followLinks: false).isEmpty) d.deleteSync();
      } catch (_) {
        // Best-effort.
      }
    }
  } catch (_) {
    // Best-effort.
  }

  return freed;
}

/// Élague le cache disque de tuiles dans un isolate dédié (n'immobilise pas
/// l'isolate UI). Retourne le nombre d'octets libérés.
Future<int> pruneTileCacheDirectory(String cacheDirPath, int maxBytes) =>
    Isolate.run(() => pruneTileCacheDirectorySync(cacheDirPath, maxBytes));

class LocalFirstTileProvider extends TileProvider {
  LocalFirstTileProvider({
    super.headers,
    MapTileDownloadService? downloadService,
    this.onTileRateLimited,
  }) : _downloadService = downloadService ?? MapTileDownloadService.instance {
    _liveInstances.add(this);
    // Élague en arrière-plan un éventuel cache disque devenu trop volumineux
    // (best-effort, no-op si le cache disque n'est pas disponible).
    unawaited(_pruneDiskCache());
  }

  /// Instances vivantes : permet de purger leur cache mémoire quand
  /// l'application passe en arrière-plan (cf. `_MemoryTrimObserver` dans
  /// `main.dart`) et de rendre la mémoire au système avant d'être tué.
  static final Set<LocalFirstTileProvider> _liveInstances =
      <LocalFirstTileProvider>{};

  /// Vide le cache mémoire (octets bruts des tuiles) de TOUTES les instances.
  /// Les tuiles seront relues depuis le cache disque au retour au premier
  /// plan (rapide, hors réseau).
  static void clearAllMemoryCaches() {
    for (final provider in _liveInstances) {
      provider._memoryTiles.clear();
    }
  }

  final MapTileDownloadService _downloadService;

  /// Appelé (au plus une fois toutes les [_notifyThrottle]) quand le serveur
  /// signale que la limite de tuiles est atteinte pour cet utilisateur.
  final void Function(Duration? waitFor)? onTileRateLimited;

  /// Évite de spammer l'utilisateur : une notification au plus toutes les
  /// 30 secondes, même si plusieurs tuiles retombent en 429.
  static const Duration _notifyThrottle = Duration(seconds: 30);
  DateTime? _lastNotify;

  /// Client HTTP partagé (réutilise les connexions).
  final http.Client _httpClient = http.Client();

  /// Cache mémoire de session : évite de relire le disque (ou le réseau) à
  /// chaque mouvement de carte. Borné pour ne pas croître indéfiniment.
  ///
  /// Politique d'éviction **LRU** : l'ordre d'insertion de la
  /// [LinkedHashMap] sert d'ordre d'utilisation (une tuile relue est déplacée
  /// en fin de table) et seule la plus ancienne entrée est retirée à
  /// saturation — auparavant un `clear()` vidait TOUT le cache, provoquant
  /// un « thrashing » (relectures disque/réseau) dès le 513ᵉ tile.
  static const int maxMemoryTiles = 512;
  final LinkedHashMap<String, Uint8List> _memoryTiles =
      LinkedHashMap<String, Uint8List>();

  /// Chemin du répertoire de cache PERSISTANT, résolu UNE SEULE fois (future
  /// mémoïsé : les premières tuiles se chargent en parallèle et ne doivent pas
  /// déclencher autant d'appels au MethodChannel).
  Future<String?>? _tileCacheDirFuture;

  /// Dossiers de cache disque `z/x` déjà créés (évite un `create()` par tuile).
  final Set<String> _createdTileDirs = <String>{};

  static String _memoryKey(TileCoordinates c) => '${c.z}/${c.x}/${c.y}';

  Uint8List? _memoryGet(TileCoordinates c) {
    final String key = _memoryKey(c);
    final Uint8List? bytes = _memoryTiles.remove(key);
    if (bytes == null) return null;
    // Remise en fin de table = « utilisée récemment » (LRU).
    _memoryTiles[key] = bytes;
    return bytes;
  }

  void _memoryPut(TileCoordinates c, Uint8List bytes) {
    final String key = _memoryKey(c);
    // Nouvelle tuile ou mise à jour : on la place en fin de table (MRU).
    _memoryTiles.remove(key);
    _memoryTiles[key] = bytes;
    // Évince uniquement la plus ancienne tant que la capacité est dépassée.
    while (_memoryTiles.length > maxMemoryTiles) {
      _memoryTiles.remove(_memoryTiles.keys.first);
    }
  }

  Future<String?> _tileCacheDirPath() {
    return _tileCacheDirFuture ??=
        _downloadService.getTileCacheDir().then<String?>((dir) {
      if (dir == null || dir.isEmpty) {
        // Indisponible (plateforme non supportée ou échec ponctuel) :
        // on pourra retenter au prochain appel.
        _tileCacheDirFuture = null;
        return null;
      }
      return dir;
    }).catchError((Object _) {
      _tileCacheDirFuture = null;
      return null;
    });
  }

  /// Nombre de tuiles écrites sur disque depuis le dernier élagage.
  int _persistedSincePrune = 0;

  /// Vrai pendant un élagage du cache disque (évite d'en lancer plusieurs).
  bool _pruneInProgress = false;

  /// Compte une écriture disque et déclenche un élagage en arrière-plan tous
  /// les [tileCachePruneEveryNWrites] fichiers (best-effort).
  void _noteDiskWrite() {
    _persistedSincePrune++;
    if (_persistedSincePrune < tileCachePruneEveryNWrites) return;
    _persistedSincePrune = 0;
    unawaited(_pruneDiskCache());
  }

  /// Élague le cache disque des tuiles pour rester sous
  /// [maxTileDiskCacheBytes] (dans un isolate dédié). Best-effort : n'échoue
  /// jamais bruyamment et ne bloque jamais l'isolate UI.
  Future<void> _pruneDiskCache() async {
    if (_pruneInProgress) return;
    _pruneInProgress = true;
    try {
      final String? cacheDir = await _tileCacheDirPath();
      if (cacheDir == null || cacheDir.isEmpty) return;
      await pruneTileCacheDirectory(cacheDir, maxTileDiskCacheBytes);
    } catch (_) {
      // Best-effort.
    } finally {
      _pruneInProgress = false;
    }
  }

  /// Active l'annulation des chargements de tuiles : flutter_map complète
  /// `cancelLoading` (dans `TileImage.dispose`) quand une tuile est
  /// disposée/élaguée avant la fin de son chargement → la requête HTTP en
  /// cours est abandonnée (`AbortableRequest`) et rien n'est écrit sur disque.
  @override
  bool get supportsCancelLoading => true;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    return _LocalFirstTileImageProvider(
      coordinates: coordinates,
      options: options,
      owner: this,
    );
  }

  @override
  ImageProvider getImageWithCancelLoadingSupport(
    TileCoordinates coordinates,
    TileLayer options,
    Future<void> cancelLoading,
  ) {
    return _LocalFirstTileImageProvider(
      coordinates: coordinates,
      options: options,
      owner: this,
      cancelLoading: cancelLoading,
    );
  }

  @override
  void dispose() {
    _liveInstances.remove(this);
    _createdTileDirs.clear();
    _memoryTiles.clear();
    _httpClient.close();
    super.dispose();
  }

  // --------------------------------------------------------------------------
  // Hooks @visibleForTesting
  // --------------------------------------------------------------------------

  @visibleForTesting
  void debugPutMemoryTile(TileCoordinates c, Uint8List bytes) =>
      _memoryPut(c, bytes);

  @visibleForTesting
  Uint8List? debugGetMemoryTile(TileCoordinates c) => _memoryGet(c);

  @visibleForTesting
  int get debugMemoryTileCount => _memoryTiles.length;

  void _notifyRateLimit(Duration? waitFor) {
    final DateTime now = DateTime.now();
    if (_lastNotify != null && now.difference(_lastNotify!) < _notifyThrottle) {
      return;
    }
    _lastNotify = now;
    onTileRateLimited?.call(waitFor);
  }
}

/// ImageProvider d'une tuile : résout la source réelle (mémoire → disque →
/// serveur → OSM) et expose une IDENTITÉ stable (`==`/`hashCode`) pour que le
/// cache d'images décodées de Flutter puisse réutiliser les tuiles.
class _LocalFirstTileImageProvider
    extends ImageProvider<_LocalFirstTileImageProvider> {
  _LocalFirstTileImageProvider({
    required this.coordinates,
    required TileLayer options,
    required this.owner,
    this.cancelLoading,
  })  : url = _resolveUrl(owner, coordinates, options),
        fallbackUrl = _resolveFallbackUrl(owner, coordinates, options);

  final TileCoordinates coordinates;
  final LocalFirstTileProvider owner;

  /// Complété par flutter_map (`TileImage.dispose`) quand la tuile est
  /// disposée/élaguée — avant ou après la fin du chargement. `null` quand le
  /// provider est créé via [LocalFirstTileProvider.getImage] (sans annulation).
  final Future<void>? cancelLoading;

  /// Vrai une fois [cancelLoading] complété (tuile devenue inutile).
  bool _cancelled = false;
  bool _cancelBound = false;

  /// URL primaire résolue pour cette tuile (serveur StreetPhare).
  ///
  /// Avec [fallbackUrl], elle constitue l'identité de la tuile pour le cache
  /// d'images de Flutter (voir [operator ==]).
  final String url;

  /// URL de repli résolue (OpenStreetMap), ou `null` si aucun repli.
  final String? fallbackUrl;

  /// Résout l'URL primaire via [LocalFirstTileProvider.getTileUrl], en
  /// tolérant l'absence de `urlTemplate`/`wmsOptions` (l'échec réel est levé
  /// au chargement de la tuile, pas à la construction du provider).
  static String _resolveUrl(
    LocalFirstTileProvider owner,
    TileCoordinates coordinates,
    TileLayer options,
  ) {
    try {
      return owner.getTileUrl(coordinates, options);
    } catch (_) {
      return options.urlTemplate ?? '';
    }
  }

  /// Résout l'URL de repli (voir [_resolveUrl]).
  static String? _resolveFallbackUrl(
    LocalFirstTileProvider owner,
    TileCoordinates coordinates,
    TileLayer options,
  ) {
    try {
      return owner.getTileFallbackUrl(coordinates, options);
    } catch (_) {
      return options.fallbackUrl;
    }
  }

  @override
  Future<_LocalFirstTileImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) =>
      SynchronousFuture(this);

  /// Deux providers décrivant la MÊME tuile doivent être égaux : [obtainKey]
  /// renvoie `this`, donc cette égalité EST la clé du cache d'images de
  /// Flutter (`PaintingBinding.instance.imageCache`). Sans elle (égalité par
  /// identité), chaque `getImage()` produisait une clé unique → aucun hit du
  /// cache et re-décodage PNG de la tuile à chaque reconstruction du widget.
  ///
  /// Sont volontairement EXCLUS de l'égalité (comme pour le
  /// `NetworkTileImageProvider` de flutter_map) : `owner`, `downloadService`
  /// et `headers` — ils ne changent pas le contenu de la tuile.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is _LocalFirstTileImageProvider &&
          other.coordinates == coordinates &&
          other.url == url &&
          other.fallbackUrl == fallbackUrl);

  @override
  int get hashCode => Object.hash(coordinates, url, fallbackUrl);

  @override
  ImageStreamCompleter loadImage(
    _LocalFirstTileImageProvider key,
    ImageDecoderCallback decode,
  ) {
    _bindCancellation();
    // MultiFrameImageStreamCompleter (et non OneFrameImageStreamCompleter) :
    // ce dernier appelait setImage() sur un stream déjà disposé quand la tuile
    // sortait de l'écran avant la fin du décodage → StateError
    // « Stream has been disposed ». MultiFrame gère ce cas proprement.
    return MultiFrameImageStreamCompleter(
      codec: _loadCodec(decode),
      scale: 1.0,
    );
  }

  /// Écoute [cancelLoading] (une seule fois) pour marquer la tuile annulée.
  void _bindCancellation() {
    if (_cancelBound) return;
    _cancelBound = true;
    cancelLoading?.then((_) => _cancelled = true);
  }

  /// Codec « annulé » : tuile transparente (jamais visible) + éviction de la
  /// clé du cache d'images pour que cette tuile transparente n'y soit pas
  /// conservée (même logique que pour les échecs).
  Future<ui.Codec> _cancelledCodec(ImageDecoderCallback decode) {
    unawaited(evict());
    return _decode(TileProvider.transparentImage, decode);
  }

  /// Résout la source réelle de la tuile dans l'ordre
  /// mémoire → cache local → serveur → OSM, et PERSISTE tout téléchargement
  /// réseau dans le cache local pour soulager le serveur.
  ///
  /// Si la tuile est annulée en cours de route ([cancelLoading] complété), le
  /// chargement s'arrête au prochain point d'attente : aucune écriture disque,
  /// aucune mise en cache mémoire, et la tuile transparente est renvoyée.
  Future<ui.Codec> _loadCodec(ImageDecoderCallback decode) async {
    if (_cancelled) return _cancelledCodec(decode);

    // 1) Cache mémoire (session courante).
    final Uint8List? cached = owner._memoryGet(coordinates);
    if (cached != null) return _decode(cached, decode);

    // 2) Cache local persistant. Le chemin est calculé en Dart à partir du
    //    dossier de cache résolu UNE seule fois (même layout que le natif :
    //    `<cacheDir>/z/x/y.png`) : plus d'aller-retour MethodChannel par
    //    tuile (`getLocalTilePath` était appelé pour chaque tuile).
    final String? cacheDir = await owner._tileCacheDirPath();
    if (_cancelled) return _cancelledCodec(decode);
    if (cacheDir != null) {
      final File file = File(tileCacheFilePath(cacheDir, coordinates));
      try {
        final Uint8List bytes = await file.readAsBytes();
        if (_cancelled) return await _cancelledCodec(decode);
        if (bytes.isNotEmpty) {
          owner._memoryPut(coordinates, bytes);
          return await _decode(bytes, decode);
        }
      } on FileSystemException {
        // Tuile absente du cache disque → on passe au réseau.
      }
    }

    // 3) Serveur StreetPhare (puis persistance locale en arrière-plan).
    try {
      final Uint8List bytes = await _fetch(url, isServer: true);
      if (_cancelled) return await _cancelledCodec(decode);
      owner._memoryPut(coordinates, bytes);
      // Décoder AVANT d'écrire sur disque : l'affichage de la tuile ne doit
      // pas attendre l'I/O disque. La persistance est lancée en arrière-plan
      // (best-effort, jamais bloquante pour l'affichage).
      final ui.Codec codec = await _decode(bytes, decode);
      unawaited(_persistToDisk(bytes));
      return codec;
    } on _RateLimitException catch (error) {
      // 429 : on informe l'utilisateur et on NE bascule PAS vers OSM,
      // par respect de la limite demandée par le serveur.
      owner._notifyRateLimit(error.waitFor);
      // La tuile transparente ne doit pas rester dans le cache d'images
      // (sinon la tuile resterait blanche même après la fin du quota) :
      // évincer une image encore « pending » retire son écouteur de cache
      // et empêche son insertion (cf. ImageCache.evict).
      unawaited(evict());
      return _decode(TileProvider.transparentImage, decode);
    } on Exception catch (_) {
      // Abandon (tuile annulée) → pas de repli OSM inutile.
      if (_cancelled) return _cancelledCodec(decode);
      // Serveur injoignable/en erreur → on tente le fallback OSM.
    }

    // 4) Internet OpenStreetMap (uniquement si le serveur est indisponible).
    final String? osmUrl = fallbackUrl;
    if (osmUrl != null) {
      try {
        final Uint8List bytes = await _fetch(osmUrl, isServer: false);
        if (_cancelled) return await _cancelledCodec(decode);
        owner._memoryPut(coordinates, bytes);
        final ui.Codec codec = await _decode(bytes, decode);
        unawaited(_persistToDisk(bytes));
        return codec;
      } on Exception catch (_) {
        // OSM indisponible également.
      }
    }

    // Échec total → tuile transparente (pas de crash). On évince la clé du
    // cache d'images pour permettre une nouvelle tentative au prochain
    // affichage de la tuile (voir le cas 429 ci-dessus).
    unawaited(evict());
    return _decode(TileProvider.transparentImage, decode);
  }

  /// Timeout d'une requête de tuile : évite qu'une requête bloquée
  /// n'immobilise indéfiniment le chargement de la tuile.
  static const Duration _fetchTimeout = Duration(seconds: 12);

  /// Récupère la tuile HTTP ; lève [_RateLimitException] sur un 429 serveur.
  ///
  /// Requête annulable (`AbortableRequest`) liée à [cancelLoading] : si la
  /// tuile est disposée/élaguée avant la fin du chargement, la requête HTTP
  /// en cours est abandonnée.
  Future<Uint8List> _fetch(String url, {required bool isServer}) async {
    final http.Response response;
    try {
      final http.AbortableRequest request = http.AbortableRequest(
        'GET',
        Uri.parse(url),
        abortTrigger: cancelLoading,
      )..headers.addAll(owner.headers);
      final http.StreamedResponse streamed =
          await owner._httpClient.send(request).timeout(_fetchTimeout);
      response =
          await http.Response.fromStream(streamed).timeout(_fetchTimeout);
    } catch (_) {
      throw const _FetchException();
    }

    if (response.statusCode == 200) return response.bodyBytes;

    if (isServer && response.statusCode == 429) {
      throw _RateLimitException(_parseRetryAfter(response));
    }
    throw const _FetchException();
  }

  Duration? _parseRetryAfter(http.Response response) {
    final String? raw = response.headers['retry-after'];
    if (raw == null) return null;
    final int? seconds = int.tryParse(raw.trim());
    return seconds == null ? null : Duration(seconds: seconds);
  }

  /// Copie la tuile téléchargée dans le cache local PERSISTANT
  /// (`<cacheDir>/z/x/y.png`) pour qu'elle soit servie en local lors des
  /// prochains mouvements de carte, sans re-solliciter le serveur.
  ///
  /// Lancée en arrière-plan (`unawaited`) APRÈS le décodage : ne bloque jamais
  /// l'affichage. `flush: false` (pas de fsync) limite le coût I/O.
  Future<void> _persistToDisk(Uint8List bytes) async {
    if (_cancelled) return; // tuile devenue inutile : ne rien écrire
    final String? cacheDir = await owner._tileCacheDirPath();
    if (cacheDir == null || cacheDir.isEmpty) return;

    final String dirPath = '$cacheDir/${coordinates.z}/${coordinates.x}';
    final String filePath = tileCacheFilePath(cacheDir, coordinates);
    try {
      // Un seul `create(recursive: true)` par dossier `z/x` (mémorisé).
      if (owner._createdTileDirs.add(dirPath)) {
        await Directory(dirPath).create(recursive: true);
      }
      final File file = File(filePath);
      if (!file.existsSync()) {
        await file.writeAsBytes(bytes, flush: false);
        // Compte l'écriture (déclenche l'élagage du cache disque au seuil).
        owner._noteDiskWrite();
      }
    } catch (_) {
      // Dossier peut-être supprimé entre-temps : on oublie son état pour
      // retenter sa création au prochain passage. Persistance best-effort :
      // ne doit jamais casser l'affichage.
      owner._createdTileDirs.remove(dirPath);
    }
  }

  Future<ui.Codec> _decode(
    Uint8List bytes,
    ImageDecoderCallback decode,
  ) async {
    final ui.ImmutableBuffer buffer =
        await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }
}

class _RateLimitException implements Exception {
  _RateLimitException(this.waitFor);
  final Duration? waitFor;
}

class _FetchException implements Exception {
  const _FetchException();
}
