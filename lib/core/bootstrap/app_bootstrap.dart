// lib/core/bootstrap/app_bootstrap.dart
//
// Point de synchronisation du démarrage à froid :
//
//   - `main()` appelle `runApp()` le plus tôt possible (premier frame = splash),
//     puis lance le bootstrap lourd en arrière-plan (stores, keystore, réseau,
//     services) ;
//   - le SplashScreen attend [AppBootstrap.ready] avant de poursuivre sa propre
//     séquence (permissions, version, cache, GPS, tuiles, moteur de routage),
//     afin de ne dépendre d'aucun état non initialisé (stores, services…).

import 'dart:async';

/// Synchronisation entre `main()` et le [SplashScreen].
class AppBootstrap {
  AppBootstrap._();

  static final Completer<void> _completer = Completer<void>();

  /// Future complété quand le bootstrap (stores + réseau + services) est
  /// terminé — en succès comme en erreur (voir `_bootstrapApp` dans main).
  static Future<void> get ready => _completer.future;

  /// Vrai une fois le bootstrap terminé.
  static bool get isReady => _completer.isCompleted;

  /// Marque le bootstrap comme terminé (appelé par `main()`).
  static void complete() {
    if (!_completer.isCompleted) _completer.complete();
  }
}
