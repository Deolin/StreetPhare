// test/alert_confirmation_reset_ttl_test.dart
//
// Comportement métier : « lors d'une confirmation, le temps d'apparition
// du signalement est RESET ».
//
// Un signalement confirmé ne doit plus disparaître à l'expiration de son
// TTL initial (compté depuis `createdAt`) : la fenêtre d'affichage (TTL
// métier du type) repart de la date de la dernière confirmation positive
// (`Alert.lastConfirmedAt` / `lastVoteAt` côté serveur).
//
// Couvre :
//   - Alert.displayAnchorAt (ancre d'affichage)
//   - Alert.addConfirmation / refreshDisplayWindow (monotone)
//   - AlertTtlPolicy.isAlertAlive / isPendingExpired / expiryInstant
//   - Sérialisation JSON (contrat serveur `lastVoteAt`, rétro-compatibilité)
//   - AlertAdapter Hive (round-trip + anciens enregistrements 13 champs)

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_streetphare/core/models/alert_model.dart';
import 'package:flutter_streetphare/database/alert_ttl_policy.dart';
import 'package:flutter_streetphare/database/hive_alert_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:hive_ce/src/binary/binary_reader_impl.dart';
import 'package:hive_ce/src/binary/binary_writer_impl.dart';
import 'package:hive_ce/src/registry/type_registry_impl.dart';

