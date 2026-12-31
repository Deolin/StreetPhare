// lib/services/greeting_service.dart
//
// Message de bienvenue aléatoire affiché au démarrage de l'application, en
// même temps que le son de démarrage (`SoundService.playMapStartOnce`).
//
// Principe :
//   * l'historique d'utilisation est conservé dans SharedPreferences
//     (nombre de lancements, date du dernier lancement, série de jours
//     consécutifs, dernier message affiché) ;
//   * l'humeur du message est déduite de cet historique (`resolveMood`) :
//       - `firstMeeting`  : tout premier lancement → « ravi de te rencontrer » ;
//       - `quickReturn`   : retour dans les 4 h → « je te manquais déjà ? » ;
//       - `regular`       : série ≥ 3 jours → « toujours un plaisir de te revoir » ;
//       - `warm`          : retour habituel (< 3 jours) ;
//       - `missed`        : absence de 3 à 6 jours → « tu m'avais manqué » ;
//       - `longAbsence`   : absence ≥ 7 jours → « je me sentais perdu sans toi » ;
//   * les textes viennent des ARB (`greeting*`, 4 langues) : chaque humeur
//     contient plusieurs variantes séparées par « | » (flutter gen-l10n ne
//     gère pas les listes) ;
//   * un message au hasard est tiré dans la liste, sans répéter le précédent
//     quand la liste le permet ;
//   * dégradation silencieuse : une erreur de stockage ne doit jamais
//     empêcher l'affichage de la carte (retour `null`).

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/i18n/app_locale.dart';
import '../l10n/app_localizations.dart';

/// Humeur du message de bienvenue, déduite de l'historique d'utilisation.
enum GreetingMood {
  /// Tout premier lancement de l'application.
  firstMeeting,

  /// Retour dans les 4 heures (même session ou relance rapide).
  quickReturn,

  /// Habitude installée : au moins 3 jours consécutifs d'ouverture.
  regular,

  /// Retour habituel (moins de 3 jours, série en cours < 3 jours).
  warm,

  /// Absence de 3 à 6 jours.
  missed,

  /// Absence de 7 jours ou plus.
  longAbsence,
}

/// Message de bienvenue prêt à afficher (humeur + texte traduit).
@immutable
class Greeting {
  const Greeting({required this.mood, required this.message});

  /// Humeur qui a présidé au choix du message.
  final GreetingMood mood;

  /// Texte à afficher (traduit dans la langue de l'application).
  final String message;

  @override
  String toString() => 'Greeting($mood, "$message")';
}

/// Service singleton du message de bienvenue de démarrage.
class GreetingService {
  GreetingService._({DateTime Function()? clock, math.Random? random})
      : _clock = clock ?? DateTime.now,
        _random = random ?? math.Random();

  /// Construction dédiée aux tests : horloge et générateur aléatoire injectés
  /// (déterminisme) — le stockage reste `SharedPreferences` (mocké en test).
  @visibleForTesting
  factory GreetingService.forTesting({
    DateTime Function()? clock,
    math.Random? random,
  }) =>
      GreetingService._(clock: clock, random: random);

  /// Instance globale utilisée par l'application.
  static final GreetingService instance = GreetingService._();

  // ── Clés SharedPreferences ────────────────────────────────────────────────
  static const String _kLaunchCountKey = 'streetphare_greeting_launch_count';
  static const String _kLastLaunchKey = 'streetphare_greeting_last_launch_at';
  static const String _kStreakKey = 'streetphare_greeting_streak_days';
  static const String _kLastMessageKey = 'streetphare_greeting_last_message';

  // ── Seuils de l'adaptation (constantes nommées : lisibles et testables) ───
  /// En deçà, on considère que l'utilisateur vient « juste de partir ».
  static const Duration quickReturnWindow = Duration(hours: 4);

  /// Absence à partir de laquelle le message exprime le manque.
  static const Duration missedFrom = Duration(days: 3);

