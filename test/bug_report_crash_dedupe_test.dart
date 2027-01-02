// test/bug_report_crash_dedupe_test.dart
//
// Non-régression : anti-tempête des rapports de crash automatiques.
//
// Constat sur le T65Plus (0.7.1-alpha) : 94 rapports strictement identiques
// `PlatformException(invalid_icon … ic_notif_surveillance_off)` + 30 × le même
// avertissement `ListTile …` + 12 × `invalid_icon … ic_notif_message` — la
// même boucle d'exceptions était ré-enregistrée à chaque rebuild, saturant la
// file locale (Hive), le réseau et le thread UI.
//
// `BugReportService.submitCrash()` ignore désormais un crash dont la signature
// a déjà été rapportée dans les 5 dernières minutes.

import 'package:flutter_streetphare/features/bug_report/presentation/bug_report_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final service = BugReportService.instance;

  setUp(service.resetCrashDedupeForTest);

  group('BugReportService — signature de crash', () {
    test('même erreur + même pile → même signature', () {
      const err = 'Erreur: PlatformException(invalid_icon, The resource '
          'ic_notif_surveillance_off could not be found. …)';
      const stack = '#0      StandardMethodCodec.decodeEnvelope '
          '(package:flutter/src/services/message_codec.dart:123:5)\n'
          '#1      MethodChannel._invokeMethod (…)\n';
      expect(
        BugReportService.crashSignature(err, stack),
        BugReportService.crashSignature(err, stack),
      );
    });

    test('première trame différente → signature différente', () {
      const err = 'Erreur: A RenderFlex overflowed by 3.3 pixels on the right.';
      final a = BugReportService.crashSignature(err, '#0  Foo.bar (a.dart:1)');
      final b = BugReportService.crashSignature(err, '#0  Baz.qux (b.dart:2)');
      expect(a, isNot(equals(b)));
    });

    test('erreurs différentes → signatures différentes', () {
      expect(
        BugReportService.crashSignature('Erreur: A', null),
        isNot(equals(BugReportService.crashSignature('Erreur: B', null))),
      );
    });

    test('sans pile : la première ligne du message suffit', () {
      const err = 'Erreur: Stack Overflow\n\nStack:\n#0 ...';
      expect(BugReportService.crashSignature(err, null), startsWith('Erreur: Stack Overflow|'));
    });
  });

  group('BugReportService — anti-tempête', () {
    test('un même crash n\'est retenu qu\'une fois par fenêtre', () {
      expect(service.isDuplicateCrash('sig-A'), isFalse, reason: '1re occurrence');
      expect(service.isDuplicateCrash('sig-A'), isTrue, reason: 'doublon immédiat');
      expect(service.isDuplicateCrash('sig-A'), isTrue, reason: 'doublon encore');
      // Un crash DIFFÉRENT reste rapporté.
      expect(service.isDuplicateCrash('sig-B'), isFalse);
    });

    test('la fenêtre est de 5 minutes puis le crash redevient rapportable', () {
      final t0 = DateTime.utc(2027, 1, 1, 12, 0, 0);
      expect(service.isDuplicateCrash('sig-A', now: t0), isFalse);
      expect(service.isDuplicateCrash('sig-A', now: t0.add(const Duration(minutes: 4))), isTrue);
      expect(service.isDuplicateCrash('sig-A', now: t0.add(const Duration(minutes: 6))), isFalse);
      // 94 répétitions dans la même seconde → 1 seul rapport.
      for (var i = 0; i < 94; i++) {
        expect(service.isDuplicateCrash('sig-A', now: t0.add(const Duration(minutes: 7))), isTrue);
      }
    });

    test('la fenêtre par défaut correspond à la constante', () {
      expect(BugReportService.kCrashDedupeWindow, const Duration(minutes: 5));
    });
  });
}
