// lib/features/map/presentation/widgets/map_alert_style.dart
//
// Présentation d'un type d'alerte sur la carte : couleur, icône, libellé et
// asset « Mars » éventuel du marqueur.
//
// Extrait de `map_screen.dart` le 30/12/2026 (audit §2.1 — palier 2). Ces
// fonctions étaient des méthodes **pures** de `_MapScreenState` (aucun accès
// à l'état ni au `BuildContext`) : elles sont désormais top-level et
// réutilisables. Comportement inchangé.

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/alert_model.dart';

/// Couleur du marqueur selon le type d'alerte.
Color alertMarkerColor(AlertType type) {
  switch (type) {
    case AlertType.barrage:
      return Colors.red;
    case AlertType.casseurs:
      return Colors.amber;
    case AlertType.danger:
      return Colors.purple;
    case AlertType.policiers:
      return Colors.blue;
    case AlertType.autopompes:
      return Colors.orange;
    case AlertType.gazLacrymogenes:
      return Colors.lime;
    case AlertType.filtre:
      return Colors.teal;
    case AlertType.panic:
      return Colors.deepOrange;
    case AlertType.dangerCollectif:
      return Colors.redAccent;
    case AlertType.density:
      return Colors.cyanAccent;
    case AlertType.autre:
      return Colors.grey;
  }
}

/// Icône du marqueur selon le type d'alerte.
IconData alertMarkerIcon(AlertType type) {
  switch (type) {
    case AlertType.barrage:
      return Icons.block;
    case AlertType.casseurs:
      return Icons.groups;
    case AlertType.danger:
      return Icons.warning_amber;
    case AlertType.policiers:
      return Icons.local_police;
    case AlertType.autopompes:
      return Icons.local_fire_department;
    case AlertType.gazLacrymogenes:
      return Icons.air;
    case AlertType.filtre:
      return Icons.filter_alt;
    case AlertType.panic:
      return Icons.add_alert;
    case AlertType.dangerCollectif:
      return Icons.campaign;
    case AlertType.density:
      return Icons.people;
    case AlertType.autre:
      return Icons.add_alert;
  }
}

/// Libellé lisible du type d'alerte (tooltip).
String alertMarkerLabel(AlertType type) {
  switch (type) {
    case AlertType.barrage:
      return 'Barrage';
    case AlertType.casseurs:
      return 'Casseurs';
    case AlertType.danger:
      return 'Danger';
    case AlertType.policiers:
      return 'Police';
    case AlertType.autopompes:
      return 'Autopompes';
    case AlertType.gazLacrymogenes:
      return 'Gaz lacrymogènes';
    case AlertType.filtre:
      return 'Filtre';
    case AlertType.panic:
      return 'Panic';
    case AlertType.dangerCollectif:
      return 'Panic collectif';
    case AlertType.density:
      return 'Densité';
    case AlertType.autre:
      return 'Autre danger';
  }
}

/// Asset SVG « Mars » (thème alien) du marqueur, ou `null` si le type
/// d'alerte n'a pas de visuel dédié (marqueur standard).
String? marsMarkerAsset(AlertType type) {
  switch (type) {
    case AlertType.policiers:
      return 'assets/mars/alien_head.svg'; // Police → tête d'alien
    case AlertType.barrage:
      return 'assets/mars/cow.svg'; // Barrage → vache
    case AlertType.autopompes:
      return 'assets/mars/spaceship.svg'; // Autopompes → vaisseau
    default:
      return null;
  }
}
