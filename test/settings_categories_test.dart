// test/settings_categories_test.dart
//
// Catalogue du menu Réglages catégorisé : chaque section unitaire doit être
// rangée dans exactement une catégorie (sauf « Événements », épinglé en tête
// de l'accueil), et chaque catégorie doit disposer de libellés non vides dans
// les 4 langues supportées.

import 'package:flutter_streetphare/core/i18n/app_locale.dart';
import 'package:flutter_streetphare/features/settings/presentation/settings_categories.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Catalogue des catégories Réglages', () {
    test('chaque section (hors événements) est rangée dans une seule catégorie',
        () {
      final seen = <SettingsSectionId, SettingsCategoryId>{};
      for (final category in kSettingsCategories) {
        for (final section in category.sections) {
          expect(
            seen.containsKey(section),
            isFalse,
            reason: 'Section $section présente dans deux catégories '
                '(${seen[section]} et ${category.id})',
          );
          seen[section] = category.id;
        }
      }

      final expected = SettingsSectionId.values
          .where((id) => id != SettingsSectionId.events)
          .toSet();
      expect(
        seen.keys.toSet(),
        expected,
        reason: 'Toutes les sections doivent être catégorisées '
            '(sauf events, épinglé en tête)',
      );
    });

    test('les catégories sont non vides et uniques', () {
      final ids = kSettingsCategories.map((c) => c.id).toList();
      expect(ids.toSet().length, ids.length);
      expect(ids.toSet(), SettingsCategoryId.values.toSet());
      for (final category in kSettingsCategories) {
        expect(category.sections, isNotEmpty,
            reason: 'Catégorie vide : ${category.id}');
      }
    });

    test('libellés localisés présents dans les 4 langues', () {
      for (final category in kSettingsCategories) {
        for (final language in AppLanguage.values) {
          expect(
              settingsCategoryTitle(category.id, language).trim(), isNotEmpty,
              reason: 'Titre manquant pour ${category.id} / $language');
          expect(settingsCategorySubtitle(category.id, language).trim(),
              isNotEmpty,
              reason: 'Sous-titre manquant pour ${category.id} / $language');
        }
      }
      for (final language in AppLanguage.values) {
        expect(settingsCategoriesTitle(language).trim(), isNotEmpty);
        expect(settingsCategoriesHint(language).trim(), isNotEmpty);
      }
    });

    test('titres distincts entre catégories (pas de doublon)', () {
      for (final language in AppLanguage.values) {
        final titles = kSettingsCategories
            .map((c) => settingsCategoryTitle(c.id, language))
            .toList();
        expect(titles.toSet().length, titles.length,
            reason: 'Titres de catégories en double pour $language');
      }
    });

    test('settingsCategoryForSection : raccourcis directs vers la bonne page',
        () {
      // Dialogue « Aucun contact d'urgence » → Urgence & sécurité.
      expect(
        settingsCategoryForSection(SettingsSectionId.panicContacts)?.id,
        SettingsCategoryId.emergency,
      );
      expect(
        settingsCategoryForSection(SettingsSectionId.transportMode)?.id,
        SettingsCategoryId.mapRoutes,
      );
      expect(
        settingsCategoryForSection(SettingsSectionId.backgroundService)?.id,
        SettingsCategoryId.alerts,
      );
      // Section épinglée hors catégorie (accueil) → null.
      expect(settingsCategoryForSection(SettingsSectionId.events), isNull);
    });
  });
}
