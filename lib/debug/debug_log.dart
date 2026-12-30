// lib/debug/debug_log.dart
//
// Journalisation des échecs « ignorés » (best-effort).
//
// Politique (audit §3.3) : aucun `catch` ne doit être totalement silencieux.
// Pour un échec non bloquant (nettoyage de cache, canal natif indisponible,
// parsing tolérant…), on appelle `debugIgnored(tag, e)` : le message part
// uniquement en debug (`kDebugMode`) — rien n'est écrit en release, aucune
// dépendance à l'UI, et le `if (kDebugMode)` reste centralisé ici (pas de
// `if` sans accolades dans les fichiers appelants).

import 'package:flutter/foundation.dart';

/// Journalise une exception ignorée en debug uniquement.
///
/// [tag] : contexte court (nom du service ou de l'écran).
/// [error] : l'exception capturée (`catch (e)`).
void debugIgnored(String tag, Object error) {
  if (kDebugMode) {
    debugPrint('[$tag] exception ignorée : $error');
  }
}