  /// Absence à partir de laquelle le message est franchement triste.
  static const Duration longAbsenceFrom = Duration(days: 7);

  /// Nombre de jours consécutifs à partir duquel on est un habitué.
  static const int regularStreakDays = 3;

  final DateTime Function() _clock;
  final math.Random _random;
  SharedPreferences? _prefs;

  /// Vrai dès que le message de bienvenue a été servi pour ce lancement.
  bool _shownThisLaunch = false;

  /// Charge les préférences (appelé au démarrage par `main.dart`).
  Future<void> load() async {
    await _prefsInstance();
  }

  Future<SharedPreferences> _prefsInstance() async =>
      _prefs ??= await SharedPreferences.getInstance();

  // --------------------------------------------------------------------------
  // API publique
  // --------------------------------------------------------------------------

  /// Retourne le message de bienvenue du lancement courant et met à jour
  /// l'historique d'utilisation (nombre de lancements, date, série de jours,
  /// dernier message).
  ///
  /// Un seul message par lancement de l'application (même garde-fou que
  /// `SoundService.playMapStartOnce`) : un second appel retourne `null` sans
  /// toucher au compteur de lancements.
  ///
  /// Retourne `null` si le stockage est indisponible : ce message est
  /// décoratif, il ne doit jamais empêcher l'affichage de la carte.
  Future<Greeting?> nextGreeting() async {
    if (_shownThisLaunch) return null;
    _shownThisLaunch = true;
    try {
      final prefs = await _prefsInstance();
      final now = _clock();

      final launchCount = prefs.getInt(_kLaunchCountKey) ?? 0;
      final lastLaunchAt =
          DateTime.tryParse(prefs.getString(_kLastLaunchKey) ?? '');
      final lastMessage = prefs.getString(_kLastMessageKey);

      // La série est calculée AVANT l'humeur : le 3e jour consécutif compte
      // déjà comme une habitude (l'utilisateur ouvre l'app pour la 3e fois
      // d'affilée → message « habitué », pas « retour habituel »).
      final streakDays = nextStreak(
        lastLaunchAt: lastLaunchAt,
        currentStreak: prefs.getInt(_kStreakKey) ?? 0,
        now: now,
      );

      final mood = resolveMood(
        launchCount: launchCount,
        lastLaunchAt: lastLaunchAt,
        streakDays: streakDays,
        now: now,
      );

      final pool = poolFor(
        mood,
        lookupAppLocalizations(AppLocale.instance.value.locale),
      );
      final message = pickMessage(
        pool: pool,
        lastMessage: lastMessage,
        random: _random,
      );
      if (message.isEmpty) return null;

      await prefs.setInt(_kLaunchCountKey, launchCount + 1);
      await prefs.setString(_kLastLaunchKey, now.toIso8601String());
      await prefs.setInt(_kStreakKey, streakDays);
      await prefs.setString(_kLastMessageKey, message);

      return Greeting(mood: mood, message: message);
    } catch (e) {
      // Jamais bloquant : le message de bienvenue est purement décoratif.
      if (kDebugMode) {
        debugPrint('[GreetingService] échec du message de bienvenue : $e');
      }
      return null;
    }
  }

  // --------------------------------------------------------------------------
  // Décisions pures (testables sans stockage)
  // --------------------------------------------------------------------------

