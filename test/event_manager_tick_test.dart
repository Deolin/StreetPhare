// test/event_manager_tick_test.dart
//
// EventManager : le ticker 1 s (countdowns / étapes éphémères) notifie
// UNIQUEMENT `EventManager.tick` — plus jamais la liste `value`. Avant, le
// ticker appelait `notifyListeners()` chaque seconde et reconstruisait toute
// la carte (`ValueListenableBuilder<List<EventModel>>` → Scaffold +
// FlutterMap + marqueurs).

import 'package:flutter_streetphare/features/events/domain/models/event_model.dart';
import 'package:flutter_streetphare/features/events/presentation/event_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final event = EventModel(
    code: 'TICK-TEST',
    title: 'Événement de test',
    startAt: DateTime.utc(2030, 1, 1),
    visibleAt: DateTime.utc(2030, 1, 1),
    routeGeoJson: '[]',
    pois: const [],
    destinationLatitude: 50.47,
    destinationLongitude: 4.55,
  );

  testWidgets('le ticker 1 s notifie `tick` mais PAS les écouteurs de `value`',
      (tester) async {
    final manager = EventManager.instance;
    manager.value = [event];

    var dataNotifications = 0;
    var ticks = 0;
    void onData() => dataNotifications++;
    void onTick() => ticks++;
    manager.addListener(onData);
    manager.tick.addListener(onTick);

    try {
      manager.start();
      await tester.pump(const Duration(seconds: 1));
      // `addPostFrameCallback` ne planifie pas de frame : on en demande un
      // pour que le callback post-frame du tick s'exécute (en production,
      // l'application planifie des frames en continu).
      tester.binding.scheduleFrame();
      await tester.pump();
    } finally {
      manager.stop();
      manager.removeListener(onData);
      manager.tick.removeListener(onTick);
      manager.value = const [];
    }

    expect(
      ticks,
      greaterThanOrEqualTo(1),
      reason: 'le tick temporel doit être émis (countdowns / étapes)',
    );
    expect(
      dataNotifications,
      0,
      reason: 'aucune notification de données sans changement de la liste',
    );
  });

  testWidgets('aucun tick tant qu\'aucun événement n\'est chargé',
      (tester) async {
    final manager = EventManager.instance;
    manager.value = const [];

    var ticks = 0;
    void onTick() => ticks++;
    manager.tick.addListener(onTick);

    try {
      manager.start();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
    } finally {
      manager.stop();
      manager.tick.removeListener(onTick);
      manager.value = const [];
    }

    expect(ticks, 0);
  });

  test('un changement de données notifie bien les écouteurs de `value`', () {
    final manager = EventManager.instance;
    addTearDown(() => manager.value = const []);

    var notifications = 0;
    void onData() => notifications++;
    manager.addListener(onData);
    addTearDown(() => manager.removeListener(onData));

    manager.value = [event];

    expect(notifications, 1);
  });
}
