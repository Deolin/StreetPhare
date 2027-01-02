// test/map_smooth_ticker_test.dart
//
// Non-régression : le ticker de lissage de la carte NE DOIT PAS tourner en
// boucle à 60 fps au repos.
//
// Constat (moto g06 / T65Plus) : le ticker `_onSmoothTick` appelait
// `_mapController.move()` + la notification du marqueur à CHAQUE frame dès que
// le suivi utilisateur était actif — mesure au repos : ~50 % CPU thread UI +
// ~45 % raster (1 cœur en continu), mémoire ~500 Mo + swap, et ANR
// « Input dispatching timed out » (thread plateforme/UI fusionné).
//
// Le ticker s'arrête désormais quand la carte a rejoint sa cible, et n'est
// relancé que par un événement réel. L'hystérésis de cap garantit que le bruit
// du magnétomètre (~15 Hz) ne relance pas une frame à chaque échantillon.

import 'package:flutter_streetphare/features/map/presentation/heading_fusion.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Relance du lissage de cap (hystérésis)', () {
    test('bruit du magnétomètre (< seuil) : aucune frame relancée', () {
      // Appareil immobile : le cap fusionné oscille de quelques dixièmes de
      // degré autour du cap affiché.
      for (final noise in <double>[0.0, 0.1, 0.4, 0.9, 1.2, 1.4, -1.2]) {
        expect(
          shouldRestartHeadingSmoothing(
            displayedDeg: 120.0,
            fusedDeg: 120.0 + noise,
            followHeading: false,
            arrowVisible: true,
          ),
          isFalse,
          reason: 'bruit de $noise° ne doit pas relancer le ticker',
        );
      }
    });

    test('rotation réelle de l\'appareil : le lissage reprend', () {
      expect(
        shouldRestartHeadingSmoothing(
          displayedDeg: 120.0,
          fusedDeg: 150.0,
          followHeading: false,
          arrowVisible: true,
        ),
        isTrue,
      );
      // Passage par 0°/360° : le chemin le plus court est utilisé.
      expect(
        shouldRestartHeadingSmoothing(
          displayedDeg: 359.0,
          fusedDeg: 1.0,
          followHeading: false,
          arrowVisible: true,
        ),
        isTrue,
      );
    });

    test('flèche masquée : rien à animer', () {
      expect(
        shouldRestartHeadingSmoothing(
          displayedDeg: 120.0,
          fusedDeg: 200.0,
          followHeading: false,
          arrowVisible: false,
        ),
        isFalse,
      );
    });

    test('mode « cap » (heading-up) : hystérésis là aussi', () {
      // Bruit de capteur → pas de relance, même carte orientée au cap.
      expect(
        shouldRestartHeadingSmoothing(
          displayedDeg: 120.0,
          fusedDeg: 120.6,
          followHeading: true,
          arrowVisible: false,
        ),
        isFalse,
      );
      // Vraie rotation → relance.
      expect(
        shouldRestartHeadingSmoothing(
          displayedDeg: 120.0,
          fusedDeg: 135.0,
          followHeading: true,
          arrowVisible: false,
        ),
        isTrue,
      );
    });

    test('le seuil de relance est bien au-dessus du seuil de convergence', () {
      // Hystérésis : convergence à ~0.05° (cf. _kSmoothRotEpsilonDeg) et
      // relance seulement au-delà de 1.5° → pas de va-et-vient permanent.
      expect(kHeadingSmoothingRestartDeg, 1.5);
    });
  });
}
