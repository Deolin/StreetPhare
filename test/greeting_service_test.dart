// test/greeting_service_test.dart
//
// Message de bienvenue de démarrage :
//   - choix de l'humeur selon l'historique d'utilisation (première visite,
//     retour rapide, habitude, absence courte ou longue) ;
//   - série de jours consécutifs ;
//   - variantes traduites (séparateur « | ») et tirage sans répétition ;
//   - persistance SharedPreferences (compteur, date, série, dernier message).

import 'dart:math' as math;

import 'package:flutter_streetphare/core/i18n/app_locale.dart';
import 'package:flutter_streetphare/l10n/app_localizations.dart';
import 'package:flutter_streetphare/services/greeting_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Clés de stockage écrites par [GreetingService] (miroir du service).
const String _kLaunchCount = 'streetphare_greeting_launch_count';
const String _kLastLaunch = 'streetphare_greeting_last_launch_at';
const String _kStreak = 'streetphare_greeting_streak_days';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppLocale.instance.value = AppLanguage.fr;
  });

  group('resolveMood', () {
    final now = DateTime(2026, 3, 15, 10);

    test('premier lancement → firstMeeting', () {
      expect(
        GreetingService.resolveMood(
          launchCount: 0,
          lastLaunchAt: null,
          streakDays: 0,
          now: now,
        ),
        GreetingMood.firstMeeting,
      );
      // État incohérent (compteur à 0 mais date connue) → première rencontre.
      expect(
        GreetingService.resolveMood(
          launchCount: 0,
          lastLaunchAt: now.subtract(const Duration(days: 1)),
          streakDays: 2,
          now: now,
        ),
        GreetingMood.firstMeeting,
      );
    });

    test('moins de 4 h → quickReturn', () {
      expect(
        GreetingService.resolveMood(
          launchCount: 3,
          lastLaunchAt: now.subtract(const Duration(hours: 2)),
          streakDays: 1,
          now: now,
        ),
        GreetingMood.quickReturn,
      );
    });

    test('horloge qui recule → quickReturn (jamais d\'erreur)', () {
      expect(
        GreetingService.resolveMood(
          launchCount: 3,
          lastLaunchAt: now.add(const Duration(hours: 5)),
          streakDays: 1,
          now: now,
        ),
        GreetingMood.quickReturn,
      );
    });

    test('3 jours d\'absence → missed', () {
      expect(
        GreetingService.resolveMood(
          launchCount: 12,
          lastLaunchAt: now.subtract(const Duration(days: 3)),
          streakDays: 5,
          now: now,
        ),
        GreetingMood.missed,
      );
    });

    test('7 jours d\'absence → longAbsence', () {
      expect(
        GreetingService.resolveMood(
          launchCount: 12,
          lastLaunchAt: now.subtract(const Duration(days: 7)),
          streakDays: 5,
          now: now,
        ),
        GreetingMood.longAbsence,
      );
    });

    test('série ≥ 3 jours (moins de 3 jours d\'absence) → regular', () {
      expect(
        GreetingService.resolveMood(
          launchCount: 12,
          lastLaunchAt: now.subtract(const Duration(hours: 20)),
          streakDays: 3,
          now: now,
        ),
        GreetingMood.regular,
      );
    });

    test('sinon → warm', () {
      expect(
        GreetingService.resolveMood(
          launchCount: 2,
          lastLaunchAt: now.subtract(const Duration(hours: 20)),
          streakDays: 2,
          now: now,
        ),
        GreetingMood.warm,
      );
    });
  });

  group('nextStreak', () {
    test('premier lancement → 1', () {
      expect(
        GreetingService.nextStreak(
          lastLaunchAt: null,
          currentStreak: 0,
          now: DateTime(2026, 3, 15, 9),
        ),
        1,
      );
    });

    test('même jour → série inchangée', () {
      expect(
        GreetingService.nextStreak(
          lastLaunchAt: DateTime(2026, 3, 15, 8),
          currentStreak: 4,
          now: DateTime(2026, 3, 15, 22),
        ),
        4,
      );
    });

    test('lendemain → série + 1', () {
      expect(
        GreetingService.nextStreak(
          lastLaunchAt: DateTime(2026, 3, 14, 23),
          currentStreak: 4,
          now: DateTime(2026, 3, 15, 1),
        ),
        5,
      );
    });

    test('jour manqué → la série repart à 1', () {
      expect(
        GreetingService.nextStreak(
          lastLaunchAt: DateTime(2026, 3, 10, 12),
          currentStreak: 9,
          now: DateTime(2026, 3, 15, 12),
        ),
        1,
      );
    });
  });

  group('variantes', () {
    test('parsePool découpe sur « | » et ignore les entrées vides', () {
      expect(
        GreetingService.parsePool('un | deux|  |trois '),
        ['un', 'deux', 'trois'],
      );
      expect(GreetingService.parsePool(''), isEmpty);
    });

    test('pickMessage ne répète jamais le message précédent', () {
      const pool = ['a', 'b', 'c'];
      for (var seed = 0; seed < 50; seed++) {
        final message = GreetingService.pickMessage(
          pool: pool,
          lastMessage: 'b',
          random: math.Random(seed),
        );
        expect(message, isNot('b'));
        expect(pool, contains(message));
      }
    });

    test('pickMessage gère la variante unique et la liste vide', () {
      expect(
        GreetingService.pickMessage(
          pool: const ['seul'],
          lastMessage: 'seul',
          random: math.Random(1),
        ),
        'seul',
      );
      expect(
        GreetingService.pickMessage(
          pool: const [],
          lastMessage: null,
          random: math.Random(1),
        ),
        '',
      );
    });

    test('les 6 humeurs ont au moins 2 variantes dans les 4 langues', () {
      for (final code in const ['fr', 'en', 'nl', 'de']) {
        final l10n = lookupAppLocalizations(Locale(code));
        for (final mood in GreetingMood.values) {
          final pool = GreetingService.poolFor(mood, l10n);
          expect(pool.length, greaterThanOrEqualTo(2), reason: '$mood [$code]');
          for (final message in pool) {
            expect(message.trim(), isNotEmpty, reason: '$mood [$code]');
          }
        }
      }
    });
  });

  group('nextGreeting — persistance', () {
    late DateTime now;
    GreetingService service() =>
        GreetingService.forTesting(clock: () => now, random: math.Random(7));

    setUp(() {
      now = DateTime(2026, 3, 15, 10);
    });

    test('1er lancement → firstMeeting, 2e lancement rapproché → quickReturn',
        () async {
      // `service()` crée une nouvelle instance = un nouveau lancement de l'app
      // (la garde « un seul message par lancement » est portée par l'instance).
      final first = await service().nextGreeting();
      expect(first, isNotNull);
      expect(first!.mood, GreetingMood.firstMeeting);
      expect(first.message.trim(), isNotEmpty);

      now = now.add(const Duration(minutes: 10));
      final second = await service().nextGreeting();
      expect(second!.mood, GreetingMood.quickReturn);
      expect(second.message, isNot(first.message), reason: 'pas de répétition');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(_kLaunchCount), 2);
      expect(prefs.getString(_kLastLaunch), now.toIso8601String());
      expect(prefs.getInt(_kStreak), 1, reason: 'même jour → série inchangée');
    });

    test('un seul message par lancement : le 2e appel est ignoré', () async {
      final s = service();
      expect(await s.nextGreeting(), isNotNull);
      expect(await s.nextGreeting(), isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(_kLaunchCount), 1, reason: 'compteur inchangé');
    });

    test('8 jours d\'absence → longAbsence et série remise à 1', () async {
      SharedPreferences.setMockInitialValues({
        _kLaunchCount: 20,
        _kLastLaunch: now.subtract(const Duration(days: 8)).toIso8601String(),
        _kStreak: 6,
      });

      final greeting = await service().nextGreeting();
      expect(greeting!.mood, GreetingMood.longAbsence);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(_kLaunchCount), 21);
      expect(prefs.getInt(_kStreak), 1);
    });

    test('3e jour consécutif → humeur « habitué » (regular)', () async {
      SharedPreferences.setMockInitialValues({
        _kLaunchCount: 3,
        _kLastLaunch: now.subtract(const Duration(hours: 20)).toIso8601String(),
        _kStreak: 2,
      });

      final greeting = await service().nextGreeting();
      expect(greeting!.mood, GreetingMood.regular);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(_kStreak), 3);
    });

    test('le message est choisi dans la langue courante', () async {
      AppLocale.instance.value = AppLanguage.en;
      final greeting = await service().nextGreeting();
      final en = lookupAppLocalizations(const Locale('en'));
      expect(
        GreetingService.parsePool(en.greetingFirstMeeting),
        contains(greeting!.message),
      );
    });
  });
}
