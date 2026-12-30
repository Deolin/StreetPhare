// lib/services/background_surveillance.dart
//
// Surveillance en arrière-plan — exécutée dans l'isolate du service
// avant-plan (flutter_foreground_task), donc active même application fermée.
//
// Le service avant-plan (« 🔦 StreetPhare — surveillance active ») maintient
// un isolate dédié. Ce service y fait la surveillance RÉELLE de la zone :
//
//   * écoute du relay WebSocket (`NetworkConfig.relayUrl`) qui diffuse en
//     temps réel les signalements (`new_alert`, `report_validated`), les
//     messages Hive P2P (`hive_p2p_message`), les enveloppes fiables
//     `{v:1, d:{...}}` et le backlog serveur (`welcome`) ;
//   * interrogation périodique du serveur (`GET /api/alerts/active`) pour
//     rattraper les signalements manqués hors-ligne ;
//   * notification locale pour chaque nouveau signalement / message
//     (déduplication par identifiant, filtrage par rayon autour de la
//     dernière position connue de l'utilisateur).
//
// La dernière position, le rayon, l'identité locale et un battement de cœur
// « isolate principal vivant » sont fournis par [BackgroundSurveillanceBridge]
// (stockage clé/valeur partagé de flutter_foreground_task). Quand l'isolate
// principal est vivant, il notifie lui-même : la surveillance d'arrière-plan
// reste silencieuse (aucun doublon) mais continue de mémoriser ce qu'elle voit.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/models/alert_model.dart';
import '../core/network/shared_http_client.dart';
import '../database/alert_ttl_policy.dart';
import '../debug/debug_log.dart';
import '../features/messaging/domain/models/hive_message.dart';
import '../network/network_config.dart';
import 'notification_dedup_store.dart';
import 'notification_service.dart';

/// Clés du stockage partagé entre l'isolate principal et le service.
class SurveillanceKeys {
  SurveillanceKeys._();

  static const String lat = 'sp_surv_lat';
  static const String lng = 'sp_surv_lng';
  static const String radiusKm = 'sp_surv_radius_km';
  static const String selfSenderId = 'sp_surv_self_id';
  static const String seenAlertIds = 'sp_surv_seen_alerts';
  static const String seenMessageIds = 'sp_surv_seen_messages';
  static const String mainIsolateAliveAt = 'sp_surv_ui_alive_at';
}

/// Notifieur utilisé par la surveillance (implémentation réelle :
/// [NotificationService], injectable pour les tests).
abstract class SurveillanceNotifier {
  /// Affiche une notification de signalement.
  ///
  /// [latitude] / [longitude] : position du signalement (optionnelle) —
  /// permet de centrer la carte sur le signalement quand l'utilisateur
  /// touche la notification.
  Future<void> showAlert({
    required String title,
    required String body,
    required int id,
    double? latitude,
    double? longitude,
  });

  Future<void> showMessage(HiveMessage message);
}

/// Stockage clé/valeur de la surveillance (implémentation réelle :
/// flutter_foreground_task, en mémoire pour les tests).
abstract class SurveillanceStore {
  Future<double?> readDouble(String key);
  Future<int?> readInt(String key);
  Future<String?> readString(String key);
  Future<void> writeDouble(String key, double value);
  Future<void> writeInt(String key, int value);
  Future<void> writeString(String key, String value);
}

class _NotificationServiceSurveillanceNotifier implements SurveillanceNotifier {
  const _NotificationServiceSurveillanceNotifier();

  @override
  Future<void> showAlert({
    required String title,
    required String body,
    required int id,
    double? latitude,
    double? longitude,
  }) =>
      NotificationService.instance.showAlertNotification(
        title: title,
        body: body,
        id: id,
        latitude: latitude,
        longitude: longitude,
      );

  @override
  Future<void> showMessage(HiveMessage message) async {
    NotificationService.instance.enqueueHiveMessage(message);
  }
}

class _FgTaskSurveillanceStore implements SurveillanceStore {
  const _FgTaskSurveillanceStore();

