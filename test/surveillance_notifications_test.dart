// test/surveillance_notifications_test.dart
//
// Notifications de surveillance :
//   * la notification persistante « StreetPhare est actif » et l'avertissement
//     « ⚠️ Surveillance interrompue » ne doivent JAMAIS être affichés en même
//     temps dans le volet (messages contradictoires) ;
//   * la notification persistante ne doit jamais annoncer une surveillance en
//     cours alors que le service de surveillance n'est pas actif ;
//   * chaque notification Android utilise une petite icône parlante
//     (drawables vectoriels `res/drawable/ic_notif_*.xml`), jamais une
//     référence `@mipmap/...` qui produit un carré blanc dans la barre d'état.

import 'dart:io' show File;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_streetphare/services/notification_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Notification telle qu'affichée dans le volet (id, titre, corps, détails).
class _ShownNotification {
  const _ShownNotification(this.id, this.title, this.body, this.details);

  final int id;
  final String? title;
  final String? body;
  final NotificationDetails? details;

  /// Nom du drawable Android utilisé comme petite icône (null si aucun).
  String? get androidIcon => details?.android?.icon;
}

/// Faux plugin de notifications : mémorise ce qui est affiché / annulé, sans
/// aucun canal de plateforme (les tests tournent sur la machine hôte).
class _FakeNotificationsPlugin implements FlutterLocalNotificationsPlugin {
  /// Notifications actuellement visibles, indexées par identifiant.
  final Map<int, _ShownNotification> active = <int, _ShownNotification>{};

  /// Historique de toutes les notifications affichées (dans l'ordre).
  final List<_ShownNotification> history = <_ShownNotification>[];

  /// Historique des identifiants annulés (dans l'ordre).
  final List<int> cancelled = <int>[];

  /// Nombre d'appels à `initialize()` (doit rester à 1 au démarrage).
  int initializeCalls = 0;

  @override
  Future<bool?> initialize({
    required InitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback?
        onDidReceiveBackgroundNotificationResponse,
  }) async {
    initializeCalls++;
    return true;
  }

  @override
  Future<void> show({
    required int id,
    String? title,
    String? body,
    NotificationDetails? notificationDetails,
    String? payload,
  }) async {
    final notification =
        _ShownNotification(id, title, body, notificationDetails);
    active[id] = notification;
    history.add(notification);
  }

