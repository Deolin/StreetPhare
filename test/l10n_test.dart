// test/l10n_test.dart
//
// Garde-fous de l'internationalisation (option A — ARB source de vérité,
// cf. `l10n.yaml` et docs/AUDIT_TECHNIQUE_2026-12-30.md §2.4).
//
//   1. Les 4 fichiers ARB (fr/en/nl/de) exposent EXACTEMENT les mêmes clés
//      que le template (`app_fr.arb`), sans valeur vide ;
//   2. Les placeholders `{...}` d'une traduction existent dans le template ;
//   3. `AppLocalizations.delegate` charge réellement les traductions et le
//      code généré correspond aux ARB (preuve que le pipeline est branché).
//
// Lancement : flutter test test/l10n_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_streetphare/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

const List<String> _locales = ['fr', 'en', 'nl', 'de'];
const String _template = 'fr';

/// Charge un ARB depuis `lib/l10n/` en retirant les entrées de métadonnées
/// (`@@locale`, `@clé`).
Map<String, String> _loadArb(String locale) {
  final file = File('lib/l10n/app_$locale.arb');
  expect(file.existsSync(), isTrue, reason: 'ARB manquant : ${file.path}');
  final raw = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final result = <String, String>{};
  raw.forEach((key, value) {
    if (key.startsWith('@')) return;
    result[key] = (value ?? '').toString();
  });
  return result;
}

/// Placeholders `{nom}` (hors échappement ICU `{` isolé) d'une chaîne.
Set<String> _placeholders(String message) =>
    RegExp(r'\{(\w+)\}').allMatches(message).map((m) => m.group(1)!).toSet();

void main() {
  group('ARB — cohérence des traductions', () {
    late Map<String, Map<String, String>> arbs;

    setUpAll(() {
      arbs = {for (final l in _locales) l: _loadArb(l)};
    });

    test('la locale de template (fr) expose au moins une clé', () {
      expect(arbs[_template], isNotEmpty);
    });

    test('les 4 ARB ont exactement les mêmes clés que le template', () {
      final templateKeys = arbs[_template]!.keys.toSet();
      for (final locale in _locales) {
        final keys = arbs[locale]!.keys.toSet();
        final missing = templateKeys.difference(keys);
        final extra = keys.difference(templateKeys);
        expect(missing, isEmpty, reason: 'clés absentes de $locale : $missing');
        expect(extra, isEmpty, reason: 'clés en trop dans $locale : $extra');
      }
    });

    test('aucune traduction vide', () {
      for (final locale in _locales) {
        final empty = arbs[locale]!
            .entries
            .where((e) => e.value.trim().isEmpty)
            .map((e) => e.key)
            .toList();
        expect(empty, isEmpty,
            reason: 'traductions vides dans $locale : $empty');
      }
    });

    test(
        'les placeholders présents dans une traduction existent dans le template',
        () {
      final templateArb = arbs[_template]!;
      final problems = <String>[];
      for (final locale in _locales) {
        if (locale == _template) continue;
        for (final entry in arbs[locale]!.entries) {
          final templatePh = _placeholders(templateArb[entry.key] ?? '');
          final localPh = _placeholders(entry.value);
          if (localPh.difference(templatePh).isNotEmpty) {
            problems.add(
                '${entry.key} [$locale] : $localPh vs template $templatePh');
          }
        }
      }
      expect(problems, isEmpty, reason: problems.join('\n'));
    });
  });

  group('AppLocalizations — pipeline généré', () {
    test('les 4 locales de l\'application sont supportées', () {
      final codes =
          AppLocalizations.supportedLocales.map((l) => l.languageCode).toSet();
      expect(codes, containsAll(_locales));
    });

    test('le délégué charge des traductions conformes aux ARB', () async {
      for (final locale in _locales) {
        final l10n = await AppLocalizations.delegate.load(Locale(locale));
        final arb = _loadArb(locale);
        expect(l10n.localeName, locale);
        expect(l10n.appTitle, arb['appTitle'],
            reason: 'appTitle [$locale] doit refléter l\'ARB');
        expect(l10n.settingsTitle, arb['settingsTitle'],
            reason: 'settingsTitle [$locale] doit refléter l\'ARB');
        expect(l10n.startScreenWelcome, arb['startScreenWelcome'],
            reason: 'startScreenWelcome [$locale] doit refléter l\'ARB');
      }
    });

    test('le français et l\'anglais diffèrent bien (traduction effective)',
        () async {
      final fr = await AppLocalizations.delegate.load(const Locale('fr'));
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(fr.settingsTitle, isNot(equals(en.settingsTitle)));
    });
  });
}
