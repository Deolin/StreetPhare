// lib/features/tutorial/domain/tutorial_entry.dart
//
// Modèle de données du manuel d'utilisation intégré (guide de l'application).
//
// Le manuel est structuré comme un tableau de données catégorisées :
//   Catégorie | Fonctionnalité | À quoi ça sert | Comment faire | Vigilance
//
// RÈGLE D'OR D'INTERFACE : les descriptions sont purement fonctionnelles
// et abstraites. Elles décrivent CE QUE FAIT l'outil et COMMENT s'en servir,
// jamais COMMENT il le fait techniquement. Les termes techniques sous-jacents
// (implémentation, protocoles, identifiants) sont réservés au code source.
//
// Les DONNÉES du manuel (la liste des entrées) vivent dans
// `tutorial_manual.dart` : ce fichier ne contient que le modèle.

/// Catégories de fonctionnalités affichées dans le manuel.
///
/// L'ordre de déclaration est l'ordre d'affichage des filtres : il suit le
/// parcours d'un utilisateur (découverte → navigation → alertes → sécurité →
/// coordination → réglages → dépannage).
enum TutorialCategory {
  /// Premiers pas : démarrage, écran principal, rejoindre un événement.
  priseEnMain,

  /// Fonctionnalités liées à la navigation et à la carte.
  navigation,

  /// Fonctionnalités liées aux alertes et signalements.
  alertes,

  /// Fonctionnalités liées à la sécurité personnelle.
  securite,

  /// Fonctionnalités liées à la coordination collective.
  coordination,

  /// Fonctionnalités liées aux paramètres et configurations.
  configuration,

  /// Que faire quand quelque chose ne fonctionne pas comme prévu.
  depannage,
}

extension TutorialCategoryLabel on TutorialCategory {
  String get label {
    switch (this) {
      case TutorialCategory.priseEnMain:
        return 'Prise en main';
      case TutorialCategory.navigation:
        return 'Navigation';
      case TutorialCategory.alertes:
        return 'Alertes';
      case TutorialCategory.securite:
        return 'Sécurité';
      case TutorialCategory.coordination:
        return 'Coordination';
      case TutorialCategory.configuration:
        return 'Réglages';
      case TutorialCategory.depannage:
        return 'Dépannage';
    }
  }

  /// Icône associée à la catégorie (matériel icon code point).
  String get iconName {
    switch (this) {
      case TutorialCategory.priseEnMain:
        return 'rocket_launch';
      case TutorialCategory.navigation:
        return 'map';
      case TutorialCategory.alertes:
        return 'warning';
      case TutorialCategory.securite:
        return 'shield';
      case TutorialCategory.coordination:
        return 'groups';
      case TutorialCategory.configuration:
        return 'settings';
      case TutorialCategory.depannage:
        return 'build';
    }
  }
}

/// Une entrée individuelle du manuel d'utilisation.
///
/// [category]    : catégorie fonctionnelle (Prise en main, Navigation, …).
/// [feature]     : nom court de la fonctionnalité (colonne du milieu).
/// [description] : à quoi ça sert — fonctionnel et abstrait, sans jargon.
/// [steps]       : mode opératoire, dans l'ordre (1, 2, 3…). Peut rester vide
///                 pour les entrées purement descriptives.
/// [warning]     : point de vigilance / erreur fréquente à éviter. Optionnel.
class TutorialEntry {
  const TutorialEntry({
    required this.category,
    required this.feature,
    required this.description,
    this.steps = const <String>[],
    this.warning,
  });

  final TutorialCategory category;

  /// Nom court de la fonctionnalité.
  final String feature;

  /// Description fonctionnelle destinée à l'utilisateur final.
  /// DOIT rester abstraite sur la technologie.
  final String description;

  /// Mode opératoire : les gestes à faire, dans l'ordre.
  final List<String> steps;

  /// Point de vigilance (à ne pas confondre avec [description]).
  final String? warning;
}
