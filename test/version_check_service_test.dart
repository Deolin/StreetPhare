// test/version_check_service_test.dart
//
// Kill switch applicatif : parsing défensif de `GET /api/version/check`,
// comparaison semver (alpha < beta < rc < stable) et garantie de NON-blocage
// lorsque le serveur est injoignable, répond une erreur ou que
// l'administration a désarmé le dispositif (`enabled: false`).

import 'package:flutter_streetphare/services/version_check_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Construit un service isolé dont le client HTTP renvoie [body] / [status].
VersionCheckService serviceWith({
  required String body,
  int status = 200,
  String version = '0.6.1-alpha',
}) {
  final client = MockClient(
    (request) async => http.Response(
      body,
      status,
      headers: const {'content-type': 'application/json'},
    ),
  );
  return VersionCheckService.forTesting(httpClient: client, version: version);
}

void main() {
  group('VersionCheckDecision (comparaison semver)', () {
    test('version installée inférieure → obsolète', () {
      const decision = VersionCheckDecision(
        minRequired: '0.6.2-alpha',
        updateUrl: 'https://example.test/up',
      );
      expect(decision.isObsoleteFor('0.6.1-alpha'), isTrue);
      expect(decision.isObsoleteFor('0.6.2-alpha'), isFalse);
      expect(decision.isObsoleteFor('0.6.3-alpha'), isFalse);
    });

    test('pré-releases ordonnées : alpha < beta < rc < stable', () {
      const stable = VersionCheckDecision(
        minRequired: '0.7.0',
        updateUrl: 'https://example.test/up',
      );
      expect(stable.isObsoleteFor('0.7.0-rc.1'), isTrue);
      expect(stable.isObsoleteFor('0.7.0'), isFalse);

      const beta = VersionCheckDecision(
        minRequired: '0.7.0-beta',
        updateUrl: 'https://example.test/up',
      );
      expect(beta.isObsoleteFor('0.7.0-alpha'), isTrue);
      expect(beta.isObsoleteFor('0.7.0-beta'), isFalse);
    });
  });

  group('VersionCheckService.fetchDecision', () {
    test('réponse nominale → décision exploitable', () async {
      final service = serviceWith(
        version: '0.6.0-alpha',
        body: '{"min_required":"0.6.2-alpha",'
            '"url":"https://example.test/up","message":"MAJ obligatoire"}',
      );

      final decision = await service.fetchDecision();

      expect(decision, isNotNull);
      expect(decision!.minRequired, '0.6.2-alpha');
      expect(decision.updateUrl, 'https://example.test/up');
      expect(decision.message, 'MAJ obligatoire');
      expect(decision.isObsoleteFor(service.currentVersion), isTrue);
    });

    test('enabled=false → aucun blocage (coupe-circuit administrateur)',
        () async {
      final service = serviceWith(
        body: '{"min_required":"9.9.9","url":"https://x.test","enabled":false}',
      );
      expect(await service.fetchDecision(), isNull);
      expect(service.isObsolete, isFalse);
    });

    test('HTTP 500 → null (mode dégradé, jamais de blocage)', () async {
      final service = serviceWith(status: 500, body: 'erreur');
      expect(await service.fetchDecision(), isNull);
    });

    test('réponse sans min_required → null', () async {
      final service = serviceWith(body: '{"url":"https://x.test"}');
      expect(await service.fetchDecision(), isNull);
    });

    test('min_required vide → null', () async {
      final service = serviceWith(body: '{"min_required":"  "}');
      expect(await service.fetchDecision(), isNull);
    });

    test('corps non JSON → null (aucune exception propagée)', () async {
      final service = serviceWith(body: '<html>502 Bad Gateway</html>');
      expect(await service.fetchDecision(), isNull);
    });

    test('min_required non semver → null (aucun blocage à tort)', () async {
      for (final body in <String>[
        '{"min_required":123}',
        '{"min_required":"pas-une-version"}',
        '{"min_required":"1.2"}',
      ]) {
        final service = serviceWith(body: body);
        expect(await service.fetchDecision(), isNull, reason: body);
        expect(service.isObsolete, isFalse, reason: body);
      }
    });

    test('url absente → URL de repli (releases GitHub)', () async {
      final service = serviceWith(body: '{"min_required":"0.6.2-alpha"}');
      final decision = await service.fetchDecision();
      expect(decision, isNotNull);
      expect(decision!.updateUrl, contains('github.com/Deolin/StreetPhare'));
    });

    test('serveur injoignable (exception réseau) → null', () async {
      final failing = VersionCheckService.forTesting(
        httpClient: MockClient((_) async => throw Exception('offline')),
        version: '0.6.0-alpha',
      );
      expect(await failing.fetchDecision(), isNull);
    });
  });
}
