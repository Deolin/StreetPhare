// lib/services/notification_dedup_store.dart
//
// Mémoire persistante des identifiants déjà notifiés (signalements + messages)
// par l'isolate principal.
//
// Contexte : le serveur rejoue, à chaque reconnexion / redémarrage de
// l'application, le backlog store-and-forward (`welcome`) des dernières 24 h
// (signalements `new_alert` / `report_validated`, messages `hive_p2p_message`).
// Sans mémoire persistante, un signalement ou un message déjà reçu avant le
// redémarrage était considéré comme « nouveau » par l'isolate principal et
// déclenchait une notification comme s'il venait d'arriver.
//
// Le stockage utilisé est celui du service avant-plan (persistant, partagé avec
// l'isolate de surveillance) : l'isolate d'arrière-plan fusionne ces
// identifiants dans ses propres caches « déjà vus ».

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import '../debug/debug_log.dart';

/// Clés de stockage partagé des identifiants déjà notifiés (isolate principal).
class NotificationDedupKeys {
  NotificationDedupKeys._();

  /// Identifiants de signalements déjà notifiés par l'isolate principal.
  static const String alerts = 'sp_main_notified_alerts';

  /// Identifiants de messages déjà notifiés par l'isolate principal.
  static const String messages = 'sp_main_notified_messages';
}

/// Mémoire persistante (FIFO bornée) des identifiants déjà notifiés.
class NotificationDedupStore {
  NotificationDedupStore._();
  static final NotificationDedupStore instance = NotificationDedupStore._();

  /// Taille maximale de chaque historique (les plus anciens sont oubliés).
  static const int maxIds = 200;

  static bool get _supported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  final List<String> _alertIds = <String>[];
  final List<String> _messageIds = <String>[];
  bool _loaded = false;

  /// Vrai une fois [load] terminé.
  bool get isLoaded => _loaded;

  /// Charge les historiques depuis le stockage persistant (idempotent).
  Future<void> load() async {
    if (_loaded) return;
    _alertIds
      ..clear()
      ..addAll(await _read(NotificationDedupKeys.alerts));
    _messageIds
      ..clear()
      ..addAll(await _read(NotificationDedupKeys.messages));
    _loaded = true;
  }

  /// Vrai si ce signalement a déjà été notifié (session courante ou passée).
  bool isAlertSeen(String id) => _alertIds.contains(id);

  /// Vrai si ce message a déjà été notifié (session courante ou passée).
  bool isMessageSeen(String id) => _messageIds.contains(id);

  /// Marque un signalement comme notifié.
  ///
  /// Retourne `true` s'il est NOUVEAU (à notifier), `false` s'il avait déjà
  /// été notifié (notification à ignorer).
  bool markAlertSeen(String id) =>
      _mark(_alertIds, NotificationDedupKeys.alerts, id);

  /// Marque un message comme notifié (même contrat que [markAlertSeen]).
  bool markMessageSeen(String id) =>
      _mark(_messageIds, NotificationDedupKeys.messages, id);

  bool _mark(List<String> ids, String key, String id) {
    if (id.isEmpty) return false;
    if (ids.contains(id)) return false;
    ids.add(id);
    while (ids.length > maxIds) {
      ids.removeAt(0);
    }
    if (_supported) {
      unawaited(_write(key, List<String>.from(ids)));
    }
    return true;
  }

  Future<List<String>> _read(String key) async {
    if (!_supported) return const [];
    try {
      final raw = await FlutterForegroundTask.getData<String>(key: key);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.map((e) => e.toString()).toList();
    } catch (_) {
      // Plugin indisponible (tests, plateforme non supportée) : on continue
      // avec une mémoire de session uniquement.
    }
    return const [];
  }

  Future<void> _write(String key, List<String> ids) async {
    try {
      await FlutterForegroundTask.saveData(key: key, value: jsonEncode(ids));
    } catch (e) {
      debugIgnored('notification_dedup_store', e);
    }
  }

  /// Remise à zéro (tests uniquement).
  @visibleForTesting
  void resetForTest() {
    _alertIds.clear();
    _messageIds.clear();
    _loaded = false;
  }
}
