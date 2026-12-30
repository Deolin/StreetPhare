// test/whats_new_service_test.dart
//
// Panneau « Nouveautés » : journal traduit dans les 4 langues, décision
// d'affichage (première installation / version inchangée / mise à jour) et
// garantie « une seule fois » (version mémorisée avant l'affichage).

import 'package:flutter_streetphare/core/changelog/app_changelog.dart';
import 'package:flutter_streetphare/core/i18n/app_locale.dart';
import 'package:flutter_streetphare/l10n/app_localizations.dart';
import 'package:flutter_streetphare/services/whats_new_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AppChangelog', () {
    test('chaque entrée est traduite dans les 4 langues (fr, en, nl, de)', () {
      expect(AppChangelog.entries, isNotEmpty);
      for (final entry in AppChangelog.entries) {
        for (final code in <String>['fr', 'en', 'nl', 'de']) {
          final items = entry.highlights[code];
          expect(items, isNotNull, reason: '${entry.version} : langue $code');
          expect(items, isNotEmpty, reason: '${entry.version} : langue $code');
          for (final item in items!) {
            expect(item.trim(), isNotEmpty,
                reason: '${entry.version} : puce vide ($code)');
          }
        }
      }
    });

    test('forVersion ignore le préfixe v, la casse et le numéro de build', () {
      final direct = AppChangelog.forVersion('0.6.1-alpha');
      expect(direct, isNotNull);
      expect(AppChangelog.forVersion('v0.6.1-alpha'), same(direct));
      expect(AppChangelog.forVersion('V0.6.1-Alpha'), same(direct));
      expect(AppChangelog.forVersion('0.6.1-alpha+7'), same(direct));
      expect(AppChangelog.forVersion(' 0.6.1-ALPHA '), same(direct));
    });

    test('forVersion retourne null pour une version sans journal', () {
      expect(AppChangelog.forVersion('0.5.0-alpha'), isNull);
      expect(AppChangelog.forVersion(''), isNull);
    });

    test('highlightsFor retombe sur le français si la langue manque', () {
      const entry = ChangelogEntry(
        version: '9.9.9',
        highlights: {
          'fr': ['bonjour']
        },
      );
      expect(entry.highlightsFor(AppLanguage.de), ['bonjour']);
    });
  });

  group('WhatsNewService.resolve (décision)', () {
    test('première installation : rien à afficher', () {
      expect(
        WhatsNewService.resolve(
            currentVersion: '0.6.1-alpha', seenVersion: null),
        isNull,
      );
    });

    test('version inchangée : rien à afficher', () {
      expect(
        WhatsNewService.resolve(
            currentVersion: '0.6.1-alpha', seenVersion: '0.6.1-alpha'),
        isNull,
      );
    });

    test('mise à jour vers une version documentée : entrée retournée', () {
      final entry = WhatsNewService.resolve(
        currentVersion: '0.6.1-alpha',
        seenVersion: '0.6.0-alpha',
      );
      expect(entry, isNotNull);
      expect(entry!.version, '0.6.1-alpha');
    });

    test('mise à jour vers une version sans journal : rien à afficher', () {
      expect(
        WhatsNewService.resolve(
            currentVersion: '9.9.9', seenVersion: '0.6.1-alpha'),
        isNull,
      );
    });
  });

  group('WhatsNewPanel (rendu)', () {
    final entry = AppChangelog.forVersion('0.6.1-alpha')!;

    Future<void> pumpPanel(
      WidgetTester tester,
      AppLanguage language,
    ) {
      return tester.pumpWidget(
        MaterialApp(
          locale: language.locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: WhatsNewPanel(
              entry: entry,
              language: language,
            ),
          ),
        ),
      );
    }

    testWidgets('français : titre, version et points clés', (tester) async {
      await pumpPanel(tester, AppLanguage.fr);

      expect(find.text('Nouveautés'), findsOneWidget);
      expect(
          find.text('Résumé des mises à jour de StreetPhare'), findsOneWidget);
      expect(find.text('Version 0.6.1-alpha'), findsOneWidget);
      expect(find.text(entry.highlights['fr']!.first), findsOneWidget);
      expect(find.text('C\'est compris'), findsOneWidget);
    });

    testWidgets('anglais', (tester) async {
      await pumpPanel(tester, AppLanguage.en);

      expect(find.text('What\'s new'), findsOneWidget);
      expect(find.text(entry.highlights['en']!.first), findsOneWidget);
      expect(find.text('Got it'), findsOneWidget);
    });

    testWidgets('néerlandais', (tester) async {
      await pumpPanel(tester, AppLanguage.nl);

      expect(find.text('Nieuwigheden'), findsOneWidget);
      expect(find.text('Versie 0.6.1-alpha'), findsOneWidget);
      expect(find.text(entry.highlights['nl']!.first), findsOneWidget);
      expect(find.text('Begrepen'), findsOneWidget);
    });

    testWidgets('allemand', (tester) async {
      await pumpPanel(tester, AppLanguage.de);

      expect(find.text('Neuerungen'), findsOneWidget);
      expect(find.text(entry.highlights['de']!.first), findsOneWidget);
      expect(find.text('Verstanden'), findsOneWidget);
    });
  });

  group('WhatsNewService.showIfNeeded', () {
    // Le panneau lit ses libellés via `AppLocalizations.of(context)` : le
    // harnais doit donc fournir les délégués ET fixer la locale (par défaut
    // `MaterialApp` suit la locale de la plateforme, `en_US` en test).
    Widget appFr(Widget home) => MaterialApp(
          locale: const Locale('fr'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: home,
        );

    testWidgets('première installation : rien affiché, version mémorisée',
        (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(appFr(
        Builder(builder: (context) {
          ctx = context;
          return const SizedBox.shrink();
        }),
      ));

      final shown = await WhatsNewService.instance
          .showIfNeeded(ctx, currentVersion: '0.6.1-alpha');

      expect(shown, isFalse);
      expect(find.text('Nouveautés'), findsNothing);
      expect(await WhatsNewService.instance.seenVersion(), '0.6.1-alpha');
    });

    testWidgets('mise à jour : panneau affiché UNE seule fois', (tester) async {
      SharedPreferences.setMockInitialValues({
        'streetphare_whats_new_seen_version': '0.6.0-alpha',
      });

      late BuildContext ctx;
      await tester.pumpWidget(appFr(
        Builder(builder: (context) {
          ctx = context;
          return const SizedBox.shrink();
        }),
      ));

      // 1er lancement après mise à jour → panneau affiché.
      final first = WhatsNewService.instance
          .showIfNeeded(ctx, currentVersion: '0.6.1-alpha');
      await tester.pumpAndSettle();
      expect(find.text('Nouveautés'), findsOneWidget);
      expect(find.text('Version 0.6.1-alpha'), findsOneWidget);

      // La version est mémorisée AVANT la fermeture du panneau.
      expect(await WhatsNewService.instance.seenVersion(), '0.6.1-alpha');

      await tester.tap(find.text('C\'est compris'));
      await tester.pumpAndSettle();
      expect(await first, isTrue);
      expect(find.text('Nouveautés'), findsNothing);

      // 2e lancement avec la même version → plus rien.
      final second = await WhatsNewService.instance
          .showIfNeeded(ctx, currentVersion: '0.6.1-alpha');
      await tester.pumpAndSettle();
      expect(second, isFalse);
      expect(find.text('Nouveautés'), findsNothing);
    });

    testWidgets('version sans journal : rien affiché, version mémorisée',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'streetphare_whats_new_seen_version': '0.6.1-alpha',
      });

      late BuildContext ctx;
      await tester.pumpWidget(appFr(
        Builder(builder: (context) {
          ctx = context;
          return const SizedBox.shrink();
        }),
      ));

      final shown = await WhatsNewService.instance
          .showIfNeeded(ctx, currentVersion: '9.9.9');

      expect(shown, isFalse);
      expect(find.text('Nouveautés'), findsNothing);
      expect(await WhatsNewService.instance.seenVersion(), '9.9.9');
    });
  });
}