  @override
  Future<void> cancel({required int id, String? tag}) async {
    cancelled.add(id);
    active.remove(id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakeNotificationsPlugin plugin;
  late NotificationService service;

  setUp(() {
    plugin = _FakeNotificationsPlugin();
    service = NotificationService.forTesting(plugin);
  });

  group('NotificationService — notifications de surveillance', () {
    test(
        'la notification persistante ne prétend pas qu\'une surveillance '
        'est en cours', () async {
      await service.showPersistentNotification();

      expect(plugin.active, hasLength(1));
      final notif = plugin.active.values.single;
      expect(notif.title, NotificationService.kPersistentTitle);
      expect(notif.body, NotificationService.kPersistentBody);
      // Message honnête : la surveillance arrière-plan est désactivée (le
      // service avant-plan n'est pas actif, sinon cette notification serait
      // retirée).
      expect(notif.body, contains('désactivée'));
      expect(notif.body!.toLowerCase(), isNot(contains('en cours')));
      expect(
          notif.body!.toLowerCase(), isNot(contains('surveillance de votre')));
      // Icône « œil barré » : cohérente avec « surveillance désactivée ».
      expect(notif.androidIcon, NotificationService.kIconSurveillanceOff);
    });

    test(
        'sortie en arrière-plan → l\'avertissement remplace la notification '
        'persistante (jamais les deux à la fois)', () async {
      await service.showPersistentNotification();
      expect(plugin.active, hasLength(1));

      await service.showBackgroundStopWarning();

      expect(plugin.active, hasLength(1));
      final notif = plugin.active.values.single;
      expect(notif.title, NotificationService.kBackgroundStopTitle);
      expect(notif.body, NotificationService.kBackgroundStopBody);
      expect(notif.androidIcon, NotificationService.kIconSurveillanceOff);
      expect(service.persistentHiddenByStopWarning, isTrue);
    });

    test(
        'retour au premier plan → avertissement retiré et notification '
        'persistante rétablie', () async {
      await service.showPersistentNotification();
      await service.showBackgroundStopWarning();

      await service.dismissBackgroundStopWarning();

      expect(plugin.active, hasLength(1));
      final notif = plugin.active.values.single;
      expect(notif.title, NotificationService.kPersistentTitle);
      expect(notif.body, NotificationService.kPersistentBody);
      expect(service.persistentHiddenByStopWarning, isFalse);
    });

    test(
        'retrait de l\'avertissement sans avertissement préalable → rien '
        'n\'est affiché', () async {
      await service.dismissBackgroundStopWarning();

      expect(plugin.active, isEmpty);
      expect(service.persistentHiddenByStopWarning, isFalse);
    });

    test('les deux textes sont cohérents entre eux (aucune contradiction)', () {
      final persistBody = NotificationService.kPersistentBody.toLowerCase();
      final stopBody = NotificationService.kBackgroundStopBody.toLowerCase();

      // La notification persistante n'annonce jamais une surveillance active.
      expect(persistBody, isNot(contains('en cours')));
      expect(persistBody, contains('désactivée'));
      // L'avertissement annonce bien l'arrêt de la surveillance.
      expect(NotificationService.kBackgroundStopTitle.toLowerCase(),
          contains('interrompue'));
      expect(stopBody, contains('sans surveillance active'));
    });
  });

  group('NotificationService — initialisation', () {
    test('init() concurrent → un seul initialize() du plugin', () async {
      // Au démarrage réel, BackgroundMonitorGuard (avant runApp) et le
      // bootstrap appellent init() en parallèle : le plugin ne doit être
      // initialisé qu'une seule fois.
      await Future.wait<void>([service.init(), service.init(), service.init()]);
      await service.init();

      expect(plugin.initializeCalls, 1);
    });
  });

  group('NotificationService — icônes Android parlantes', () {
    test('icône dédiée par type de notification', () async {
      // Alerte de danger → triangle d'alerte.
      await service.showAlertNotification(
        title: 'Alerte StreetPhare',
        body: 'Barrage signalé à proximité.',
        id: 1,
      );
      expect(plugin.history.last.androidIcon, NotificationService.kIconAlert);

      // Isolement réseau → nuage barré.
      await service.showIsolationNotification();
      expect(
          plugin.history.last.androidIcon, NotificationService.kIconIsolation);

      // Surveillance interrompue → œil barré.
      await service.showBackgroundStopWarning();
      expect(plugin.history.last.androidIcon,
          NotificationService.kIconSurveillanceOff);
    });

    test(
        'les constantes d\'icônes sont des noms de drawables (jamais '
        '@mipmap/... ni @drawable/...)', () {
      final icons = <String>[
        NotificationService.kIconDefault,
        NotificationService.kIconSurveillance,
        NotificationService.kIconSurveillanceOff,
        NotificationService.kIconAlert,
        NotificationService.kIconMessage,
        NotificationService.kIconIsolation,
      ];
      for (final icon in icons) {
        expect(icon, isNotEmpty);
        // flutter_local_notifications résout `icon:` par
        // getIdentifier(nom, "drawable", package) : un préfixe `@...` renvoie 0
        // → carré blanc dans la barre d'état.
        expect(icon.startsWith('@'), isFalse, reason: icon);
        expect(icon.contains('/'), isFalse, reason: icon);
      }
    });

    test('chaque icône a bien son drawable vectoriel Android', () {
      final icons = <String>[
        NotificationService.kIconDefault,
        NotificationService.kIconSurveillance,
        NotificationService.kIconSurveillanceOff,
        NotificationService.kIconAlert,
        NotificationService.kIconMessage,
        NotificationService.kIconIsolation,
      ];
      for (final icon in icons) {
        final file = File('android/app/src/main/res/drawable/$icon.xml');
        expect(file.existsSync(), isTrue,
            reason: 'Drawable manquant : ${file.path}');
        final content = file.readAsStringSync();
        expect(content, contains('<vector'));
        // Petite icône de notification : blanche (canal alpha) sur transparent.
        expect(content, contains('#FFFFFFFF'));
      }
    });
  });
}
