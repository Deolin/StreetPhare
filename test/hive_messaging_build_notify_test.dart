// test/hive_messaging_build_notify_test.dart
//
// Régression « invitation à discuter » : l'ouverture de l'écran d'une
// discussion temporaire (dialogue d'invitation → « Rejoindre », ou liste des
// discussions actives) pousse une nouvelle route dont le `initState` rafraîchit
// le filtre de `HiveMessagingService`. Or le framework construit la page d'une
// route dans un `Builder` (cf. `_ModalScopeState` dans
// `flutter/lib/src/widgets/routes.dart`) : notifier le `ValueNotifier` pendant
// cette phase de build marquait comme « dirty » le
// `ValueListenableBuilder<List<HiveMessage>>` resté monté dans la route
// précédente, ce qui levait :
//
//   FlutterError (setState() or markNeedsBuild() called during build.
//   This ValueListenableBuilder<List<HiveMessage>> widget cannot be marked as
//   needing to build because the framework is already in the process of
//   building widgets.
//   The widget which was currently being built when the offending call was
//   made was: Builder)

import 'package:flutter_streetphare/features/messaging/domain/models/hive_message.dart';
import 'package:flutter_streetphare/features/messaging/presentation/hive_messaging_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Écran de discussion factice : comme `HiveMessagingScreen`, son `initState`
/// rafraîchit le filtre du service dès la construction de la route.
class _ThreadScreenStub extends StatefulWidget {
  const _ThreadScreenStub();

  @override
  State<_ThreadScreenStub> createState() => _ThreadScreenStubState();
}

class _ThreadScreenStubState extends State<_ThreadScreenStub> {
  @override
  void initState() {
    super.initState();
    HiveMessagingService.instance.refreshFilter();
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: Text('discussion')));
}

void main() {
  final service = HiveMessagingService.instance;

  testWidgets(
      'ouvrir une discussion alors que l\'écran de messagerie est déjà monté '
      'ne lève pas « setState() called during build »', (tester) async {
    // État de départ : un message est publié et l'écran de messagerie
    // (ValueListenableBuilder<List<HiveMessage>>) est monté dans la route
    // courante.
    service.value = [
      HiveMessage(
        id: 'msg-1',
        senderEphemeralId: 'abcdef123456',
        content: 'Bonjour',
        type: HiveMessageType.text,
        sentAt: DateTime.now().toUtc(),
      ),
    ];
    addTearDown(() => service.value = const []);

    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: ValueListenableBuilder<List<HiveMessage>>(
            valueListenable: service,
            builder: (_, messages, __) =>
                Text('messages: ${messages.length}'),
          ),
        ),
      ),
    );
    expect(find.text('messages: 1'), findsOneWidget);

    // « Rejoindre » : la nouvelle route est poussée, sa page est construite
    // dans le `Builder` de `_ModalScopeState` et son `initState` rafraîchit le
    // filtre pendant cette phase de build.
    navigatorKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const _ThreadScreenStub()),
    );
    await tester.pump();

    expect(
      tester.takeException(),
      isNull,
      reason: 'aucune notification ne doit survenir pendant la phase de build',
    );

    // La publication différée après le frame est bien appliquée : la liste
    // filtrée (aucun message dans `_allMessages`) remplace la valeur publiée.
    await tester.pump();
    expect(find.text('messages: 0'), findsOneWidget);
  });

  testWidgets(
      'refreshFilter n\'émet aucune notification si la liste filtrée est '
      'inchangée', (tester) async {
    service.value = const [];

    var notifications = 0;
    void onChanged() => notifications++;
    service.addListener(onChanged);
    addTearDown(() => service.removeListener(onChanged));

    // Deux rafraîchissements successifs sans nouveau message : la liste
    // filtrée est identique → aucun rebuild des écouteurs.
    service.refreshFilter();
    service.refreshFilter();

    expect(notifications, 0);
  });
}