  @override
  Future<double?> readDouble(String key) async {
    try {
      return await FlutterForegroundTask.getData<double>(key: key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<int?> readInt(String key) async {
    try {
      return await FlutterForegroundTask.getData<int>(key: key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> readString(String key) async {
    try {
      return await FlutterForegroundTask.getData<String>(key: key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeDouble(String key, double value) async {
    try {
      await FlutterForegroundTask.saveData(key: key, value: value);
    } catch (e) {
      debugIgnored('background_surveillance', e);
    }
  }

  @override
  Future<void> writeInt(String key, int value) async {
    try {
      await FlutterForegroundTask.saveData(key: key, value: value);
    } catch (e) {
      debugIgnored('background_surveillance', e);
    }
  }

  @override
  Future<void> writeString(String key, String value) async {
    try {
      await FlutterForegroundTask.saveData(key: key, value: value);
    } catch (e) {
      debugIgnored('background_surveillance', e);
    }
  }
}

/// Surveillance en arrière-plan des signalements et messages.
class BackgroundSurveillance {
  BackgroundSurveillance({
    required SurveillanceStore store,
    required SurveillanceNotifier notifier,
    String? relayUrl,
    String? apiBaseUrl,
    Duration pollInterval = const Duration(seconds: 60),
    Duration relayHeartbeat = const Duration(seconds: 15),
    Duration mainIsolateAliveWindow = const Duration(seconds: 45),
    double defaultRadiusKm = 30.0,
    DateTime Function()? clock,
  })  : _store = store,
        _notifier = notifier,
        _relayUrl = relayUrl ?? NetworkConfig.relayUrl,
        _apiBaseUrl = apiBaseUrl ?? NetworkConfig.baseUrl,
        _pollInterval = pollInterval,
        _relayHeartbeat = relayHeartbeat,
        _mainIsolateAliveWindow = mainIsolateAliveWindow,
        _radiusKm = defaultRadiusKm,
        _now = clock ?? DateTime.now;

  /// Instance de production (utilisée par le service avant-plan).
  static final BackgroundSurveillance instance = BackgroundSurveillance(
    store: const _FgTaskSurveillanceStore(),
    notifier: const _NotificationServiceSurveillanceNotifier(),
  );

  final SurveillanceStore _store;
  final SurveillanceNotifier _notifier;
  final String _relayUrl;
  final String _apiBaseUrl;
  final Duration _pollInterval;
  final Duration _relayHeartbeat;
  final Duration _mainIsolateAliveWindow;
  final DateTime Function() _now;

  /// Taille max des caches d'identifiants « déjà vus ».
  static const int _maxSeenIds = 200;

  double? _lat;
  double? _lng;
  double _radiusKm;
  String? _selfSenderId;

  final Set<String> _seenAlertIds = <String>{};
  final Set<String> _seenMessageIds = <String>{};

  bool _started = false;

  // ── Relay WebSocket ──────────────────────────────────────────────────
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  bool _connecting = false;
  int _reconnectAttempts = 0;

  // ── Polling HTTP ─────────────────────────────────────────────────────
  Timer? _pollTimer;
  bool _polling = false;

  bool get isStarted => _started;

  /// Démarre la surveillance : charge l'état partagé, se connecte au relay
  /// et lance le polling périodique des alertes actives.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    await _loadState();
    unawaited(_connectRelay());
    _startPolling();
    if (kDebugMode) {
      debugPrint('[BgSurveillance] démarrée '
          '(relay=$_relayUrl, position=${_lat != null})');
    }
  }

  /// Arrête la surveillance (service avant-plan arrêté).
  Future<void> stop() async {
    _started = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _wsSub?.cancel();
    _wsSub = null;
    try {
      await _channel?.sink.close();
    } catch (e) {
      debugIgnored('background_surveillance', e);
    }
    _channel = null;
    _connecting = false;
    if (kDebugMode) debugPrint('[BgSurveillance] arrêtée');
  }

  /// Tick périodique (appelé par `StreetPhareTaskHandler.onRepeatEvent`) :
  /// relance le polling et la connexion relay si nécessaire.
  Future<void> tick() async {
    if (!_started) return;
    await _loadState();
    if (_channel == null && !_connecting) {
      unawaited(_connectRelay());
    }
    await pollActiveAlerts();
  }

  /// Lit la position, le rayon, l'identité locale et les caches partagés.
  Future<void> _loadState() async {
    try {
      final lat = await _store.readDouble(SurveillanceKeys.lat);
      final lng = await _store.readDouble(SurveillanceKeys.lng);
      if (lat != null && lng != null) {
        _lat = lat;
        _lng = lng;
      }
      final radius = await _store.readDouble(SurveillanceKeys.radiusKm);
      if (radius != null && radius > 0) _radiusKm = radius;
      _selfSenderId = await _store.readString(SurveillanceKeys.selfSenderId) ??
          _selfSenderId;
      _seenAlertIds.addAll(
        await _readSeenIds(SurveillanceKeys.seenAlertIds),
      );
      // Fusionne les identifiants déjà notifiés par l'isolate principal
      // (stockés séparément) : un signalement notifié par l'app avant le
      // redémarrage ne doit pas être re-notifié depuis le backlog rejoué.
      _seenAlertIds.addAll(
        await _readSeenIds(NotificationDedupKeys.alerts),
      );
      _seenMessageIds.addAll(
        await _readSeenIds(SurveillanceKeys.seenMessageIds),
      );
      _seenMessageIds.addAll(
        await _readSeenIds(NotificationDedupKeys.messages),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('[BgSurveillance] loadState: $e');
    }
  }

  Future<List<String>> _readSeenIds(String key) async {
    final raw = await _store.readString(key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is List) return list.map((e) => e.toString()).toList();
    } catch (e) {
      debugIgnored('background_surveillance', e);
    }
    return const [];
  }

  @visibleForTesting
  void setUserPosition(double lat, double lng, {double? radiusKm}) {
    _lat = lat;
    _lng = lng;
    if (radiusKm != null && radiusKm > 0) _radiusKm = radiusKm;
  }

  @visibleForTesting
  Future<void> loadStateForTest() => _loadState();

  // ── Relay WebSocket ──────────────────────────────────────────────────

  Future<void> _connectRelay() async {
    if (!_started || _connecting || _channel != null) return;
    _connecting = true;

    final urlsToTry = <String>[_relayUrl];
    final localFallback = NetworkConfig.localhostRelayUrl;
    if (localFallback != _relayUrl) urlsToTry.add(localFallback);

    WebSocketChannel? channel;
    for (final url in urlsToTry) {
      if (!_started) break;
      try {
        final candidate = WebSocketChannel.connect(Uri.parse(url));
        await candidate.ready;
        channel = candidate;
        break;
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[BgSurveillance] relay échec $url: $e');
        }
        try {
          await channel?.sink.close();
        } catch (e) {
          debugIgnored('background_surveillance', e);
        }
        channel = null;
      }
    }

    if (channel == null) {
      _connecting = false;
      _scheduleReconnect();
      return;
    }
    if (!_started) {
      _connecting = false;
      try {
        await channel.sink.close();
      } catch (e) {
        debugIgnored('background_surveillance', e);
      }
      return;
    }

    _channel = channel;
    _connecting = false;
    _reconnectAttempts = 0;
    if (kDebugMode) debugPrint('[BgSurveillance] relay connecté');

    _wsSub = channel.stream.listen(
      (data) {
        try {
          if (data is String) {
            unawaited(handleRelayPayload(data));
          } else if (data is List<int>) {
            unawaited(handleRelayPayload(utf8.decode(data)));
          }
        } catch (e) {
          if (kDebugMode) debugPrint('[BgSurveillance] payload: $e');
        }
      },
      onError: (_) => _onRelayClosed(),
      onDone: _onRelayClosed,
      cancelOnError: false,
    );

    _startHeartbeat();
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    if (_relayHeartbeat <= Duration.zero) return;
    _heartbeatTimer = Timer.periodic(_relayHeartbeat, (_) {
      try {
        _channel?.sink.add(jsonEncode({
          'kind': 'ping',
          'id': 'bg-surveillance',
          'ts': _now().toUtc().toIso8601String(),
        }));
      } catch (_) {
        _onRelayClosed();
      }
    });
  }

  void _onRelayClosed() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    unawaited(_wsSub?.cancel());
    _wsSub = null;
    try {
      _channel?.sink.close();
    } catch (e) {
      debugIgnored('background_surveillance', e);
    }
    _channel = null;
    if (_started) _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (!_started) return;
    if (_reconnectTimer?.isActive ?? false) return;
    _reconnectAttempts++;
    final seconds = (1 << (_reconnectAttempts - 1).clamp(0, 5)).clamp(5, 60);
    _reconnectTimer = Timer(Duration(seconds: seconds), () {
      _reconnectTimer = null;
      unawaited(_connectRelay());
    });
  }

  // ── Polling HTTP des alertes actives ─────────────────────────────────

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(_pollInterval, (_) {
      unawaited(pollActiveAlerts());
    });
    unawaited(pollActiveAlerts());
  }

  /// Interroge `GET /api/alerts/active` pour rattraper les signalements
  /// manqués (hors-ligne, relay indisponible…).
  Future<void> pollActiveAlerts() async {
    if (_polling || !_started) return;
    _polling = true;
    try {
      final params = <String, String>{
        'radius_km': _radiusKm.toStringAsFixed(1),
      };
      if (_lat != null && _lng != null) {
        params['lat'] = _lat!.toStringAsFixed(6);
        params['lng'] = _lng!.toStringAsFixed(6);
      }
      final uri = Uri.parse('$_apiBaseUrl/api/alerts/active')
          .replace(queryParameters: params);
      final resp = await sharedHttpClient.get(
        uri,
        headers: const {'X-StreetPhare-Client': 'Surveillance/1.0'},
      ).timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) return;
      final json = jsonDecode(resp.body);
      if (json is Map && json['alerts'] is List) {
        await handleActiveAlerts(json['alerts'] as List);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[BgSurveillance] poll alerts: $e');
    } finally {
      _polling = false;
    }
  }

  // ── Traitement des payloads ──────────────────────────────────────────

  /// Traite un payload brut reçu du relay (ou du backlog serveur).
  ///
  /// Gère l'enveloppe fiable `{v: 1, mid, d: {...}}` (contenu applicatif
  /// dans `d`), le `welcome` serveur (backlog store-and-forward) puis les
  /// charges utiles `new_alert` / `report_validated`, `hive_p2p_message` et
  /// les alertes P2P directes.
  @visibleForTesting
  Future<void> handleRelayPayload(String raw) async {
    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) json = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return; // payload non-JSON (ping, etc.)
    }
    if (json == null) return;
    await _handlePayloadMap(json);
  }

  Future<void> _handlePayloadMap(Map<String, dynamic> json) async {
    // Enveloppe fiable (store-and-forward) : contenu applicatif dans `d`.
    if (json['v'] == 1 && json['d'] is Map) {
      final inner = json['d'];
      if (inner is Map) {
        await _handlePayloadMap(Map<String, dynamic>.from(inner));
      }
      return;
    }

    final kind = json['kind'] as String?;

    if (kind == 'welcome') {
      final missed = (json['missed'] ?? json['backlog']);
      if (missed is List) {
        for (final entry in missed) {
          if (entry is! Map) continue;
          final data = entry['data'];
          if (data is Map) {
            await _handlePayloadMap(Map<String, dynamic>.from(data));
          }
        }
      }
      return;
    }

    if (kind == 'new_alert' || kind == 'report_validated') {
      final alert = json['alert'];
      if (alert is Map) {
        await handleAlertJson(Map<String, dynamic>.from(alert));
      }
      return;
    }

    if (kind == 'hive_p2p_message') {
      final payload = json['payload'];
      if (payload is Map) {
        await handleMessageJson(
          Map<String, dynamic>.from(payload),
          senderId: json['sender_id']?.toString(),
        );
      }
      return;
    }

    // Alerte P2P directe (format `Alert.toJson()`).
    if (_looksLikeAlert(json)) {
      await handleAlertJson(json);
    }
  }

  bool _looksLikeAlert(Map<String, dynamic> json) {
    final hasPos = json.containsKey('lat') ||
        json.containsKey('latitude') ||
        json.containsKey('lng') ||
        json.containsKey('lon');
    final hasReporter = json['reporter_id'] is String ||
        json['userId'] is String ||
        json['euid'] is String;
    return json['id'] is String &&
        json['type'] is String &&
        hasPos &&
        hasReporter;
  }

  /// Traite la liste renvoyée par `GET /api/alerts/active`.
  @visibleForTesting
  Future<void> handleActiveAlerts(List<dynamic> alerts) async {
    for (final raw in alerts) {
      if (raw is Map) {
        await handleAlertJson(Map<String, dynamic>.from(raw));
      }
    }
  }

  /// Traite un signalement (JSON `Alert.toJson()` / serveur).
  ///
  /// Notification uniquement s'il est nouveau, non expiré, non émis par
  /// l'utilisateur local, et situé dans le rayon de surveillance autour de
  /// la dernière position connue.
  @visibleForTesting
  Future<void> handleAlertJson(Map<String, dynamic> json) async {
    final id = json['id']?.toString();
    if (id == null || id.isEmpty) return;
    if (_seenAlertIds.contains(id)) return;

    // Signalement émis par cet appareil → pas d'auto-notification.
    final reporter =
        (json['reporter_id'] ?? json['userId'] ?? json['euid'])?.toString();
    if (_selfSenderId != null && reporter == _selfSenderId) {
      _remember(_seenAlertIds, id);
      return;
    }

    // Expiration : createdAt + ttl_hours (défaut 24 h).
    final createdRaw = json['createdAt'] ?? json['timestamp'];
    final created =
        createdRaw == null ? null : DateTime.tryParse(createdRaw.toString());
    final ttlHours = (json['ttl_hours'] as num?)?.toInt() ?? 24;
    if (created != null &&
        _now()
            .toUtc()
            .isAfter(created.toUtc().add(Duration(hours: ttlHours)))) {
      _remember(_seenAlertIds, id);
      return;
    }

    // TTL métier (Phase 2) : un signalement obsolète selon la politique de
    // l'application (10 min dangers mobiles, 1 min dangers statiques, 30 min
    // pour un signalement en attente) ne doit JAMAIS déclencher de
    // notification — en particulier lorsqu'il est rejoué depuis le backlog
    // serveur (`welcome`) ou renvoyé par `/api/alerts/active`.
    if (!isAlertAliveForNotification(json)) {
      _remember(_seenAlertIds, id);
      return;
    }

    // Filtrage par rayon autour de la dernière position connue.
    final lat = _asDouble(json['lat'] ?? json['latitude']);
    final lng = _asDouble(json['lng'] ?? json['lon'] ?? json['longitude']);
    if (lat != null &&
        lng != null &&
        _lat != null &&
        _lng != null &&
        haversineMeters(_lat!, _lng!, lat, lng) > _radiusKm * 1000.0) {
      return; // hors zone : non mémorisé (notifié si l'utilisateur s'approche)
    }

    _remember(_seenAlertIds, id);
    await _persistSeen();

    // Isolate principal vivant : il notifie lui-même → pas de doublon.
    if (await _isMainIsolateAlive()) return;

    final typeLabel = alertTypeLabel(json['type']?.toString());
    await _notifier.showAlert(
      title: 'Alerte StreetPhare',
      body: '$typeLabel signalé à proximité.',
      id: id.hashCode,
      latitude: lat,
      longitude: lng,
    );
    if (kDebugMode) {
      debugPrint('[BgSurveillance] alerte notifiée : $id ($typeLabel)');
    }
  }

  /// Vrai si le signalement JSON est encore « vivant » selon la politique TTL
  /// métier de l'application ([AlertTtlPolicy]) : 10 min pour les dangers
  /// mobiles, 1 min pour les dangers statiques, et fenêtre d'affichage de
  /// 30 min pour un signalement `pending`.
  ///
  /// Tolérant : retourne `true` si le JSON ne permet pas de construire une
  /// alerte (on ne bloque pas une notification par excès de prudence).
  @visibleForTesting
  bool isAlertAliveForNotification(Map<String, dynamic> json) {
    try {
      final alert = Alert.fromJson(json);
      final now = _now().toUtc();
      if (!AlertTtlPolicy.isAlertAlive(alert, now: now)) return false;
      if (AlertTtlPolicy.isPendingExpired(alert, now: now)) return false;
      return true;
    } catch (_) {
      return true;
    }
  }

  /// Traite un message Hive P2P (`hive_p2p_message`).
  @visibleForTesting
  Future<void> handleMessageJson(
    Map<String, dynamic> json, {
    String? senderId,
  }) async {
    final id = json['id']?.toString();
    if (id == null || id.isEmpty) return;
    if (_seenMessageIds.contains(id)) return;

    // Message émis par cet appareil → pas d'auto-notification.
    final sender = senderId ?? json['sender']?.toString();
    if (_selfSenderId != null && sender == _selfSenderId) {
      _remember(_seenMessageIds, id);
      return;
    }

    // TTL applicatif des messages (24 h) : les vieux messages rejoués
    // depuis le backlog serveur ne doivent pas déclencher de notification.
    final sentAt = DateTime.tryParse(json['sentAt']?.toString() ?? '');
    if (sentAt != null &&
        _now().toUtc().difference(sentAt.toUtc()) > const Duration(hours: 24)) {
      _remember(_seenMessageIds, id);
      return;
    }

    _remember(_seenMessageIds, id);
    await _persistSeen();

    if (await _isMainIsolateAlive()) return;

    try {
      await _notifier.showMessage(HiveMessage.fromJson(json));
      if (kDebugMode) {
        debugPrint('[BgSurveillance] message notifié : $id');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[BgSurveillance] message invalide: $e');
    }
  }

  Future<bool> _isMainIsolateAlive() async {
    try {
      final ts = await _store.readInt(SurveillanceKeys.mainIsolateAliveAt);
      if (ts == null) return false;
      final aliveAt = DateTime.fromMillisecondsSinceEpoch(ts, isUtc: true);
      return _now().toUtc().difference(aliveAt) <= _mainIsolateAliveWindow;
    } catch (_) {
      return false;
    }
  }

  void _remember(Set<String> set, String id) {
    set.add(id);
    while (set.length > _maxSeenIds) {
      set.remove(set.first);
    }
  }

  Future<void> _persistSeen() async {
    try {
      await _store.writeString(
        SurveillanceKeys.seenAlertIds,
        jsonEncode(_seenAlertIds.toList()),
      );
      await _store.writeString(
        SurveillanceKeys.seenMessageIds,
        jsonEncode(_seenMessageIds.toList()),
      );
    } catch (e) {
      debugIgnored('background_surveillance', e);
    }
  }

  static double? _asDouble(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  /// Libellé lisible d'un type d'alerte (nom wire → texte français).
  @visibleForTesting
  static String alertTypeLabel(String? type) {
    switch ((type ?? '').trim()) {
      case 'barrage':
        return 'Barrage';
      case 'casseurs':
        return 'Casseurs';
      case 'danger':
        return 'Danger';
      case 'policiers':
        return 'Police';
      case 'autopompes':
        return 'Autopompes';
      case 'gazLacrymogenes':
      case 'gaz_lacrymogenes':
        return 'Gaz lacrymogènes';
      case 'filtre':
        return 'Filtre';
      case 'panic':
      case 'dangerCollectif':
      case 'danger_collectif':
        return 'Alerte Panic Collective';
      case 'density':
        return 'Densité';
      default:
        return 'Danger';
    }
  }

  /// Distance grand-cercle (m) entre deux points GPS.
  @visibleForTesting
  static double haversineMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const earthRadius = 6371000.0;
    double rad(double d) => d * math.pi / 180.0;
    final dLat = rad(lat2 - lat1);
    final dLng = rad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(rad(lat1)) *
            math.cos(rad(lat2)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadius * c;
  }
}

/// Pont entre l'isolate principal et la surveillance d'arrière-plan :
/// publie la position, le rayon, l'identité locale et un battement de cœur
/// « isolate principal vivant » dans le stockage partagé lu par
/// [BackgroundSurveillance].
class BackgroundSurveillanceBridge {
  BackgroundSurveillanceBridge._();

  static Timer? _heartbeatTimer;
  static double? _lastLat;
  static double? _lastLng;
  static DateTime? _lastPositionSavedAt;

  /// Le service avant-plan n'existe que sur Android/iOS.
  static bool get _isSupported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// Démarre le pont (idempotent) : publie l'identité locale + le rayon et
  /// maintient le battement de cœur tant que l'isolate principal vit.
  static void start({
    String? selfSenderId,
    double radiusKm = 30.0,
    Duration heartbeatInterval = const Duration(seconds: 15),
  }) {
    if (!_isSupported) return;
    unawaited(_store.writeDouble(SurveillanceKeys.radiusKm, radiusKm));
    if (selfSenderId != null && selfSenderId.isNotEmpty) {
      unawaited(
          _store.writeString(SurveillanceKeys.selfSenderId, selfSenderId));
    }
    unawaited(heartbeat());
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      unawaited(heartbeat());
    });
  }

  /// Signale que l'isolate principal est vivant (app ouverte ou en
  /// arrière-plan, processus non tué) : la surveillance d'arrière-plan
  /// laisse alors l'application notifier elle-même.
  static Future<void> heartbeat() async {
    if (!_isSupported) return;
    await _store.writeInt(
      SurveillanceKeys.mainIsolateAliveAt,
      DateTime.now().toUtc().millisecondsSinceEpoch,
    );
  }

  /// Arrête le battement de cœur (app détachée / service arrêté).
  static void stop() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  /// Publie la dernière position connue (throttlé : ~20 s ou 25 m) et le
  /// rayon de surveillance pour que l'isolate du service sache où chercher
  /// les signalements.
  static Future<void> updatePosition(
    double lat,
    double lng, {
    double? radiusMeters,
  }) async {
    if (!_isSupported) return;
    final now = DateTime.now();
    final lastAt = _lastPositionSavedAt;
    if (lastAt != null &&
        now.difference(lastAt) < const Duration(seconds: 20)) {
      if (_lastLat != null &&
          _lastLng != null &&
          BackgroundSurveillance.haversineMeters(
                  _lastLat!, _lastLng!, lat, lng) <
              25) {
        return;
      }
    }
    _lastLat = lat;
    _lastLng = lng;
    _lastPositionSavedAt = now;
    await _store.writeDouble(SurveillanceKeys.lat, lat);
    await _store.writeDouble(SurveillanceKeys.lng, lng);
    if (radiusMeters != null && radiusMeters > 0) {
      await _store.writeDouble(
        SurveillanceKeys.radiusKm,
        radiusMeters / 1000.0,
      );
    }
  }

  /// Efface l'état partagé (désactivation / désinstallation du service).
  static Future<void> reset() async {
    if (!_isSupported) return;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _lastLat = null;
    _lastLng = null;
    _lastPositionSavedAt = null;
    try {
      await FlutterForegroundTask.removeData(key: SurveillanceKeys.lat);
      await FlutterForegroundTask.removeData(key: SurveillanceKeys.lng);
      await FlutterForegroundTask.removeData(key: SurveillanceKeys.radiusKm);
      await FlutterForegroundTask.removeData(
          key: SurveillanceKeys.selfSenderId);
      await FlutterForegroundTask.removeData(
          key: SurveillanceKeys.seenAlertIds);
      await FlutterForegroundTask.removeData(
          key: SurveillanceKeys.seenMessageIds);
      await FlutterForegroundTask.removeData(
          key: SurveillanceKeys.mainIsolateAliveAt);
    } catch (e) {
      debugIgnored('background_surveillance', e);
    }
  }

  static const SurveillanceStore _store = _FgTaskSurveillanceStore();
}
