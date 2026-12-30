// lib/features/map/presentation/widgets/map_event_colors.dart
//
// Couleurs distinctives des 3 événements affichés simultanément.
//
// ⚠️ Ne doivent JAMAIS utiliser l'ambre (`StreetPhareTheme.primary`) ni le
// jaune (`0xFFFFEB3B`) : ces tons sont RÉSERVÉS à la « Route Safe ».
//
// Extrait de `map_screen.dart` le 30/12/2026 (audit §2.1) pour être partagé
// entre l'écran carte, ses widgets extraits (`map_dialogs.dart`) et l'écran
// Événements (qui en avait une copie privée identique).

import 'package:material_ui/material_ui.dart' show Color;

/// Palette des événements, indexée par l'indice de l'événement.
const List<Color> kMapEventColors = [
  Color(0xFF9C27B0), // Violet
  Color(0xFF2196F3), // Bleu
  Color(0xFF4CAF50), // Vert
];
