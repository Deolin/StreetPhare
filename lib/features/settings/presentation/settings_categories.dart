// lib/features/settings/presentation/settings_categories.dart
//
// Catalogue des catégories du menu Réglages de StreetPhare.
//
// L'écran Réglages était une longue liste plate de ~20 cartes : les
// utilisateurs s'y perdaient. Les sections sont désormais regroupées en
// [kSettingsCategories] (6 catégories) présentées sur l'écran d'accueil des
// réglages avec un titre + un résumé du contenu, puis détaillées sur une page
// dédiée. Chaque section unitaire doit apparaître dans exactement une
// catégorie (vérifié par test/settings_categories_test.dart).

import 'package:material_ui/material_ui.dart';

import '../../../core/i18n/app_locale.dart';

/// Identifiant de chaque section (carte) du menu Réglages.
enum SettingsSectionId {
  events,
  myIdentifier,
  language,
  lowVision,
  messageFilter,
  blockedUsers,
  theme,
  skin,
  batterySaver,
  validationRequests,
  androidChannels,
  avoidanceFilters,
  mapCache,
  transportMode,
  streetMedic,
  backgroundService,
  transitAlerts,
  appSounds,
  panicContacts,
  trustGroup,
  shareApk,
  tutorial,
  about,
  bugReport,
}

/// Identifiant des catégories du menu Réglages.
enum SettingsCategoryId {
  mapRoutes,
  appearance,
  alerts,
  messaging,
  emergency,
  appAbout,
}

/// Catégorie du menu Réglages : métadonnées d'affichage + sections liées.
class SettingsCategory {
  const SettingsCategory({
    required this.id,
    required this.icon,
    required this.color,
    required this.sections,
  });

  final SettingsCategoryId id;
  final IconData icon;
  final Color color;
  final List<SettingsSectionId> sections;
}

// ── Libellés localisés (fr / en / nl / de) ─────────────────────────────────

const Map<SettingsCategoryId, Map<AppLanguage, (String, String)>>
    _kCategoryLabels = {
  SettingsCategoryId.mapRoutes: {
    AppLanguage.fr: (
      'Carte & itinéraires',
      "Filtres d'évitement (Route Safe), cartes hors-ligne et cache",
    ),
    AppLanguage.en: (
      'Map & routes',
      'Avoidance filters (Safe Route), offline maps and cache',
    ),
    AppLanguage.nl: (
      'Kaart & routes',
      'Vermijdingsfilters (Safe Route), offline kaarten en cache',
    ),
    AppLanguage.de: (
      'Karte & Routen',
      'Umgehungsfilter (Safe Route), Offline-Karten und Cache',
    ),
  },
  SettingsCategoryId.appearance: {
    AppLanguage.fr: (
      'Apparence & accessibilité',
      'Thème, style visuel, langue, mode malvoyant',
    ),
    AppLanguage.en: (
      'Appearance & accessibility',
      'Theme, visual style, language, low-vision mode',
    ),
    AppLanguage.nl: (
      'Weergave & toegankelijkheid',
      'Thema, visuele stijl, taal, slechtziendenmodus',
    ),
    AppLanguage.de: (
      'Aussehen & Barrierefreiheit',
      'Design, visueller Stil, Sprache, Sehbehindertenmodus',
    ),
  },
  SettingsCategoryId.alerts: {
    AppLanguage.fr: (
      'Alertes & autonomie',
      'Filtres d\'alertes, mode économe, surveillance en arrière-plan, '
          'canaux Android',
    ),
    AppLanguage.en: (
      'Alerts & battery',
      'Alert filters, battery saver, background monitoring, Android channels',
    ),
    AppLanguage.nl: (
      'Meldingen & batterij',
      'Waarschuwingsfilters, energiebesparing, achtergrondbewaking, '
          'Android-kanalen',
    ),
    AppLanguage.de: (
      'Warnungen & Akku',
      'Warnungsfilter, Energiesparmodus, Hintergrundüberwachung, '
          'Android-Kanäle',
    ),
  },
  SettingsCategoryId.messaging: {
    AppLanguage.fr: (
      'Messagerie & confiance',
      'Filtre des messages, utilisateurs bloqués, groupe de confiance',
    ),
    AppLanguage.en: (
      'Messaging & trust',
      'Message filter, blocked users, trust group',
    ),
    AppLanguage.nl: (
      'Berichten & vertrouwen',
      'Berichtfilter, geblokkeerde gebruikers, vertrouwensgroep',
    ),
    AppLanguage.de: (
      'Nachrichten & Vertrauen',
      'Nachrichtenfilter, blockierte Nutzer, Vertrauensgruppe',
    ),
  },
  SettingsCategoryId.emergency: {
    AppLanguage.fr: (
      'Urgence & sécurité',
      'Contacts d\'urgence (PANIC), Street-medic',
    ),
    AppLanguage.en: (
      'Emergency & safety',
      'Emergency contacts (PANIC), Street-medic',
    ),
    AppLanguage.nl: (
      'Nood & veiligheid',
      'Noodcontacten (PANIC), Street-medic',
    ),
    AppLanguage.de: (
      'Notfall & Sicherheit',
      'Notfallkontakte (PANIC), Street-medic',
    ),
  },
  SettingsCategoryId.appAbout: {
    AppLanguage.fr: (
      'Application & aide',
      'Mon identifiant, guide, partage de l\'APK, bugs & suggestions, à propos',
    ),
    AppLanguage.en: (
      'App & help',
      'My ID, guide, share the APK, bugs & suggestions, about',
    ),
    AppLanguage.nl: (
      'App & hulp',
      'Mijn ID, gids, APK delen, bugs & suggesties, over',
    ),
    AppLanguage.de: (
      'App & Hilfe',
      'Meine ID, Anleitung, APK teilen, Fehler & Vorschläge, Über',
    ),
  },
};

