// test/tutorial_manual_test.dart
//
// Garde-fous du manuel d'utilisation intégré (lib/features/tutorial).
//
// Le manuel sert de mode d'emploi : chaque fiche doit rester exploitable
// (titre, description, au moins une étape) et compréhensible par un
// utilisateur non technique. Ces tests empêchent une régression silencieuse
// lors de l'ajout ou de la réécriture d'une fiche.
//
// Lancement : flutter test test/tutorial_manual_test.dart

import 'package:flutter_streetphare/features/tutorial/domain/tutorial_entry.dart';
import 'package:flutter_streetphare/features/tutorial/domain/tutorial_manual.dart';
import 'package:flutter_test/flutter_test.dart';

/// Jargon interne interdit dans l'interface (cf. règle d'or du modèle).
const List<String> _forbiddenJargon = [
  'BLE',
  'WebSocket',
  'JSON',
  'HTTP',
  'UUID',
  'Hive',
  'OTP',
  'GTFS',
  'API',
];

void main() {
  group('Manuel — structure des fiches', () {
    test('le manuel standard contient des fiches', () {
      expect(kTutorialEntries.length, greaterThanOrEqualTo(30));
    });

    test('les fonctionnalités sont uniques', () {
      final features = kTutorialEntries.map((e) => e.feature).toList();
      expect(features.toSet().length, features.length,
          reason: 'deux fiches portent le même titre');
    });

    test('chaque fiche a un titre et une description non vides', () {
      for (final entry in kTutorialEntries) {
        expect(entry.feature.trim(), isNotEmpty);
        expect(entry.description.trim(), isNotEmpty,
            reason: 'description vide pour « ${entry.feature} »');
      }
    });

    test('chaque fiche a un mode opératoire (« Comment faire »)', () {
      for (final entry in kTutorialEntries) {
        expect(entry.steps, isNotEmpty,
            reason: 'aucune étape pour « ${entry.feature} »');
        for (final step in entry.steps) {
          expect(step.trim(), isNotEmpty,
              reason: 'étape vide dans « ${entry.feature} »');
        }
      }
    });

    test('un avertissement, s\'il est présent, n\'est jamais vide', () {
      for (final entry in kTutorialEntries) {
        final warning = entry.warning;
        if (warning != null) {
          expect(warning.trim(), isNotEmpty,
              reason: 'avertissement vide dans « ${entry.feature} »');
        }
      }
    });

    test('chaque catégorie est illustrée par au moins une fiche', () {
      for (final category in TutorialCategory.values) {
        final hasEntry = kTutorialEntries.any((e) => e.category == category);
        expect(hasEntry, isTrue,
            reason: 'catégorie sans fiche : ${category.name}');
      }
    });

    test('les fiches street-medic ne polluent pas le manuel standard', () {
      expect(kStreetMedicTutorialEntries, isNotEmpty);
      final standard = kTutorialEntries.map((e) => e.feature).toSet();
      for (final entry in kStreetMedicTutorialEntries) {
        expect(standard.contains(entry.feature), isFalse,
            reason: '« ${entry.feature} » est aussi dans le manuel standard');
        expect(entry.steps, isNotEmpty,
            reason: 'aucune étape pour « ${entry.feature} »');
      }
    });
  });

  group('Manuel — lisibilité', () {
    test('aucun jargon technique dans les textes affichés', () {
      final problems = <String>[];
      for (final entry in [
        ...kTutorialEntries,
        ...kStreetMedicTutorialEntries
      ]) {
        final texts = <String>[
          entry.feature,
          entry.description,
          ...entry.steps,
          if (entry.warning != null) entry.warning!,
        ];
        for (final text in texts) {
          for (final term in _forbiddenJargon) {
            if (text.contains(term)) {
              problems.add('${entry.feature} → « $term » dans « $text »');
            }
          }
        }
      }
      expect(problems, isEmpty, reason: problems.join('\n'));
    });

    test('les catégories ont un libellé et une icône', () {
      for (final category in TutorialCategory.values) {
        expect(category.label.trim(), isNotEmpty);
        expect(category.iconName.trim(), isNotEmpty);
      }
    });
  });
}