Alert _alert({
  AlertType type = AlertType.policiers,
  required DateTime createdAt,
  AlertStatus status = AlertStatus.pending,
  Set<String>? confirmations,
  DateTime? lastConfirmedAt,
  DateTime? lastModifiedAt,
}) =>
    Alert(
      id: 'reset-ttl-1',
      ephemeralUserId: 'author-1',
      signature: 'sig',
      type: type,
      latitude: 50.4762,
      longitude: 4.5422,
      createdAt: createdAt,
      status: status,
      confirmations: confirmations ?? <String>{},
      lastModifiedAt: lastModifiedAt,
      lastConfirmedAt: lastConfirmedAt,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // -------------------------------------------------------------------------
  // Ancre d'affichage
  // -------------------------------------------------------------------------
  group('Alert.displayAnchorAt', () {
    final createdAt = DateTime.utc(2026, 1, 1, 12, 0);

    test('sans confirmation → createdAt', () {
      final alert = _alert(createdAt: createdAt);
      expect(alert.lastConfirmedAt, isNull);
      expect(alert.displayAnchorAt, createdAt);
    });

    test('avec confirmation → lastConfirmedAt', () {
      final confirmedAt = createdAt.add(const Duration(seconds: 40));
      final alert = _alert(createdAt: createdAt, lastConfirmedAt: confirmedAt);
      expect(alert.displayAnchorAt, confirmedAt);
    });

    test('confirmation antérieure à createdAt (horloge) → createdAt', () {
      final alert = _alert(
        createdAt: createdAt,
        lastConfirmedAt: createdAt.subtract(const Duration(seconds: 5)),
      );
      expect(alert.displayAnchorAt, createdAt);
    });
  });

  // -------------------------------------------------------------------------
  // Confirmation = reset du temps d'apparition
  // -------------------------------------------------------------------------
  group('AlertTtlPolicy — reset du temps d\'apparition par confirmation', () {
    final createdAt = DateTime.utc(2026, 1, 1, 12, 0);

    test('signalement statique NON confirmé disparaît après 1 min', () {
      final alert = _alert(type: AlertType.policiers, createdAt: createdAt);
      expect(
        AlertTtlPolicy.isAlertAlive(alert,
            now: createdAt.add(const Duration(minutes: 1, seconds: 1))),
        isFalse,
      );
    });

    test('signalement statique CONFIRMÉ survit au-delà de son TTL initial',
        () {
      final confirmedAt = createdAt.add(const Duration(seconds: 50));
      final alert = _alert(
        type: AlertType.policiers,
        createdAt: createdAt,
        lastConfirmedAt: confirmedAt,
      );

      // 1 min 10 s après création : le TTL initial (1 min) est dépassé,
      // mais seulement 20 s se sont écoulées depuis la confirmation.
      expect(
        AlertTtlPolicy.isAlertAlive(alert,
            now: createdAt.add(const Duration(minutes: 1, seconds: 10))),
        isTrue,
      );
      // 1 min après la confirmation → expiré.
      expect(
        AlertTtlPolicy.isAlertAlive(alert,
            now: confirmedAt.add(const Duration(minutes: 1, seconds: 1))),
        isFalse,
      );
    });

    test('mobile confirmé → TTL de 10 min repart de la confirmation', () {
      final confirmedAt = createdAt.add(const Duration(minutes: 8));
      final alert = _alert(
        type: AlertType.barrage,
        createdAt: createdAt,
        lastConfirmedAt: confirmedAt,
      );

      // 15 min après création : TTL initial (10 min) dépassé, mais 7 min
      // seulement depuis la confirmation → toujours affiché.
      expect(
        AlertTtlPolicy.isAlertAlive(alert,
            now: createdAt.add(const Duration(minutes: 15))),
        isTrue,
      );
      expect(
        AlertTtlPolicy.isAlertAlive(alert,
            now: confirmedAt.add(const Duration(minutes: 10, seconds: 1))),
        isFalse,
      );
    });

    test('expiryInstant est décalé par la confirmation', () {
      final confirmedAt = createdAt.add(const Duration(seconds: 30));
      final withoutConfirmation =
          _alert(type: AlertType.policiers, createdAt: createdAt);
      final confirmed = _alert(
        type: AlertType.policiers,
        createdAt: createdAt,
        lastConfirmedAt: confirmedAt,
      );

      expect(
        AlertTtlPolicy.expiryInstant(withoutConfirmation),
        createdAt.add(const Duration(minutes: 1)),
      );
      expect(
        AlertTtlPolicy.expiryInstant(confirmed),
        confirmedAt.add(const Duration(minutes: 1)),
      );
    });

    test('pending confirmé : la durée d\'affichage pending repart aussi', () {
      final confirmedAt = createdAt.add(const Duration(minutes: 20));
      final alert = _alert(
        status: AlertStatus.pending,
        createdAt: createdAt,
        lastConfirmedAt: confirmedAt,
      );

      // 35 min après création (> pendingDisplay 30 min) mais 15 min après
      // confirmation → pas expiré.
      expect(
        AlertTtlPolicy.isPendingExpired(alert,
            now: createdAt.add(const Duration(minutes: 35))),
        isFalse,
      );
      expect(
        AlertTtlPolicy.isPendingExpired(alert,
            now: confirmedAt
                .add(AlertTtlPolicy.pendingDisplay)
                .add(const Duration(minutes: 1))),
        isTrue,
      );
    });
  });

  // -------------------------------------------------------------------------
  // addConfirmation / refreshDisplayWindow
  // -------------------------------------------------------------------------
  group('Alert.addConfirmation / refreshDisplayWindow', () {
    final createdAt = DateTime.utc(2026, 1, 1, 12, 0);

    test('addConfirmation renseigne lastConfirmedAt', () {
      final alert = _alert(createdAt: createdAt);
      final before = DateTime.now().toUtc();
      alert.addConfirmation('confirm-1');

      expect(alert.lastConfirmedAt, isNotNull);
      expect(alert.lastConfirmedAt!.isBefore(before), isFalse);
      expect(alert.lastModifiedAt.isBefore(before), isFalse);
      expect(alert.displayAnchorAt, alert.lastConfirmedAt);
    });

    test('refreshDisplayWindow ne recule jamais la fenêtre', () {
      final confirmedAt = createdAt.add(const Duration(minutes: 5));
      final alert = _alert(createdAt: createdAt, lastConfirmedAt: confirmedAt);

      // Date antérieure → ignorée.
      alert.refreshDisplayWindow(
          confirmedAt.subtract(const Duration(minutes: 1)));
      expect(alert.lastConfirmedAt, confirmedAt);

      // Date postérieure → retenue.
      final later = confirmedAt.add(const Duration(minutes: 3));
      alert.refreshDisplayWindow(later);
      expect(alert.lastConfirmedAt, later);
    });

    test('re-confirmation du même utilisateur : refreshDisplayWindow prolonge',
        () {
      final alert = _alert(createdAt: createdAt, confirmations: {'u1'});
      alert.refreshDisplayWindow(createdAt.add(const Duration(minutes: 4)));
      final first = alert.lastConfirmedAt;

      // `addConfirmation` ignore un votant déjà compté…
      alert.addConfirmation('u1');
      expect(alert.confirmations, {'u1'});
      // … mais le coordinateur réseau appelle ensuite refreshDisplayWindow().
      alert.refreshDisplayWindow();
      expect(alert.lastConfirmedAt!.isAfter(first!), isTrue);
    });
  });

  // -------------------------------------------------------------------------
  // Sérialisation JSON (contrat serveur `lastVoteAt`)
  // -------------------------------------------------------------------------
  group('Alert JSON — lastVoteAt / lastConfirmedAt', () {
    test('fromJson lit lastVoteAt du serveur', () {
      final voteAt = DateTime.utc(2026, 1, 1, 12, 7);
      final alert = Alert.fromJson({
        'id': 'a1',
        'type': 'police',
        'lat': 50.4762,
        'lng': 4.5422,
        'createdAt': DateTime.utc(2026, 1, 1, 12, 0).toIso8601String(),
        'lastVoteAt': voteAt.toIso8601String(),
      });

      expect(alert.lastConfirmedAt, voteAt);
      expect(alert.displayAnchorAt, voteAt);
    });

    test('fromJson sans lastVoteAt → null (pas de reset artificiel)', () {
      final createdAt = DateTime.utc(2026, 1, 1, 12, 0);
      final alert = Alert.fromJson({
        'id': 'a2',
        'type': 'police',
        'lat': 50.4762,
        'lng': 4.5422,
        'createdAt': createdAt.toIso8601String(),
      });

      expect(alert.lastConfirmedAt, isNull);
      expect(alert.displayAnchorAt, createdAt);
    });

    test('toJson / fromJson round-trip conserve lastConfirmedAt', () {
      final confirmedAt = DateTime.utc(2026, 1, 1, 12, 3);
      final alert = _alert(
        createdAt: DateTime.utc(2026, 1, 1, 12, 0),
        lastConfirmedAt: confirmedAt,
      );

      final json = alert.toJson();
      expect(json['lastVoteAt'], confirmedAt.toIso8601String());
      expect(json['lastConfirmedAt'], confirmedAt.toIso8601String());

      final roundTripped = Alert.fromJson(json);
      expect(roundTripped.lastConfirmedAt, confirmedAt);
      expect(roundTripped.displayAnchorAt, confirmedAt);
    });
  });


  // -------------------------------------------------------------------------
  // AlertAdapter Hive
  // -------------------------------------------------------------------------
  group('AlertAdapter — persistance de lastConfirmedAt', () {
    late Directory tempDir;

    setUpAll(() async {
      const MethodChannel channel =
          MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
        return null;
      });
      tempDir = Directory.systemTemp.createTempSync('streetphare_reset_ttl_');
      Hive.init(tempDir.path);
      if (!Hive.isAdapterRegistered(1)) {
        Hive.registerAdapter(AlertAdapter());
      }
    });

    tearDownAll(() async {
      await Hive.close();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('round-trip conserve lastConfirmedAt', () async {
      final confirmedAt = DateTime.utc(2026, 1, 1, 12, 4);
      final alert = _alert(
        createdAt: DateTime.utc(2026, 1, 1, 12, 0),
        lastConfirmedAt: confirmedAt,
      );

      final box = await Hive.openBox<Alert>('reset_ttl_roundtrip_box');
      try {
        await box.put(alert.id, alert);
        final retrieved = box.get(alert.id);
        expect(retrieved, isNotNull);
        expect(retrieved!.lastConfirmedAt, confirmedAt);
        expect(retrieved.displayAnchorAt, confirmedAt);
      } finally {
        await box.close();
        await Hive.deleteBoxFromDisk('reset_ttl_roundtrip_box');
      }
    });

    test('write() puis read() : lastConfirmedAt survit au binaire Hive', () {
      final registry = TypeRegistryImpl();
      final writer = BinaryWriterImpl(registry);
      final createdAt = DateTime.utc(2026, 1, 1, 12, 0);
      final confirmedAt = DateTime.utc(2026, 1, 1, 12, 6);
      final alert = _alert(
        createdAt: createdAt,
        lastConfirmedAt: confirmedAt,
        status: AlertStatus.active,
        confirmations: {'u1', 'u2', 'u3'},
      );

      AlertAdapter().write(writer, alert);
      final reader = BinaryReaderImpl(
        Uint8List.fromList(writer.toBytes()),
        registry,
      );
      final back = AlertAdapter().read(reader);

      expect(back.id, alert.id);
      expect(back.lastConfirmedAt, confirmedAt);
      expect(back.displayAnchorAt, confirmedAt);
      expect(back.confirmations, {'u1', 'u2', 'u3'});
      expect(back.status, AlertStatus.active);
    });

    test('ancien enregistrement (13 champs, sans lastConfirmedAt) → null',
        () async {
      // Reproduit le format écrit avant l'ajout du champ 13 : l'adaptateur
      // doit rester rétro-compatible (ancre d'affichage = createdAt).
      final registry = TypeRegistryImpl();
      final writer = BinaryWriterImpl(registry);
      final createdAt = DateTime.utc(2026, 1, 1, 12, 0);
      writer
        ..writeByte(13)
        ..writeByte(0)
        ..write('legacy')
        ..writeByte(1)
        ..write('author-legacy')
        ..writeByte(2)
        ..write('sig-legacy')
        ..writeByte(3)
        ..write(AlertType.policiers.index)
        ..writeByte(4)
        ..write(50.4762)
        ..writeByte(5)
        ..write(4.5422)
        ..writeByte(6)
        ..write('legacy')
        ..writeByte(7)
        ..write(createdAt)
        ..writeByte(8)
        ..write(24)
        ..writeByte(9)
        ..write(AlertStatus.pending.index)
        ..writeByte(10)
        ..write(['u1'])
        ..writeByte(11)
        ..write('')
        ..writeByte(12)
        ..write(createdAt);

      final reader = BinaryReaderImpl(
        Uint8List.fromList(writer.toBytes()),
        registry,
      );
      final alert = AlertAdapter().read(reader);

      expect(alert.id, 'legacy');
      expect(alert.createdAt, createdAt);
      expect(alert.lastConfirmedAt, isNull);
      expect(alert.displayAnchorAt, createdAt);
    });
  });
}

