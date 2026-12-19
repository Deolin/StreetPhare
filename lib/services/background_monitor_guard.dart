// lib/services/background_monitor_guard.dart
//
// Garde-fou « surveillance en arrière-plan ».
//
// Le service de surveillance continue (StreetPhareForegroundTask) n'est actif
// que si l'utilisateur l'a activé (Réglages → Service arrière-plan). Sans lui,
// quitter l'application ou changer d'app arrête la surveillance : plus aucune
// alerte n'est reçue tant que StreetPhare n'est pas rouvert.
//
// Ce service écoute le cycle de vie de l'application et, lorsque le service
// de surveillance n'est PAS actif :
//   * à la mise en arrière-plan (hidden / paused) : poste une notification
//     d'alerte « ⚠️ Surveillance interrompue », visible en bannière même
//     depuis une autre application ou l'écran d'accueil ;
//   * au retour au premier plan (resumed) : retire cette notification et
//     affiche un message dans l'application rappelant comment activer la
//     surveillance en arrière-plan.
//
// Un seul avertissement est émis par sortie d'application (pas de doublon sur
// la séquence inactive → hidden → paused). Rien n'est fait si le service est
// actif, ni hors Android/iOS.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'notification_service.dart';
import 'streetphare_foreground_task.dart';

/// Clé globale du ScaffoldMessenger racine de l'application : permet aux
/// services d'afficher un message sans dépendre d'un BuildContext.
/// Passée à `MaterialApp.scaffoldMessengerKey` dans `main.dart`.
final GlobalKey<ScaffoldMessengerState> appScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// Surveille le cycle de vie de l'app pour prévenir l'utilisateur lorsque la
/// surveillance s'arrête faute de service arrière-plan actif.
class BackgroundMonitorGuard with WidgetsBindingObserver {
  BackgroundMonitorGuard._({
    Future<bool> Function()? isMonitoringRunning,
    Future<void> Function()? showWarning,
    Future<void> Function()? dismissWarning,
    void Function()? showInAppWarning,
  })  : _isMonitoringRunning =
            isMonitoringRunning ?? (() => StreetPhareForegroundTask.isRunning),
        _showWarning = showWarning ??
            (() => NotificationService.instance.showBackgroundStopWarning()),
        _dismissWarning = dismissWarning ??
            (() =>
                NotificationService.instance.dismissBackgroundStopWarning()),
        _showInAppWarning = showInAppWarning ?? _showDefaultInAppWarning;

  /// Instance de production (démarrée une fois depuis `main.dart`).
  static final BackgroundMonitorGuard instance = BackgroundMonitorGuard._();

  /// Fabrique pour les tests : injecte des dépendances factices.
  @visibleForTesting
  static BackgroundMonitorGuard createForTesting({
    required Future<bool> Function() isMonitoringRunning,
    required Future<void> Function() showWarning,
    required Future<void> Function() dismissWarning,
    required void Function() showInAppWarning,
  }) =>
      BackgroundMonitorGuard._(
        isMonitoringRunning: isMonitoringRunning,
        showWarning: showWarning,
        dismissWarning: dismissWarning,
        showInAppWarning: showInAppWarning,
      );

  final Future<bool> Function() _isMonitoringRunning;
  final Future<void> Function() _showWarning;
  final Future<void> Function() _dismissWarning;
  final void Function() _showInAppWarning;

  bool _started = false;

  /// Vrai pendant une sortie d'application pour laquelle l'utilisateur a déjà
  /// été averti (évite les doublons inactive → hidden → paused).
  bool _warnedThisExit = false;

  /// Message affiché dans l'application au retour au premier plan.
  static const String kInAppWarningMessage =
      '⚠️ Surveillance interrompue pendant votre absence : activez le service '
      'arrière-plan (Réglages → Service arrière-plan) pour continuer à '
      'recevoir les alertes.';

  /// Le service avant-plan n'existe que sur Android/iOS.
  static bool get _isSupported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// Démarre l'écoute du cycle de vie (idempotent, mobile uniquement).
  void start() {
    if (_started || !_isSupported) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    // L'app démarre au premier plan : un éventuel avertissement laissé par un
    // précédent passage en arrière-plan (processus tué puis relancé) est
    // obsolète, on le retire.
    unawaited(_dismissWarning());
    if (kDebugMode) debugPrint('[BackgroundGuard] garde-fou actif');
  }

  /// Arrête l'écoute du cycle de vie.
  void stop() {
    if (!_started) return;
    _started = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_started) return;
    unawaited(handleLifecycleState(state));
  }

  /// Traite une transition de cycle de vie (exposé pour les tests).
  @visibleForTesting
  Future<void> handleLifecycleState(AppLifecycleState state) async {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        await _onLeftForeground();
        break;
      case AppLifecycleState.resumed:
        await _onReturnedToForeground();
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        // `inactive` seul (volet de notifications, dialogue système…) ne
        // signifie pas que l'app est quittée : on ne prévient pas.
        break;
    }
  }

  Future<void> _onLeftForeground() async {
    if (_warnedThisExit) return;
    bool running;
    try {
      running = await _isMonitoringRunning();
    } catch (e) {
      if (kDebugMode) debugPrint('[BackgroundGuard] isRunning: $e');
      return; // en cas de doute, ne pas alerter à tort
    }
    if (running) return; // surveillance continue active → rien à signaler
    _warnedThisExit = true;
    if (kDebugMode) {
      debugPrint('[BackgroundGuard] sortie sans surveillance arrière-plan '
          '→ avertissement utilisateur');
    }
    await _showWarning();
  }

  Future<void> _onReturnedToForeground() async {
    if (!_warnedThisExit) return;
    _warnedThisExit = false;
    await _dismissWarning();
    _showInAppWarning();
  }

  static void _showDefaultInAppWarning() {
    final messenger = appScaffoldMessengerKey.currentState;
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          backgroundColor: Color(0xFFB26A00),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 7),
          content: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.white),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  kInAppWarningMessage,
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      );
  }
}
