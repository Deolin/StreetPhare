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
//     référence `@mipmap/...` qui produit un carré blanc dans la barre d'état ;
//   * ces drawables survivent au shrinker de ressources d'AGP en release
//     (`res/raw/keep.xml`) et une icône introuvable dans l'APK ne fait jamais
//     planter l'application (`PlatformException(invalid_icon)`).

import 'dart:io' show File;

import 'package:flutter/services.dart' show PlatformException;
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

  /// Noms de drawables absents de l'APK (release avec shrinker de ressources) :
  /// `show()` lève alors `PlatformException(invalid_icon)`, comme le plugin
  /// Android réel (`FlutterLocalNotificationsPlugin.java`, `hasInvalidIcon`).
  final Set<String> missingIcons = <String>{};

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
    final icon = notificationDetails?.android?.icon;
    if (icon != null && missingIcons.contains(icon)) {
      throw PlatformException(
        code: NotificationService.kInvalidIconErrorCode,
        message: 'The resource $icon could not be found. Please make sure it '
            'has been added as a drawable resource to your Android head '
            'project.',
      );
    }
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

    test('icônes conservées dans l\'APK release (res/raw/keep.xml)', () {
      // En release, `isShrinkResources = true` (android/app/build.gradle.kts) :
      // le shrinker d'AGP supprime les drawables référencés uniquement par leur
      // nom (`getIdentifier` côté plugin) → `PlatformException(invalid_icon)` à
      // chaque notification. `res/raw/keep.xml` les protège via `tools:keep`.
      final keepFile = File('android/app/src/main/res/raw/keep.xml');
      expect(keepFile.existsSync(), isTrue,
          reason: 'res/raw/keep.xml manquant : les icônes de notification '
              'seront supprimées de l\'APK release');
      final content = keepFile.readAsStringSync();
      expect(content, contains('tools:keep='));

      final icons = <String>[
        NotificationService.kIconDefault,
        NotificationService.kIconSurveillance,
        NotificationService.kIconSurveillanceOff,
        NotificationService.kIconAlert,
        NotificationService.kIconMessage,
        NotificationService.kIconIsolation,
      ];
      for (final icon in icons) {
        expect(content, contains('@drawable/$icon'),
            reason: '$icon absent de tools:keep (res/raw/keep.xml)');
      }
    });

    test('icône absente de l\'APK → repli sur l\'icône générique, sans crash',
        () async {
      // Reproduit le bug reporté : `ic_notif_surveillance_off` supprimé de
      // l'APK release par le shrinker de ressources.
      plugin.missingIcons.add(NotificationService.kIconSurveillanceOff);

      // Ne doit pas lever : l'exception remontait en crash de l'application
      // (BackgroundMonitorGuard → showBackgroundStopWarning).
      await service.showPersistentNotification();
      await service.showBackgroundStopWarning();

      final notif = plugin.active.values.last;
      expect(notif.title, NotificationService.kBackgroundStopTitle);
      expect(notif.androidIcon, NotificationService.kIconDefault);
    });

    test('icône ET icône générique absentes → repli sur l\'icône du manifeste',
        () async {
      // Cas réel de l'APK release 0.7.1-alpha : le shrinker avait supprimé
      // TOUTES les icônes sauf `ic_notif_surveillance` (référencée par le
      // manifeste). La notification doit malgré tout être affichée — sans
      // cette chaîne de replis, elle était silencieusement perdue.
      plugin.missingIcons
        ..add(NotificationService.kIconSurveillanceOff)
        ..add(NotificationService.kIconDefault);

      await expectLater(
          service.showAlertNotification(
            title: 'Alerte StreetPhare',
            body: 'Barrage signalé à proximité.',
            id: 7,
          ),
          completes);

      expect(plugin.active, hasLength(1));
      expect(plugin.active.values.single.androidIcon,
          NotificationService.kIconSurveillance);
    });

    test(
        'dernier repli = icône référencée par le manifeste Android '
        '(jamais élaguée par le shrinker)', () {
      expect(NotificationService.kFallbackIcons, isNotEmpty);
      expect(NotificationService.kFallbackIcons.last,
          NotificationService.kIconSurveillance);

      // Ce drawable est cité par le manifeste (meta-data du service
      // avant-plan) : il ne peut donc pas être supprimé de l'APK release.
      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest,
          contains('@drawable/${NotificationService.kIconSurveillance}'),
          reason: 'Le dernier repli doit rester référencé par le manifeste');
    });

    test(
        'toutes les icônes candidates absentes → notification ignorée, '
        'sans crash', () async {
      plugin.missingIcons
        ..add(NotificationService.kIconSurveillanceOff)
        ..addAll(NotificationService.kFallbackIcons);

      await expectLater(service.showBackgroundStopWarning(), completes);
      expect(plugin.active, isEmpty);
    });
  });
}