  /// Humeur du message de bienvenue pour un lancement à [now].
  ///
  /// - premier lancement ([launchCount] nul ou date inconnue) → [GreetingMood.firstMeeting] ;
  /// - moins de [quickReturnWindow] → [GreetingMood.quickReturn] ;
  /// - absence ≥ [longAbsenceFrom] → [GreetingMood.longAbsence] ;
  /// - absence ≥ [missedFrom] → [GreetingMood.missed] ;
  /// - série ≥ [regularStreakDays] → [GreetingMood.regular] ;
  /// - sinon → [GreetingMood.warm].
  ///
  /// Une horloge qui recule (`now` avant `lastLaunchAt`) est traitée comme un
  /// retour rapide : jamais d'erreur, jamais de message incohérent.
  static GreetingMood resolveMood({
    required int launchCount,
    required DateTime? lastLaunchAt,
    required int streakDays,
    required DateTime now,
  }) {
    if (launchCount <= 0 || lastLaunchAt == null) {
      return GreetingMood.firstMeeting;
    }

    final elapsed = now.difference(lastLaunchAt);
    if (elapsed.isNegative || elapsed < quickReturnWindow) {
      return GreetingMood.quickReturn;
    }
    if (elapsed >= longAbsenceFrom) return GreetingMood.longAbsence;
    if (elapsed >= missedFrom) return GreetingMood.missed;
    if (streakDays >= regularStreakDays) return GreetingMood.regular;
    return GreetingMood.warm;
  }

  /// Nouvelle série de jours consécutifs après un lancement à [now].
  ///
  /// Même jour → série inchangée ; lendemain → série + 1 ; au-delà → la série
  /// repart à 1. [lastLaunchAt] `null` (premier lancement) → 1.
  static int nextStreak({
    required DateTime? lastLaunchAt,
    required int currentStreak,
    required DateTime now,
  }) {
    if (lastLaunchAt == null) return 1;

    final lastDay = DateTime(
      lastLaunchAt.year,
      lastLaunchAt.month,
      lastLaunchAt.day,
    );
    final today = DateTime(now.year, now.month, now.day);
    final dayGap = today.difference(lastDay).inDays;

    if (dayGap <= 0) return math.max(1, currentStreak);
    if (dayGap == 1) return currentStreak + 1;
    return 1;
  }

  /// Découpe la liste de messages d'une humeur (« msg1|msg2|msg3 »).
  ///
  /// `flutter gen-l10n` ne gère pas les listes : les variantes sont stockées
  /// dans une seule chaîne ARB, séparées par « | ».
  static List<String> parsePool(String raw) => raw
      .split('|')
      .map((message) => message.trim())
      .where((message) => message.isNotEmpty)
      .toList(growable: false);

  /// Tire un message au hasard dans [pool], sans répéter [lastMessage] quand
  /// la liste contient au moins une autre variante.
  static String pickMessage({
    required List<String> pool,
    required String? lastMessage,
    required math.Random random,
  }) {
    if (pool.isEmpty) return '';
    if (pool.length == 1) return pool.first;

    final candidates =
        pool.where((message) => message != lastMessage).toList(growable: false);
    final source = candidates.isEmpty ? pool : candidates;
    return source[random.nextInt(source.length)];
  }

  /// Variantes traduites d'une humeur (lu dans les ARB).
  static List<String> poolFor(GreetingMood mood, AppLocalizations l10n) {
    final raw = switch (mood) {
      GreetingMood.firstMeeting => l10n.greetingFirstMeeting,
      GreetingMood.quickReturn => l10n.greetingQuickReturn,
      GreetingMood.regular => l10n.greetingRegular,
      GreetingMood.warm => l10n.greetingWarm,
      GreetingMood.missed => l10n.greetingMissed,
      GreetingMood.longAbsence => l10n.greetingLongAbsence,
    };
    return parsePool(raw);
  }

  /// Efface l'historique d'utilisation (développement uniquement) — permet de
  /// revoir le message de « première rencontre » sans réinstaller l'app.
  @visibleForTesting
  Future<void> resetForTesting() async {
    if (!kDebugMode) return;
    _shownThisLaunch = false;
    final prefs = await _prefsInstance();
    await prefs.remove(_kLaunchCountKey);
    await prefs.remove(_kLastLaunchKey);
    await prefs.remove(_kStreakKey);
    await prefs.remove(_kLastMessageKey);
    debugPrint('[GreetingService] historique de bienvenue réinitialisé.');
  }
}
