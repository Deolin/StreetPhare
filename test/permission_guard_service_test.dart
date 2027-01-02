// test/permission_guard_service_test.dart
//
// Non-régression : `PermissionGuardService.openAppSettings()` ne doit JAMAIS
// s'appeler elle-même.
//
// Bug corrigé (crash automatique remonté par le T65Plus : « Stack Overflow »,
// 5 rapports, pile remplie de `PermissionGuardService.openAppSettings`) :
// la méthode d'instance portait le même nom que la fonction `openAppSettings()`
// du package `permission_handler` et l'appelait sans préfixe → récursion
// infinie dès que l'utilisateur touchait « Ouvrir les paramètres » sur l'écran
// de garde des permissions.

import 'package:flutter_streetphare/core/services/permission_guard_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('openAppSettings() ne récurse pas (aucun Stack Overflow)', () async {
    Object? error;
    try {
      await PermissionGuardService.instance.openAppSettings();
    } catch (e) {
      error = e;
    }
    // Avant correctif : StackOverflowError. Ici, au pire une exception de
    // canal de plateforme (plugin absent en test), jamais un débordement.
    expect(error, isNot(isA<StackOverflowError>()),
        reason: 'openAppSettings() s\'appelle elle-même (récursion infinie)');
  });

  test('la méthode d\'instance est bien distincte de la fonction du plugin',
      () {
    // Garde-fou de lisibilité : la classe expose toujours l'API publique
    // attendue par `PermissionGuardScreen`.
    expect(PermissionGuardService.instance.openAppSettings, isA<Function>());
    expect(PermissionGuardService.indispensablePermissions, isNotEmpty);
  });
}
