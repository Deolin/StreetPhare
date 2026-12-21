// test/app_preferences_transport_mode_test.dart
//
// Préférence « mode de déplacement par défaut » (Réglages → Carte &
// itinéraires) : lancement direct des itinéraires sans popup, migration de
// l'ancien champ auto-sauvegardé par la popup.

import 'dart:convert';

import 'package:flutter_streetphare/features/settings/data/app_preferences_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppPreferences — mode de déplacement par défaut', () {
    test('par défaut : « demander à chaque fois » (null)', () {
      const p = AppPreferences();
      expect(p.defaultTransportMode, isNull);
      expect(p.lastTransportMode, isNull);
    });

    test('JSON v2 : defaultTransportMode conservé (lancement direct)', () {
      const p = AppPreferences(
        defaultTransportMode: 'car',
        lastTransportMode: 'car',
      );
      final back = AppPreferences.fromJson(
        jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>,
      );
      expect(back.defaultTransportMode, 'car');
      expect(back.lastTransportMode, 'car');
    });

    test('migration : ancien JSON (sans marqueur v2) → dernier mode seulement',
        () {
      // Ancien comportement : la popup enregistrait le dernier mode choisi
      // dans `defaultTransportMode` (sans la clé `transportDefaultV2`).
      final legacy = {'defaultTransportMode': 'transit'};
      final p = AppPreferences.fromJson(legacy);
      expect(p.defaultTransportMode, isNull); // retour à « demander »
      expect(p.lastTransportMode, 'transit'); // pré-remplissage popup
    });

    test('copyWith clearDefaultTransportMode → « demander à chaque fois »',
        () {
      const p = AppPreferences(defaultTransportMode: 'pedestrian');
      final cleared = p.copyWith(clearDefaultTransportMode: true);
      expect(cleared.defaultTransportMode, isNull);
      expect(
        p.copyWith(lastTransportMode: 'car').defaultTransportMode,
        'pedestrian',
      );
    });

    test('store : setDefaultTransportMode(null) désactive le mode par défaut',
        () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppPreferencesStore.instance;
      await store.load();

      await store.setDefaultTransportMode('car');
      expect(store.value.defaultTransportMode, 'car');

      await store.setDefaultTransportMode(null);
      expect(store.value.defaultTransportMode, isNull);

      // Persistance relue.
      await store.load();
      expect(store.value.defaultTransportMode, isNull);
    });
  });
}
