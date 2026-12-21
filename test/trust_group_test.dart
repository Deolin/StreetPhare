// test/trust_group_test.dart
//
// Groupe de confiance :
//   - consentement au partage de position persisté + « check ponctuel »
//     (le partage coupé par l'utilisateur ne peut plus repartir tout seul,
//     l'état réel de diffusion est vérifié et réparé) ;
//   - pseudo partagé (avec la photo / les positions) et alias local par ami.

import 'package:flutter_streetphare/features/trust_group/domain/models/trust_group_member.dart';
import 'package:flutter_streetphare/features/trust_group/presentation/trust_group_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TrustGroupMember — pseudo partagé & alias local', () {
    test('displayName : alias local prioritaire sur le pseudo', () {
      const m =
          TrustGroupMember(fixedId: 'SP-X', pseudo: 'Lina', alias: 'Alice');
      expect(m.displayName, 'Alice');
      const m2 = TrustGroupMember(fixedId: 'SP-X', pseudo: 'Lina');
      expect(m2.displayName, 'Lina');
      const m3 = TrustGroupMember(fixedId: 'SP-X');
      expect(m3.displayName, 'Ami');
    });

    test('migration : ancien JSON avec alias → alias local + pseudo de repli',
        () {
      final m =
          TrustGroupMember.fromJson({'alias': 'Alice', 'fixedId': 'SP-A'});
      expect(m.pseudo, 'Alice');
      expect(m.alias, 'Alice');
      expect(m.displayName, 'Alice');
    });

    test('copyWith clearAlias revient au pseudo partagé', () {
      const m =
          TrustGroupMember(fixedId: 'SP-X', pseudo: 'Lina', alias: 'Alice');
      final cleared = m.copyWith(clearAlias: true);
      expect(cleared.alias, isNull);
      expect(cleared.displayName, 'Lina');
      // Le pseudo partagé peut changer sans toucher à l'alias local.
      expect(m.copyWith(pseudo: 'Nina').displayName, 'Alice');
    });

    test('toJson → fromJson round-trip', () {
      const m = TrustGroupMember(fixedId: 'SP-X', pseudo: 'Lina');
      final back = TrustGroupMember.fromJson(m.toJson());
      expect(back.fixedId, 'SP-X');
      expect(back.pseudo, 'Lina');
      expect(back.alias, isNull);
    });
  });

  group('TrustGroupService — consentement & check ponctuel', () {
    final service = TrustGroupService.instance;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      service.debugReset();
      await service.init();
    });

    tearDown(service.debugReset);

    test('init : ID fixe généré, aucun partage par défaut', () {
      expect(service.myFixedId, isNotEmpty);
      expect(service.sharingEnabled, isFalse);
      expect(service.isSharingExplicitlyDisabled, isFalse);
    });

    test('coupure explicite : le démarrage automatique est refusé', () async {
      await service.setSharingChoice(false);
      expect(service.isSharingExplicitlyDisabled, isTrue);
      expect(service.sharingEnabled, isFalse);

      // Démarrage automatique (demande de suivi / acceptation) → ignoré.
      service.startSharing();
      expect(service.sharingEnabled, isFalse);
    });

    test('activation explicite puis stop : le check ponctuel relance',
        () async {
      await service.setSharingChoice(true);
      expect(service.sharingEnabled, isTrue);
      expect(service.isSharingExplicitlyEnabled, isTrue);

      service.stopSharing();
      expect(service.sharingEnabled, isFalse);
      expect(service.isSharingExplicitlyEnabled, isTrue); // choix conservé

      await service.verifySharingState();
      expect(service.sharingEnabled, isTrue);
    });

    test('check ponctuel : partage resté actif alors que coupé → arrêt',
        () async {
      await service.setSharingChoice(true);
      expect(service.sharingEnabled, isTrue);

      // Simule l'incohérence : partage effectif actif, choix « off ».
      service.debugSetShareChoice('off');
      expect(service.sharingEnabled, isTrue);

      await service.verifySharingState();
      expect(service.sharingEnabled, isFalse);
    });

    test('broadcastPosition refusé quand le partage est coupé', () async {
      await service.setSharingChoice(false);
      await service.broadcastPosition(50.47, 4.54);
      expect(service.lastBroadcastAt, isNull);
    });

    test('choix persisté : reprise au démarrage suivant (init)', () async {
      await service.setSharingChoice(true);
      service.debugReset();
      expect(service.sharingEnabled, isFalse);

      await service.init();
      expect(service.isSharingExplicitlyEnabled, isTrue);
      expect(service.sharingEnabled, isTrue);
    });
  });

  group('TrustGroupService — pseudo partagé & alias', () {
    final service = TrustGroupService.instance;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      service.debugReset();
      await service.init();
    });

    tearDown(service.debugReset);

    test('addMember (pseudo partagé) puis alias local modifiable', () async {
      await service.addMember(fixedId: 'SP-AAAA', pseudo: 'Lina');
      expect(service.members.value.single.displayName, 'Lina');

      await service.setMemberAlias('SP-AAAA', 'Alice');
      expect(service.members.value.single.displayName, 'Alice');
      expect(service.members.value.single.pseudo, 'Lina');

      // Alias vidé → retour au pseudo partagé.
      await service.setMemberAlias('SP-AAAA', '');
      expect(service.members.value.single.alias, isNull);
      expect(service.members.value.single.displayName, 'Lina');
    });

    test('position reçue avec pseudo → pseudo du membre mis à jour', () async {
      await service.addMember(fixedId: 'SP-AAAA', pseudo: 'Ancien');
      service.handleIncoming({
        'kind': TrustSignalKind.position,
        'payload': {
          'fid': 'SP-AAAA',
          'pseudo': 'Nouveau',
          'lat': 50.47,
          'lng': 4.54,
          'ts': DateTime.now().toUtc().toIso8601String(),
        },
      });
      expect(service.members.value.single.pseudo, 'Nouveau');
      expect(service.positions.value.containsKey('SP-AAAA'), isTrue);
    });

    test('profil partagé reçu (pseudo) → membre mis à jour', () async {
      await service.addMember(fixedId: 'SP-BBBB', pseudo: 'Ancien');
      service.handleIncoming({
        'kind': TrustSignalKind.profile,
        'payload': {'fid': 'SP-BBBB', 'pseudo': 'Nina'},
      });
      await Future<void>.delayed(Duration.zero);
      expect(service.members.value.single.pseudo, 'Nina');
    });

    test('signal d\'un inconnu ignoré (aucun membre ajouté/modifié)', () async {
      service.handleIncoming({
        'kind': TrustSignalKind.profile,
        'payload': {'fid': 'SP-INCONNU', 'pseudo': 'X'},
      });
      await Future<void>.delayed(Duration.zero);
      expect(service.members.value, isEmpty);
    });

    test('setMyPseudo met à jour le pseudo local notifié', () async {
      await service.setMyPseudo('Lina');
      expect(service.myPseudo, 'Lina');
      expect(service.myPseudoNotifier.value, 'Lina');
    });
  });
}
