// test/notification_dedup_store_test.dart
//
// Mémoire persistante de déduplication des notifications : un signalement ou
// un message déjà notifié (session précédente incluse) ne doit jamais
// re-déclencher de notification lorsqu'il est rejoué depuis le backlog serveur
// au redémarrage de l'application.

import 'package:flutter_streetphare/services/notification_dedup_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('NotificationDedupStore', () {
    setUp(() {
      NotificationDedupStore.instance.resetForTest();
    });

    test('un signalement n\'est notifié qu\'une seule fois', () {
      final store = NotificationDedupStore.instance;
      expect(store.isAlertSeen('a1'), isFalse);
      expect(store.markAlertSeen('a1'), isTrue);
      expect(store.isAlertSeen('a1'), isTrue);
      // Rejeu (backlog, gossip, redémarrage) → déjà vu → pas de notification.
      expect(store.markAlertSeen('a1'), isFalse);
    });

    test('un message n\'est notifié qu\'une seule fois', () {
      final store = NotificationDedupStore.instance;
      expect(store.markMessageSeen('m1'), isTrue);
      expect(store.markMessageSeen('m1'), isFalse);
      expect(store.isMessageSeen('m1'), isTrue);
    });

    test('les historiques alertes et messages sont indépendants', () {
      final store = NotificationDedupStore.instance;
      expect(store.markAlertSeen('x1'), isTrue);
      expect(store.isMessageSeen('x1'), isFalse);
      expect(store.markMessageSeen('x1'), isTrue);
    });

    test('identifiant vide → ignoré', () {
      final store = NotificationDedupStore.instance;
      expect(store.markAlertSeen(''), isFalse);
      expect(store.markMessageSeen(''), isFalse);
    });

    test('historique borné (FIFO) : les plus anciens sont oubliés', () {
      final store = NotificationDedupStore.instance;
      for (var i = 0; i < NotificationDedupStore.maxIds + 5; i++) {
        expect(store.markAlertSeen('a$i'), isTrue);
      }
      // Les 5 premiers identifiants ont été évincés.
      expect(store.isAlertSeen('a0'), isFalse);
      expect(store.isAlertSeen('a4'), isFalse);
      expect(store.isAlertSeen('a5'), isTrue);
      expect(
          store.isAlertSeen('a${NotificationDedupStore.maxIds + 4}'), isTrue);
    });
  });
}
