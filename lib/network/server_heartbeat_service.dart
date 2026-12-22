// lib/network/server_heartbeat_service.dart
//
// Service de surveillance de la connexion au serveur web.
//
// Effectue un GET /api/ping toutes les 45 secondes vers l'URL
// du serveur actif (Primary ou Backup, géré par le FailoverManager).
// Expose un ValueNotifier<bool> `isServerConnected` que l'UI peut
// écouter pour afficher l'indicateur vert/rouge.
//
// Optimisations batterie / réseau :
//   - intervalle 45 s (au lieu de 12 s) : ce service ne pilote qu'un
//     indicateur d'UI ; la détection de panne réelle (basculement
//     Primary → Backup) est assurée par le FailoverManager (5 s) ;
//   - `http.Client` partagé : la connexion TLS est réutilisée entre deux
//     pings (keep-alive) au lieu d'être rouverte à chaque requête ;
//   - garde anti-réentrance : un seul ping en vol à la fois ;
//   - pause automatique quand l'application est en arrière-plan
//     (personne ne voit l'indicateur), reprise + ping immédiat au retour.
//
// Usage :
//   ServerHeartbeatService.instance.start();
//   ValueListenableBuilder<bool>(
//     valueListenable: ServerHeartbeatService.instance.isServerConnected,
//     builder: (context, connected, _) => DotIndicator(connected: connected),
//   );

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import 'failover_manager.dart';

/// Service singleton de heartbeat serveur.
class ServerHeartbeatService with WidgetsBindingObserver {
  ServerHeartbeatService._({
    String Function()? serverAddress,
    http.Client? httpClient,
    Duration? interval,
  })  : _serverAddress = serverAddress ?? _defaultServerAddress,
        _httpClient = httpClient ?? http.Client(),
        _interval = interval ?? heartbeatInterval;

  /// Instance de production (démarrée une fois depuis `main.dart`).
  static final ServerHeartbeatService instance = ServerHeartbeatService._();

  /// Fabrique pour les tests : injecte un résolveur d'adresse serveur, un
  /// client HTTP factice et/ou un intervalle court, sans FailoverManager.
  @visibleForTesting
  static ServerHeartbeatService createForTesting({
    required String Function() serverAddress,
    http.Client? httpClient,
    Duration interval = heartbeatInterval,
  }) =>
      ServerHeartbeatService._(
        serverAddress: serverAddress,
        httpClient: httpClient,
        interval: interval,
      );

  /// Adresse du serveur actif (Primary ou Backup) fournie par le
  /// FailoverManager en production.
  static String _defaultServerAddress() =>
      FailoverManager.instance.currentAddress;

  final String Function() _serverAddress;

  /// Notifier exposant l'état de connexion au serveur.
  final ValueNotifier<bool> isServerConnected = ValueNotifier<bool>(false);

  /// Client HTTP partagé (réutilise la connexion TLS / keep-alive entre
  /// deux pings ; `http.get` top-level en ouvrait une nouvelle à chaque fois).
  final http.Client _httpClient;

  /// Intervalle entre deux pings (`heartbeatInterval` en production).
  final Duration _interval;

  /// URL du dernier serveur ayant répondu (pour info/tooltip).
  String? _lastResponsiveServer;

  Timer? _heartbeatTimer;
  bool _started = false;

  /// Vrai pendant qu'un ping est en vol : empêche d'empiler les requêtes
  /// (reprise d'application + tick du timer peuvent coïncider).
  bool _pingInFlight = false;

  /// Vrai quand le heartbeat est suspendu parce que l'application est en
  /// arrière-plan (aucun affichage → inutile de sonder le serveur).
  bool _pausedByLifecycle = false;

  /// Intervalle entre deux pings (45 secondes).
  static const Duration heartbeatInterval = Duration(seconds: 45);

  /// Timeout HTTP pour le ping.
  static const Duration pingTimeout = Duration(seconds: 5);

