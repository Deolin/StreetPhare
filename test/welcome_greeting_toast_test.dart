// test/welcome_greeting_toast_test.dart
//
// Toast de bienvenue : apparition, maintien 3 s, disparition puis retrait de
// l'overlay (aucun widget résiduel) ; un message vide n'affiche rien.

import 'package:flutter_streetphare/features/map/presentation/widgets/welcome_greeting_toast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Monte un écran minimal avec un bouton qui déclenche le toast.
Future<void> _pumpHost(
  WidgetTester tester, {
  required String message,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () =>
                  showWelcomeGreetingToast(context, message: message),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('le message s\'affiche puis disparaît après 3 secondes',
      (tester) async {
    await _pumpHost(tester, message: 'Coucou 👋');

    await tester.tap(find.text('go'));
    await tester.pump(); // insertion dans l'overlay
    await tester.pump(const Duration(milliseconds: 300)); // fondu d'entrée

    expect(find.text('Coucou 👋'), findsOneWidget);

    // Toujours visible juste avant l'échéance des 3 s.
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Coucou 👋'), findsOneWidget);

    // Après 3 s : fondu inverse puis retrait de l'overlay.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text('Coucou 👋'), findsNothing);
    expect(find.byType(WelcomeGreetingToast), findsNothing);
  });

  testWidgets('un message vide n\'affiche aucun toast', (tester) async {
    await _pumpHost(tester, message: '   ');

    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();

    expect(find.byType(WelcomeGreetingToast), findsNothing);
  });
}
