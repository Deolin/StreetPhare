// test/notification_tap_focus_test.dart
//
// Tap sur une notification de signalement → la carte se centre sur la
// position du signalement :
//   - payload de notification (`alert_tap:lat,lon`) : construction + parsing ;
//   - canal global MapFocusService : demande de centrage one-shot consommée
//     par l'écran carte.

import 'package:flutter_streetphare/features/map/presentation/map_focus_service.dart';
import 'package:flutter_streetphare/services/notification_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  group('NotificationService — payload de notification de signalement', () {
    test('avec position → alert_tap:lat,lon', () {
      final payload = NotificationService.buildAlertPayload(
        latitude: 50.4818,
        longitude: 4.5492,
      );
      expect(payload, 'alert_tap:50.481800,4.549200');
    });

    test('sans position → payload de base inchangé', () {
      expect(NotificationService.buildAlertPayload(), 'alert_tap');
      expect(
        NotificationService.buildAlertPayload(latitude: 50.4818),
        'alert_tap',
      );
    });

    test('parseAlertTapPosition relit la position', () {
      final pos = NotificationService.parseAlertTapPosition(
        'alert_tap:50.481800,4.549200',
      );
      expect(pos, isNotNull);
      expect(pos!.latitude, closeTo(50.4818, 1e-6));
      expect(pos.longitude, closeTo(4.5492, 1e-6));

      // Coordonnées négatives (hémisphère sud / ouest).
      final neg = NotificationService.parseAlertTapPosition(
        'alert_tap:-33.865143,-70.669265',
      );
      expect(neg, isNotNull);
      expect(neg!.latitude, closeTo(-33.865143, 1e-6));
      expect(neg.longitude, closeTo(-70.669265, 1e-6));
    });

    test('payloads non concernés ou invalides → null', () {
      expect(NotificationService.parseAlertTapPosition(null), isNull);
      expect(NotificationService.parseAlertTapPosition('alert_tap'), isNull);
      expect(
        NotificationService.parseAlertTapPosition('message_tap:abc'),
        isNull,
      );
      expect(
        NotificationService.parseAlertTapPosition('alert_tap:abc,def'),
        isNull,
      );
      expect(
        NotificationService.parseAlertTapPosition('alert_tap:50.48'),
        isNull,
      );
      expect(
        NotificationService.parseAlertTapPosition('alert_tap:95.0,4.5'),
        isNull,
      );
      expect(
        NotificationService.parseAlertTapPosition('alert_tap:50.48,190.0'),
        isNull,
      );
    });
  });

  group('MapFocusService — demande de centrage one-shot', () {
    test('focusOn publie une demande que consume() retourne une seule fois',
        () {
      final service = MapFocusService.instance;
      service.consume(); // remet à zéro un éventuel état résiduel

      expect(service.consume(), isNull);

      service.focusOn(const LatLng(50.4818, 4.5492));
      final request = service.consume();
      expect(request, isNotNull);
      expect(request!.position.latitude, closeTo(50.4818, 1e-9));
      expect(request.position.longitude, closeTo(4.5492, 1e-9));
      expect(request.zoom, MapFocusService.defaultZoom);

      // Consommée : plus rien en attente.
      expect(service.consume(), isNull);
    });

    test('notifie ses écouteurs lors d\'une demande de centrage', () {
      final service = MapFocusService.instance;
      service.consume();
      var notifications = 0;
      void listener() => notifications++;

      service.request.addListener(listener);
      service.focusOn(const LatLng(50.48, 4.55), zoom: 16);
      service.request.removeListener(listener);

      expect(notifications, 1);
      expect(service.consume()!.zoom, 16.0);
    });
  });
}