  /// Démarre le heartbeat périodique. Idempotent.
  void start() {
    if (_started) return;
    _started = true;
    // Suit le cycle de vie pour suspendre les pings en arrière-plan.
    WidgetsBinding.instance.addObserver(this);
    _startTimer();
  }

  /// (Re)démarre le timer périodique + un ping immédiat (pour ne pas attendre
  /// le premier intervalle avant d'afficher un état frais).
  void _startTimer() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(_interval, (_) {
      _pingServer();
    });
    _pingServer();
  }

  /// Arrête le heartbeat.
  void stop() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _started = false;
    _pausedByLifecycle = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      handleLifecycleState(state);

  /// Applique un changement d'état du cycle de vie de l'application
  /// (méthode publique pour les tests, cf. `BackgroundMonitorGuard`).
  ///
  /// Suspend le heartbeat en arrière-plan, le reprend au retour au premier
  /// plan avec un ping immédiat (l'indicateur redevient juste tout de suite).
  ///
  /// `inactive` (volet de notifications, dialogue système, perte de focus)
  /// n'est volontairement pas traité : c'est une transition transitoire qui
  /// provoquerait des allers-retours de ping intempestifs.
  void handleLifecycleState(AppLifecycleState state) {
    if (!_started) return;
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        if (_pausedByLifecycle) return;
        _pausedByLifecycle = true;
        _heartbeatTimer?.cancel();
        _heartbeatTimer = null;
      case AppLifecycleState.resumed:
        if (!_pausedByLifecycle) return;
        _pausedByLifecycle = false;
        _startTimer();
      case AppLifecycleState.inactive:
        break;
    }
  }

  /// Effectue un ping HTTP vers /api/ping sur le serveur actif.
  Future<void> _pingServer() async {
    // Un seul ping en vol à la fois (reprise d'app + tick du timer peuvent
    // coïncider) : les appels concurrents sont ignorés.
    if (_pingInFlight) return;
    _pingInFlight = true;
    try {
      // Utilise l'adresse courante du FailoverManager (primary ou backup).
      final serverUrl = _serverAddress();
      if (serverUrl.isEmpty) {
        _updateState(false);
        return;
      }

      final url = Uri.parse('$serverUrl/api/ping');
      // Client partagé : réutilise la connexion TLS (keep-alive) entre pings.
      final response = await _httpClient.get(url).timeout(pingTimeout);

      if (response.statusCode == 200) {
        // 200 = serveur joignable. Le champ `role` n'est qu'informatif
        // (tooltip) : un corps non JSON ne doit pas faire basculer
        // l'indicateur en « déconnecté ».
        var role = '?';
        try {
          final body = jsonDecode(response.body);
          if (body is Map && body['role'] != null) role = '${body['role']}';
        } catch (_) {
          // Corps illisible : on reste connecté, sans détail de rôle.
        }
        _lastResponsiveServer = '$role @ $serverUrl';
        _updateState(true);
      } else {
        _updateState(false);
      }
    } catch (_) {
      _updateState(false);
    } finally {
      _pingInFlight = false;
    }
  }

  void _updateState(bool connected) {
    if (isServerConnected.value != connected) {
      isServerConnected.value = connected;
      if (kDebugMode) {
        debugPrint(
          '[Heartbeat] ${connected ? "🟢 Connecté" : "🔴 Déconnecté"}'
          '${connected && _lastResponsiveServer != null ? " → $_lastResponsiveServer" : ""}',
        );
      }
    }
  }

  /// Retourne un message descriptif pour le tooltip.
  String get statusMessage {
    if (isServerConnected.value && _lastResponsiveServer != null) {
      return 'Connecté au serveur $_lastResponsiveServer';
    }
    return 'Mode local : Serveur injoignable';
  }

  /// Libère les ressources.
  void dispose() {
    stop();
    _httpClient.close();
    isServerConnected.dispose();
  }
}