const Map<AppLanguage, (String, String)> _kHomeLabels = {
  AppLanguage.fr: (
    'Réglages par catégorie',
    'Choisissez une catégorie pour accéder aux options.',
  ),
  AppLanguage.en: (
    'Settings by category',
    'Pick a category to access the options.',
  ),
  AppLanguage.nl: (
    'Instellingen per categorie',
    'Kies een categorie om de opties te openen.',
  ),
  AppLanguage.de: (
    'Einstellungen nach Kategorie',
    'Wählen Sie eine Kategorie, um die Optionen zu öffnen.',
  ),
};

/// Titre localisé d'une catégorie.
String settingsCategoryTitle(SettingsCategoryId id, AppLanguage language) =>
    _kCategoryLabels[id]![language]!.$1;

/// Résumé localisé du contenu d'une catégorie.
String settingsCategorySubtitle(SettingsCategoryId id, AppLanguage language) =>
    _kCategoryLabels[id]![language]!.$2;

/// Titre de la liste des catégories sur l'écran d'accueil des réglages.
String settingsCategoriesTitle(AppLanguage language) =>
    _kHomeLabels[language]!.$1;

/// Aide affichée sous le titre des catégories.
String settingsCategoriesHint(AppLanguage language) =>
    _kHomeLabels[language]!.$2;

// ── Catalogue des catégories ────────────────────────────────────────────────

/// Catégorie contenant [section].
///
/// Retourne `null` pour une section épinglée hors catégorie (comme
/// `SettingsSectionId.events`, affichée en tête de l'accueil).
SettingsCategory? settingsCategoryForSection(SettingsSectionId section) {
  for (final category in kSettingsCategories) {
    if (category.sections.contains(section)) return category;
  }
  return null;
}

/// Catégories du menu Réglages, dans leur ordre d'affichage sur l'accueil.
///
/// `events` n'y figure pas : l'accès « Événements » reste épinglé en tête de
/// l'écran d'accueil (accès rapide pour rejoindre une manifestation).
const List<SettingsCategory> kSettingsCategories = [
  SettingsCategory(
    id: SettingsCategoryId.mapRoutes,
    icon: Icons.map_outlined,
    color: Color(0xFF0277BD),
    sections: [
      SettingsSectionId.transportMode,
      SettingsSectionId.avoidanceFilters,
      SettingsSectionId.mapCache,
    ],
  ),
  SettingsCategory(
    id: SettingsCategoryId.appearance,
    icon: Icons.palette_outlined,
    color: Color(0xFF7B1FA2),
    sections: [
      SettingsSectionId.theme,
      SettingsSectionId.skin,
      SettingsSectionId.lowVision,
      SettingsSectionId.language,
    ],
  ),
  SettingsCategory(
    id: SettingsCategoryId.alerts,
    icon: Icons.notifications_active_outlined,
    color: Color(0xFFE65100),
    sections: [
      SettingsSectionId.batterySaver,
      SettingsSectionId.validationRequests,
      SettingsSectionId.backgroundService,
      SettingsSectionId.transitAlerts,
      SettingsSectionId.appSounds,
      SettingsSectionId.androidChannels,
    ],
  ),
  SettingsCategory(
    id: SettingsCategoryId.messaging,
    icon: Icons.forum_outlined,
    color: Color(0xFF00897B),
    sections: [
      SettingsSectionId.messageFilter,
      SettingsSectionId.blockedUsers,
      SettingsSectionId.trustGroup,
    ],
  ),
  SettingsCategory(
    id: SettingsCategoryId.emergency,
    icon: Icons.health_and_safety_outlined,
    color: Color(0xFFC62828),
    sections: [
      SettingsSectionId.panicContacts,
      SettingsSectionId.streetMedic,
    ],
  ),
  SettingsCategory(
    id: SettingsCategoryId.appAbout,
    icon: Icons.info_outline,
    color: Color(0xFF546E7A),
    sections: [
      SettingsSectionId.myIdentifier,
      SettingsSectionId.tutorial,
      SettingsSectionId.shareApk,
      SettingsSectionId.bugReport,
      SettingsSectionId.about,
    ],
  ),
];
