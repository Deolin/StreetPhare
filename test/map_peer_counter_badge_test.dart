// test/map_peer_counter_badge_test.dart
//
// Non-régression : le badge « compteur de pairs » de la barre supérieure de la
// carte ne doit JAMAIS provoquer d'overflow (RenderFlex overflowed) — ni sur
// écran étroit, ni avec un texte agrandi (mode malvoyant), ni avec un compteur
// à plusieurs chiffres ou un libellé localisé plus long
// (« 12 appareils proches », « 12 Geräte in der Nähe », …).
//
// Le badge est le seul élément extensible de la barre (cf. `_buildTopBar` dans
// `map_screen.dart`) : son texte est `Flexible` + `TextOverflow.ellipsis`.

import 'package:flutter_streetphare/core/network/peer_counter_service.dart';
import 'package:flutter_streetphare/core/theme/streetphare_theme.dart';
import 'package:flutter_streetphare/features/map/presentation/widgets/map_markers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Monte le badge seul dans une largeur imposée (contrainte venue de la barre
/// supérieure via le `Expanded` de `_buildTopBar`).
Future<void> _pumpBadge(
  WidgetTester tester, {
  required double width,
  double textScale = 1.0,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: const Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: MapPeerCounterBadge(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Monte la barre supérieure réelle (titre « StreetPhare » + badge dans un
/// `Expanded` + bouton Réglages) dans une largeur imposée.
///
/// ⚠️ En test, la police par défaut (Ahem) rend chaque caractère carré
/// (largeur = taille de police) : les largeurs utilisées ici sont donc plus
/// généreuses qu'un écran réel — ce qui compte est la structure de la barre.
Future<void> _pumpTopBar(
  WidgetTester tester, {
  required double width,
  double textScale = 1.0,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                // Structure identique à `_buildTopBar` (map_screen.dart).
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.lightbulb, size: 18),
                          const SizedBox(width: 8),
                          Text(
                            'StreetPhare',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: StreetPhareTheme.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: MapPeerCounterBadge(),
                      ),
                    ),
                    const SizedBox(width: 40, height: 40), // bouton Réglages
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Remplit le compteur de pairs (n pairs BLE observés).
Future<void> _fillPeers(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    PeerCounterService.instance.recordPeer('sp-$i', transport: 'ble');
  }
  await tester.pump(); // applique la valeur (post-frame)
  await tester.pump(); // rebuild
}

void main() {
  setUp(() {
    PeerCounterService.instance.stop();
    PeerCounterService.instance.setLocalPeerId('sp-local');
  });

  tearDown(() {
    PeerCounterService.instance.stop();
  });

  testWidgets('badge seul : aucun overflow à 110 px', (tester) async {
    await _pumpBadge(tester, width: 110);
    await tester.pump();

    expect(tester.takeException(), isNull,
        reason: 'le badge ne doit pas déborder (RenderFlex overflowed)');
    expect(find.byType(MapPeerCounterBadge), findsOneWidget);
  });

  testWidgets('badge : texte tronqué (1 ligne + ellipsis) au lieu de déborder',
      (tester) async {
    await _pumpBadge(tester, width: 110);
    await _fillPeers(tester, 1234);

    expect(tester.takeException(), isNull);

    final text = tester.widget<Text>(
      find.descendant(
        of: find.byType(MapPeerCounterBadge),
        matching: find.byType(Text),
      ),
    );
    expect(text.maxLines, 1);
    expect(text.softWrap, isFalse);
    expect(text.overflow, TextOverflow.ellipsis);
  });

  testWidgets('barre supérieure : aucun overflow avec un compteur élevé',
      (tester) async {
    await _pumpTopBar(tester, width: 380);
    await _fillPeers(tester, 1234);

    expect(tester.takeException(), isNull,
        reason: 'la barre ne doit pas déborder (RenderFlex overflowed)');
  });

  testWidgets('aucun overflow avec un texte agrandi (mode malvoyant)',
      (tester) async {
    await _pumpBadge(tester, width: 130, textScale: 1.5);
    await _fillPeers(tester, 42);
    expect(tester.takeException(), isNull);

    await _pumpTopBar(tester, width: 480, textScale: 1.5);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
