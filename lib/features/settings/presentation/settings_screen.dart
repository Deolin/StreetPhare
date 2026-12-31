// lib/features/settings/presentation/settings_screen.dart
//
// Page "Paramètres" de StreetPhare — v2.3 (menu catégorisé)
//
// L'écran d'accueil présente un accès rapide « Événements » puis les
// CATÉGORIES de réglages (voir `settings_categories.dart`) ; chaque catégorie
// ouvre une page dédiée regroupant ses sections :
//   • Carte & itinéraires ........ filtres d'évitement, cartes & cache
//   • Apparence & accessibilité .. thème, skin, malvoyant, langue
//   • Alertes & autonomie ........ mode économe, service arrière-plan, canaux
//   • Messagerie & confiance ..... filtre des messages, bloqués, groupe
//   • Urgence & sécurité ......... contacts PANIC, Street-medic
//   • Application & aide ......... identifiant, tutoriel, partage APK,
//                                  bug report, à propos
//
// Auparavant, les ~20 sections étaient empilées dans un seul écran : les
// utilisateurs s'y perdaient.

import 'dart:async';

import 'package:app_settings/app_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/i18n/app_locale.dart';
import '../../../core/network/peer_counter_service.dart';
import '../../../core/theme/app_skin.dart';
import '../../../core/theme/skin_controller.dart';
import '../../../core/theme/skins/mars_background.dart';
import '../../../core/theme/streetphare_theme.dart';
import '../../../core/theme/theme_controller.dart';
import '../../../core/utils/app_version.dart';
import '../../../l10n/app_localizations.dart';
import '../../../network/bootstrap.dart';
import '../../../services/app_share_service.dart';
import '../../../services/background_surveillance.dart';
import '../../../services/emergency_wipe_service.dart';
import '../../../services/github_update_service.dart';
import '../../../services/notification_service.dart';
import '../../../services/permission_service.dart';
import '../../../services/streetphare_foreground_task.dart';
import '../../../services/version_check_service.dart';
import '../../bug_report/presentation/bug_report_fab.dart';
import '../../events/presentation/events_screen.dart';
import '../../messaging/data/hive_block_service.dart';
import '../../routing/data/avoidance_filter_store.dart';
import '../../routing/domain/models/avoidance_filters.dart';
import '../../streetmedic/presentation/streetmedic_authorization_section.dart';
import '../../trust_group/presentation/trust_group_screen.dart';
import '../../tutorial/presentation/tutorial_screen.dart';
import '../data/app_preferences_store.dart';
import '../data/panic_contact.dart';
import '../data/panic_contact_store.dart';
import 'settings_categories.dart';

// ============================================================================
// SettingsScreen
// ============================================================================

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    this.openCategory,
    this.highlightSection,
  });

  /// Raccourci direct : ouvre directement la page de cette catégorie au lieu
  /// de l'accueil « catégories » (ex : dialogue « Aucun contact d'urgence »
  /// → catégorie Urgence & sécurité).
  final SettingsCategoryId? openCategory;

  /// Section à mettre en surbrillance (clignotement) à l'ouverture, pour
  /// montrer précisément l'option concernée à l'utilisateur.
  final SettingsSectionId? highlightSection;

  /// Ouvre les Paramètres directement sur la bonne section (raccourci
  /// contextuel depuis un dialogue / une alerte).
  ///
  /// La catégorie est déduite de [section] via [settingsCategoryForSection]
  /// (ou fournie explicitement via [category]). Pour une section épinglée
  /// hors catégorie (ex : `events`), l'accueil est ouvert avec la
  /// surbrillance sur cette section.
  static Future<void> openAt(
    BuildContext context, {
    SettingsSectionId? section,
    SettingsCategoryId? category,
  }) {
    final targetCategory = category ??
        (section != null ? settingsCategoryForSection(section)?.id : null);
    return Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          openCategory: targetCategory,
          highlightSection: section,
        ),
      ),
    );
  }

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  @override
  Widget build(BuildContext context) {
    // Raccourci direct vers une catégorie : on affiche directement sa page
    // (le bouton retour ramène à l'écran d'origine — carte, dialogue…).
    final openCategoryId = widget.openCategory;
    if (openCategoryId != null) {
      final category = kSettingsCategories.firstWhere(
        (c) => c.id == openCategoryId,
        orElse: () => kSettingsCategories.first,
      );
      return _SettingsCategoryScreen(
        category: category,
        highlightSection: widget.highlightSection,
      );
    }

    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Scaffold(
      appBar: AppBar(
        title: ValueListenableBuilder<AppLanguage>(
          valueListenable: AppLocale.instance,
          builder: (context, _, child) => Text(
            lookupAppLocalizations(AppLocale.instance.value.locale)
                .settingsTitle,
            style: TextStyle(color: onSurface, fontWeight: FontWeight.w600),
          ),
        ),
        backgroundColor: Theme.of(context).colorScheme.surface,
        iconTheme: IconThemeData(color: onSurface),
      ),
      body: MarsBackground(
        child: ValueListenableBuilder<AppLanguage>(
          valueListenable: AppLocale.instance,
          builder: (context, language, child) {
            final s = lookupAppLocalizations(AppLocale.instance.value.locale);
            final eventsSection = _EventsSection(strings: s);
            return _SettingsScrollView(
              children: [
                // Accès rapide conservé en tête : rejoindre une manifestation.
                // Surbrillance si l'utilisateur arrive ici par un raccourci
                // ciblant cette section (ex : alerte « aucun événement »).
                if (widget.highlightSection == SettingsSectionId.events)
                  _BlinkingSectionHighlight(child: eventsSection)
                else
                  eventsSection,
                // Index des catégories : chaque catégorie ouvre sa propre page
                // (l'empilement de toutes les sections était illisible).
                _HomeCategoriesHeader(language: language),
                for (final category in kSettingsCategories)
                  _CategoryTile(category: category, language: language),
                const SizedBox(height: 12),
              ],
            );
          },
        ),
      ),
    );
  }
}

// ============================================================================
// Menu par catégories — accueil + pages de catégorie
// ============================================================================

/// Conteneur défilant commun aux écrans Réglages (barre de défilement
/// toujours visible, fond géré par l'appelant).
class _SettingsScrollView extends StatefulWidget {
  const _SettingsScrollView({required this.children});
  final List<Widget> children;

  @override
  State<_SettingsScrollView> createState() => _SettingsScrollViewState();
}

class _SettingsScrollViewState extends State<_SettingsScrollView> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scrollbar(
      controller: _controller,
      thumbVisibility: true,
      child: SingleChildScrollView(
        controller: _controller,
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(children: widget.children),
      ),
    );
  }
}

/// En-tête de l'accueil : titre + aide (« Réglages par catégorie »).
class _HomeCategoriesHeader extends StatelessWidget {
  const _HomeCategoriesHeader({required this.language});
  final AppLanguage language;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Row(
        children: [
          Icon(
            Icons.category_outlined,
            color: StreetPhareTheme.primary,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  settingsCategoriesTitle(language),
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  settingsCategoriesHint(language),
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Carte d'une catégorie sur l'écran d'accueil des réglages.
class _CategoryTile extends StatelessWidget {
  const _CategoryTile({required this.category, required this.language});

  final SettingsCategory category;
  final AppLanguage language;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: category.color.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(category.icon, color: category.color, size: 24),
        ),
        title: Text(
          settingsCategoryTitle(category.id, language),
          style: TextStyle(
            color: onSurface,
            fontWeight: FontWeight.w600,
            fontSize: 15,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            settingsCategorySubtitle(category.id, language),
            style: TextStyle(
              color: onSurface.withValues(alpha: 0.65),
              fontSize: 12,
              height: 1.3,
            ),
          ),
        ),
        trailing:
            Icon(Icons.chevron_right, color: onSurface.withValues(alpha: 0.4)),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => _SettingsCategoryScreen(category: category),
          ),
        ),
      ),
    );
  }
}

/// Page d'une catégorie : rappel du contexte + sections la composant.
class _SettingsCategoryScreen extends StatelessWidget {
  const _SettingsCategoryScreen({
    required this.category,
    this.highlightSection,
  });
  final SettingsCategory category;

  /// Section à faire clignoter à l'ouverture (raccourci direct depuis un
  /// dialogue/une alerte) pour montrer où se trouve l'option.
  final SettingsSectionId? highlightSection;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Scaffold(
      appBar: AppBar(
        title: ValueListenableBuilder<AppLanguage>(
          valueListenable: AppLocale.instance,
          builder: (context, language, _) => Text(
            settingsCategoryTitle(category.id, language),
            style: TextStyle(color: onSurface, fontWeight: FontWeight.w600),
          ),
        ),
        backgroundColor: Theme.of(context).colorScheme.surface,
        iconTheme: IconThemeData(color: onSurface),
      ),
      body: MarsBackground(
        child: ValueListenableBuilder<AppLanguage>(
          valueListenable: AppLocale.instance,
          builder: (context, language, _) {
            final s = lookupAppLocalizations(AppLocale.instance.value.locale);
            return _SettingsScrollView(
              children: [
                _CategoryHeader(category: category, language: language),
                for (final id in category.sections)
                  for (final w in _sectionWidgetsFor(id, s))
                    if (highlightSection == id)
                      _BlinkingSectionHighlight(child: w)
                    else
                      w,
                const SizedBox(height: 16),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Surbrillance clignotante autour d'une section de réglages : entoure la
/// carte ciblée d'un halo coloré qui pulse quelques secondes, puis laisse un
/// fin liseré pour situer l'option. Purement visuel (IgnorePointer).
class _BlinkingSectionHighlight extends StatefulWidget {
  const _BlinkingSectionHighlight({required this.child});
  final Widget child;

  @override
  State<_BlinkingSectionHighlight> createState() =>
      _BlinkingSectionHighlightState();
}

class _BlinkingSectionHighlightState extends State<_BlinkingSectionHighlight>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );

  /// Durée totale du clignotement avant de laisser un simple liseré.
  static const Duration _blinkDuration = Duration(seconds: 3);

  Timer? _stopTimer;

  @override
  void initState() {
    super.initState();
    _controller.repeat(reverse: true);
    _stopTimer = Timer(_blinkDuration, () {
      if (mounted) {
        _controller.stop();
        _controller.value = 0;
      }
    });
  }

  @override
  void dispose() {
    _stopTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                final t = _controller.value; // 0..1
                final color = StreetPhareTheme.primary;
                // Marge identique au `_Card` (horizontal 12, vertical 6) pour
                // que le halo épouse la carte.
                return Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: color.withValues(alpha: 0.25 + 0.75 * t),
                        width: 3,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: color.withValues(alpha: 0.5 * t),
                          blurRadius: 18,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// Bandeau d'introduction d'une page de catégorie (icône + résumé).
class _CategoryHeader extends StatelessWidget {
  const _CategoryHeader({required this.category, required this.language});
  final SettingsCategory category;
  final AppLanguage language;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: category.color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(category.icon, color: category.color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              settingsCategorySubtitle(category.id, language),
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.7),
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Construit les widgets de section correspondant à [id].
List<Widget> _sectionWidgetsFor(SettingsSectionId id, AppLocalizations s) {
  switch (id) {
    case SettingsSectionId.events:
      return [_EventsSection(strings: s)];
    case SettingsSectionId.myIdentifier:
      return const [_MyIdentifierSection()];
    case SettingsSectionId.language:
      return [_LanguageSection(strings: s)];
    case SettingsSectionId.lowVision:
      return [_LowVisionSection(strings: s)];
    case SettingsSectionId.messageFilter:
      return [_MessageFilterSection(strings: s)];
    case SettingsSectionId.blockedUsers:
      return [_BlockedUsersSection(strings: s)];
    case SettingsSectionId.theme:
      return [_ThemeSection(strings: s)];
    case SettingsSectionId.skin:
      return [_SkinSection(strings: s)];
    case SettingsSectionId.batterySaver:
      return [_BatterySaverSection(strings: s)];
    case SettingsSectionId.validationRequests:
      return [_ValidationRequestsSection(strings: s)];
    case SettingsSectionId.androidChannels:
      return [_AndroidNotificationSection(strings: s)];
    case SettingsSectionId.avoidanceFilters:
      return [_AvoidanceFiltersSection(strings: s)];
    case SettingsSectionId.mapCache:
      return [_MapCacheSection(strings: s)];
    case SettingsSectionId.transportMode:
      return const [_TransportModeSection()];
    case SettingsSectionId.streetMedic:
      return const [_StreetMedicSection()];
    case SettingsSectionId.backgroundService:
      return [_BackgroundServiceSection(strings: s)];
    case SettingsSectionId.transitAlerts:
      return const [_TransitAlertsSection()];
    case SettingsSectionId.appSounds:
      return const [_AppSoundsSection()];
    case SettingsSectionId.panicContacts:
      return [_PanicContactsSection(strings: s)];
    case SettingsSectionId.trustGroup:
      return const [_TrustGroupSection()];
    case SettingsSectionId.shareApk:
      return [_ShareApkSection(strings: s)];
    case SettingsSectionId.tutorial:
      return [_TutorialSection(strings: s)];
    case SettingsSectionId.about:
      return [_AboutSection(strings: s)];
    case SettingsSectionId.bugReport:
      return [_BugReportSection(strings: s)];
  }
}

// ============================================================================
// [1] Section ÉVÉNEMENTS (EN TÊTE DE LISTE)
// ============================================================================

class _EventsSection extends StatelessWidget {
  const _EventsSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ListTile(
        leading: Icon(Icons.event, color: StreetPhareTheme.primary, size: 26),
        title: Text(
          strings.eventsTitle,
          style: TextStyle(
              color: onSurface, fontWeight: FontWeight.w600, fontSize: 16),
        ),
        subtitle: Text(
          strings.eventsJoin,
          style: TextStyle(
            color: onSurface.withValues(alpha: 0.65),
            fontSize: 12,
          ),
        ),
        trailing: Icon(
          Icons.chevron_right,
          color: onSurface.withValues(alpha: 0.4),
        ),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const EventsScreen()),
        ),
      ),
    );
  }
}

// ============================================================================
// [1a] Section MON IDENTIFIANT (à transmettre à un administrateur)
// ============================================================================

class _MyIdentifierSection extends StatefulWidget {
  const _MyIdentifierSection();

  @override
  State<_MyIdentifierSection> createState() => _MyIdentifierSectionState();
}

class _MyIdentifierSectionState extends State<_MyIdentifierSection> {
  String? _localId;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadLocalId();
  }

  Future<void> _loadLocalId() async {
    String? id;
    try {
      // 1. Identifiant canonique déjà chargé par le réseau (source de vérité).
      id = PeerCounterService.instance.localPeerId;
      // 2. Repli : lit (ou génère) l'identifiant stable persisté sur l'appareil.
      id ??= await loadOrCreateStablePeerId();
    } catch (_) {
      id = null;
    }
    if (!mounted) return;
    setState(() {
      _localId = id;
      _loading = false;
    });
  }

  Future<void> _copyId() async {
    final id = _localId;
    if (id == null || id.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: id));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Identifiant copié dans le presse-papiers.'),
        backgroundColor: StreetPhareTheme.primary,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _shareId() async {
    final id = _localId;
    if (id == null || id.isEmpty) return;
    try {
      await SharePlus.instance.share(
        ShareParams(
          subject: 'Mon identifiant StreetPhare',
          text: 'Voici mon identifiant StreetPhare : $id',
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Impossible d\'ouvrir la feuille de partage.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final hasId = _localId != null && _localId!.isNotEmpty;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionHeader(
            icon: Icons.badge_outlined,
            title: 'Mon identifiant',
            color: Color(0xFF00897B),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 30),
            child: Text(
              'Transmettez cet identifiant à un administrateur pour être '
              'validé en tant qu\'éclaireur (signalements confirmés '
              'instantanément).',
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.65),
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(height: 10),
          if (_loading || !hasId)
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: Text(
                _loading ? 'Chargement…' : 'Identifiant indisponible.',
                style: TextStyle(
                  color: onSurface.withValues(alpha: 0.5),
                  fontSize: 13,
                  fontStyle: FontStyle.italic,
                ),
              ),
            )
          else
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF00897B).withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: const Color(0xFF00897B).withValues(alpha: 0.3),
                ),
              ),
              child: SelectableText(
                _localId!,
                style: TextStyle(
                  color: onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: hasId ? _copyId : null,
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Copier'),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Color(0xFF00897B)),
                    foregroundColor: const Color(0xFF00897B),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: hasId ? _shareId : null,
                  icon: const Icon(Icons.share, size: 16),
                  label: const Text('Partager'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00897B),
                    foregroundColor: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// [1b] Section CHOIX DE LA LANGUE
// ============================================================================

class _LanguageSection extends StatelessWidget {
  const _LanguageSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SectionHeader(
            icon: Icons.language,
            title: strings.languageSectionTitle,
            color: const Color(0xFF00897B),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 30),
            child: Text(
              strings.languageSectionDescription,
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.65),
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 30),
            child: DropdownButtonFormField<AppLanguage>(
              initialValue: AppLocale.instance.value,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
              ),
              dropdownColor: Theme.of(context).colorScheme.surface,
              style: TextStyle(color: onSurface, fontSize: 14),
              items: AppLanguage.values.map((lang) {
                return DropdownMenuItem(
                  value: lang,
                  child: Row(
                    children: [
                      Text(lang.flag, style: const TextStyle(fontSize: 20)),
                      const SizedBox(width: 12),
                      Text(lang.code.toUpperCase() == 'FR'
                          ? 'Français'
                          : lang.code.toUpperCase() == 'EN'
                              ? 'English'
                              : lang.code.toUpperCase() == 'NL'
                                  ? 'Nederlands'
                                  : 'Deutsch'),
                    ],
                  ),
                );
              }).toList(),
              onChanged: (lang) {
                if (lang != null) {
                  AppLocale.instance.setLanguage(lang);
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// [2] Section MODE MALVOYANT / ACCESSIBILITÉ
// ============================================================================

class _LowVisionSection extends StatelessWidget {
  const _LowVisionSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppPreferences>(
        valueListenable: AppPreferencesStore.instance,
        builder: (context, prefs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.accessibility_new,
                title: strings.lowVisionTitle,
                color: const Color(0xFF7B1FA2),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  strings.lowVisionDescription,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                title: Text(
                  prefs.lowVisionMode
                      ? strings.lowVisionEnabled
                      : strings.lowVisionDisabled,
                  style: TextStyle(color: onSurface, fontSize: 14),
                ),
                subtitle: Text(
                  prefs.lowVisionMode
                      ? strings.lowVisionStatusEnabled
                      : strings.lowVisionStatusDisabled,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
                value: prefs.lowVisionMode,
                onChanged: (v) {
                  AppPreferencesStore.instance.setLowVisionMode(v);
                  // Forcer immédiatement le TextScaler à 1.5x si activé.
                  if (v) {
                    AppPreferencesStore.instance.setTextScaleFactor(1.5);
                  }
                },
                activeThumbColor: const Color(0xFF7B1FA2),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  children: [
                    const Icon(Icons.text_fields,
                        size: 20, color: Color(0xFF7B1FA2)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Slider(
                        value: prefs.textScaleFactor,
                        min: 1.0,
                        max: 2.0,
                        divisions: 10,
                        activeColor: const Color(0xFF7B1FA2),
                        label: '${prefs.textScaleFactor.toStringAsFixed(1)}×',
                        onChanged: (v) =>
                            AppPreferencesStore.instance.setTextScaleFactor(v),
                      ),
                    ),
                    SizedBox(
                      width: 44,
                      child: Text(
                        '${prefs.textScaleFactor.toStringAsFixed(1)}×',
                        style: TextStyle(
                          color: onSurface,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// [3] Section MESSAGERIE HIVE P2P — FILTRE
// ============================================================================

class _MessageFilterSection extends StatelessWidget {
  const _MessageFilterSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppPreferences>(
        valueListenable: AppPreferencesStore.instance,
        builder: (context, prefs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.forum_outlined,
                title: strings.messageFilterTitle,
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  strings.messageFilterDescription,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              RadioGroup<MessageFilter>(
                groupValue: prefs.messageFilter,
                onChanged: (v) {
                  if (v == null) return;
                  AppPreferencesStore.instance.setMessageFilter(v);
                },
                child: Column(
                  children: [
                    for (final f in MessageFilter.values)
                      RadioListTile<MessageFilter>(
                        value: f,
                        title: Text(
                          f.label,
                          style: TextStyle(color: onSurface, fontSize: 13),
                        ),
                        subtitle: Text(
                          f.description,
                          style: TextStyle(
                            color: onSurface.withValues(alpha: 0.6),
                            fontSize: 11,
                          ),
                        ),
                        activeColor: StreetPhareTheme.primary,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// [4] Section THEME
// ============================================================================

class _ThemeSection extends StatelessWidget {
  const _ThemeSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppThemeMode>(
        valueListenable: ThemeController.instance,
        builder: (context, current, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.palette_outlined,
                title: strings.themeSectionTitle,
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  strings.themeDescription,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: onSurface.withValues(alpha: 0.65)),
                ),
              ),
              const SizedBox(height: 8),
              RadioGroup<AppThemeMode>(
                groupValue: current,
                onChanged: (v) {
                  if (v == null) return;
                  ThemeController.instance.setMode(v);
                },
                child: Column(
                  children: [
                    for (final mode in AppThemeMode.values)
                      RadioListTile<AppThemeMode>(
                        value: mode,
                        title: Text(
                          mode.label,
                          style: TextStyle(color: onSurface, fontSize: 14),
                        ),
                        subtitle: Text(
                          mode.subtitle,
                          style: TextStyle(
                            color: onSurface.withValues(alpha: 0.6),
                            fontSize: 12,
                          ),
                        ),
                        activeColor: StreetPhareTheme.primary,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// [4bis] Section SKIN (profil visuel)
// ============================================================================

class _SkinSection extends StatelessWidget {
  const _SkinSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppSkin>(
        valueListenable: SkinController.instance,
        builder: (context, current, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.palette,
                title: strings.skinSectionTitle,
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  strings.skinDescription,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: onSurface.withValues(alpha: 0.65)),
                ),
              ),
              const SizedBox(height: 8),
              RadioGroup<AppSkin>(
                groupValue: current,
                onChanged: (v) {
                  if (v == null) return;
                  SkinController.instance.setSkin(v);
                },
                child: Column(
                  children: [
                    for (final skin in AppSkin.values)
                      RadioListTile<AppSkin>(
                        value: skin,
                        title: Text(
                          skin.label,
                          style: TextStyle(color: onSurface, fontSize: 14),
                        ),
                        subtitle: Text(
                          skin.subtitle,
                          style: TextStyle(
                            color: onSurface.withValues(alpha: 0.6),
                            fontSize: 12,
                          ),
                        ),
                        activeColor: StreetPhareTheme.primary,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// [5b] Section DEMANDES DE CONFIRMATION (participation active)
// ============================================================================

/// Permet de couper la participation active : plus aucune demande de
/// confirmation de signalement (ni feuille de validation, ni notification),
/// l'utilisateur reste un simple récepteur des signalements.
class _ValidationRequestsSection extends StatelessWidget {
  const _ValidationRequestsSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppPreferences>(
        valueListenable: AppPreferencesStore.instance,
        builder: (context, prefs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.how_to_vote_outlined,
                title: strings.validationRequestsTitle,
                color: const Color(0xFFE65100),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  strings.validationRequestsDescription,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                title: Text(
                  prefs.receiveValidationRequests
                      ? strings.validationRequestsEnabledLabel
                      : strings.validationRequestsDisabledLabel,
                  style: TextStyle(color: onSurface, fontSize: 14),
                ),
                subtitle: Text(
                  prefs.receiveValidationRequests
                      ? strings.validationRequestsStatusEnabled
                      : strings.validationRequestsStatusDisabled,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
                value: prefs.receiveValidationRequests,
                onChanged: (v) => AppPreferencesStore.instance
                    .setReceiveValidationRequests(v),
                activeThumbColor: const Color(0xFFE65100),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// [5] Section MODE ÉCONOME + NOTIFICATIONS
// ============================================================================

class _BatterySaverSection extends StatelessWidget {
  const _BatterySaverSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppPreferences>(
        valueListenable: AppPreferencesStore.instance,
        builder: (context, prefs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.battery_saver_outlined,
                title: strings.batterySaverTitle,
                color: const Color(0xFF388E3C),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  strings.batterySaverDescription,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                title: Text(
                  prefs.batterySaverEnabled
                      ? strings.batterySaverEnabledLabel
                      : strings.batterySaverDisabledLabel,
                  style: TextStyle(color: onSurface, fontSize: 14),
                ),
                subtitle: Text(
                  prefs.batterySaverEnabled
                      ? strings.batterySaverStatusEnabled
                      : strings.batterySaverStatusDisabled,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
                value: prefs.batterySaverEnabled,
                onChanged: (v) =>
                    AppPreferencesStore.instance.setBatterySaver(v),
                activeThumbColor: const Color(0xFF388E3C),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
              const Divider(height: 20),
              _SectionHeader(
                icon: Icons.notifications_outlined,
                title: strings.backgroundAlertsTitle,
              ),
              const SizedBox(height: 8),
              RadioGroup<NotificationFilter>(
                groupValue: prefs.notificationFilter,
                onChanged: (v) {
                  if (v == null) return;
                  AppPreferencesStore.instance.setNotificationFilter(v);
                },
                child: Column(
                  children: [
                    for (final filter in NotificationFilter.values)
                      RadioListTile<NotificationFilter>(
                        value: filter,
                        title: Text(
                          filter.label,
                          style: TextStyle(color: onSurface, fontSize: 13),
                        ),
                        subtitle: Text(
                          filter.description,
                          style: TextStyle(
                            color: onSurface.withValues(alpha: 0.6),
                            fontSize: 11,
                          ),
                        ),
                        activeColor: StreetPhareTheme.primary,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// [5c] Section MODE DE DÉPLACEMENT PAR DÉFAUT (navigation directe)
// ============================================================================

class _TransportModeSection extends StatelessWidget {
  const _TransportModeSection();

  /// Valeur sentinelle UI pour « demander à chaque fois » (null en stockage).
  static const String _askValue = 'ask';

  static const List<({String value, String label, IconData icon})> _options = [
    (
      value: _askValue,
      label: 'Demander à chaque fois',
      icon: Icons.help_outline,
    ),
    (value: 'pedestrian', label: 'Piéton', icon: Icons.directions_walk),
    (value: 'car', label: 'Voiture', icon: Icons.directions_car),
    (
      value: 'transit',
      label: 'Transports en commun',
      icon: Icons.directions_bus,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppPreferences>(
        valueListenable: AppPreferencesStore.instance,
        builder: (context, prefs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionHeader(
                icon: Icons.alt_route,
                title: 'Mode de déplacement par défaut',
                color: Color(0xFF0277BD),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  'Avec un mode défini, la navigation démarre directement '
                  'sans demander le mode à chaque itinéraire — pratique pour '
                  'enchaîner plusieurs trajets l\'un après l\'autre. '
                  '« Demander à chaque fois » affiche la fenêtre de choix.',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              RadioGroup<String>(
                groupValue: prefs.defaultTransportMode ?? _askValue,
                onChanged: (v) {
                  if (v == null) return;
                  AppPreferencesStore.instance
                      .setDefaultTransportMode(v == _askValue ? null : v);
                },
                child: Column(
                  children: [
                    for (final o in _options)
                      RadioListTile<String>(
                        value: o.value,
                        title: Row(
                          children: [
                            Icon(
                              o.icon,
                              size: 18,
                              color: onSurface.withValues(alpha: 0.75),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                o.label,
                                style: TextStyle(
                                  color: onSurface,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ],
                        ),
                        activeColor: StreetPhareTheme.primary,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// [6] Section FILTRES D'ÉVITEMENT
// ============================================================================

class _AvoidanceFiltersSection extends StatelessWidget {
  const _AvoidanceFiltersSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AvoidanceFilters>(
        valueListenable: AvoidanceFilterStore.instance,
        builder: (context, filters, _) {
          final masterValue = filters.allEnabled
              ? true
              : filters.allDisabled
                  ? false
                  : null; // État mixte → null.

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.shield,
                title: strings.avoidanceFiltersTitle,
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  strings.avoidanceFiltersDescription,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              // ── Switch Maître ────────────────────────────────────
              SwitchListTile(
                title: Text(
                  'Tout activer / désactiver',
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  'Active ou désactive tous les filtres d\'évitement d\'un seul geste.',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
                value: masterValue ?? false,
                activeThumbColor: StreetPhareTheme.primary,
                contentPadding: EdgeInsets.zero,
                dense: true,
                onChanged: (v) {
                  // Active/désactive TOUS les sous-filtres.
                  AvoidanceFilterStore.instance.update(
                    filters.copyWith(
                      avoidBarrages: v,
                      avoidNasses: v,
                      avoidControles: v,
                      avoidAccidents: v,
                      avoidRassemblements: v,
                      avoidAutres: v,
                      masterSwitch: v,
                    ),
                  );
                },
              ),
              Divider(height: 1, color: StreetPhareTheme.textSecondary),
              _AvoidanceTile(
                title: strings.avoidBarragesTitle,
                subtitle: strings.avoidBarragesSubtitle,
                value: filters.avoidBarrages,
                onChanged: (v) {
                  final updated = filters.copyWith(avoidBarrages: v);
                  AvoidanceFilterStore.instance.update(updated);
                },
              ),
              _AvoidanceTile(
                title: strings.avoidNassesTitle,
                subtitle: strings.avoidNassesSubtitle,
                value: filters.avoidNasses,
                onChanged: (v) {
                  final updated = filters.copyWith(avoidNasses: v);
                  AvoidanceFilterStore.instance.update(updated);
                },
              ),
              _AvoidanceTile(
                title: strings.avoidControlesTitle,
                subtitle: strings.avoidControlesSubtitle,
                value: filters.avoidControles,
                onChanged: (v) {
                  final updated = filters.copyWith(avoidControles: v);
                  AvoidanceFilterStore.instance.update(updated);
                },
              ),
              _AvoidanceTile(
                title: strings.avoidAccidentsTitle,
                subtitle: strings.avoidAccidentsSubtitle,
                value: filters.avoidAccidents,
                onChanged: (v) {
                  final updated = filters.copyWith(avoidAccidents: v);
                  AvoidanceFilterStore.instance.update(updated);
                },
              ),
              _AvoidanceTile(
                title: strings.avoidRassemblementsTitle,
                subtitle: strings.avoidRassemblementsSubtitle,
                value: filters.avoidRassemblements,
                onChanged: (v) {
                  final updated = filters.copyWith(avoidRassemblements: v);
                  AvoidanceFilterStore.instance.update(updated);
                },
              ),
              _AvoidanceTile(
                title: strings.avoidAutresTitle,
                subtitle: strings.avoidAutresSubtitle,
                value: filters.avoidAutres,
                onChanged: (v) {
                  final updated = filters.copyWith(avoidAutres: v);
                  AvoidanceFilterStore.instance.update(updated);
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

class _AvoidanceTile extends StatelessWidget {
  const _AvoidanceTile({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return SwitchListTile(
      title: Text(title, style: TextStyle(color: onSurface, fontSize: 14)),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          color: onSurface.withValues(alpha: 0.6),
          fontSize: 12,
        ),
      ),
      value: value,
      onChanged: onChanged,
      activeThumbColor: StreetPhareTheme.primary,
      contentPadding: EdgeInsets.zero,
      dense: true,
    );
  }
}

class _StreetMedicSection extends StatelessWidget {
  const _StreetMedicSection();

  @override
  Widget build(BuildContext context) {
    return const _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SectionHeader(
            icon: Icons.medical_services,
            title: 'Street-medic',
            color: Color(0xFFD32F2F),
          ),
          SizedBox(height: 4),
          StreetMedicAuthorizationSection(),
        ],
      ),
    );
  }
}

// ============================================================================
// [7] Section CARTES & CACHE
// ============================================================================

class _MapCacheSection extends StatelessWidget {
  const _MapCacheSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppPreferences>(
        valueListenable: AppPreferencesStore.instance,
        builder: (context, prefs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.map_outlined,
                title: strings.mapCacheTitle,
                color: const Color(0xFF0277BD),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  '${strings.mapCacheDescription} (${prefs.mapCacheMaxAgeDays} ${strings.mapCacheDays})',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              // Sélecteur durée cache
              Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 30),
                    child: Text(
                      strings.mapCacheRetentionLabel,
                      style: TextStyle(color: onSurface, fontSize: 13),
                    ),
                  ),
                  DropdownButton<int>(
                    value: prefs.mapCacheMaxAgeDays,
                    dropdownColor: Theme.of(context).colorScheme.surface,
                    style: TextStyle(color: onSurface, fontSize: 13),
                    items: const [7, 14, 30]
                        .map((v) => DropdownMenuItem(
                            value: v,
                            child: Text('$v ${strings.mapCacheDays}')))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) {
                        AppPreferencesStore.instance.setMapCacheMaxAgeDays(v);
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Bouton "Forcer la mise à jour"
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 30),
                  child: OutlinedButton.icon(
                    onPressed: () => _forceMapUpdate(context),
                    icon: const Icon(Icons.refresh,
                        size: 18, color: Color(0xFF0277BD)),
                    label: Text(
                      strings.mapCacheForceUpdate,
                      style: const TextStyle(
                          color: Color(0xFF0277BD), fontSize: 13),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Color(0xFF0277BD)),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _forceMapUpdate(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.refresh, color: Colors.white),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                strings.mapCacheCleaned,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF0277BD),
        duration: const Duration(seconds: 4),
        behavior: SnackBarBehavior.floating,
      ),
    );
    AppPreferencesStore.instance.setMapCacheMaxAgeDays(
      AppPreferencesStore.instance.value.mapCacheMaxAgeDays,
    );
  }
}

// ============================================================================
// [8] Section SERVICE ARRIÈRE-PLAN
// ============================================================================

class _BackgroundServiceSection extends StatefulWidget {
  const _BackgroundServiceSection({required this.strings});
  final AppLocalizations strings;

  @override
  State<_BackgroundServiceSection> createState() =>
      _BackgroundServiceSectionState();
}

class _BackgroundServiceSectionState extends State<_BackgroundServiceSection> {
  bool _serviceActive = false;

  @override
  void initState() {
    super.initState();
    // Reflète l'état réel du service (ex: service relancé au boot).
    _syncServiceState();
  }

  Future<void> _syncServiceState() async {
    final running = await StreetPhareForegroundTask.isRunning;
    if (mounted && running != _serviceActive) {
      setState(() => _serviceActive = running);
    }
  }

  Future<void> _toggleService() async {
    if (_serviceActive) {
      // Désactiver
      try {
        await StreetPhareForegroundTask.stop();
        await BackgroundSurveillanceBridge.reset();
        // Le service avant-plan (et sa notification « surveillance active »)
        // est arrêté : on rétablit l'unique notification persistante de
        // l'application.
        await NotificationService.instance.showPersistentNotification();
        setState(() => _serviceActive = false);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Service arrêté'),
              backgroundColor: StreetPhareTheme.primary,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[BackgroundService] erreur arrêt: $e');
        }
        // Force l'état à false même en cas d'erreur partielle.
        setState(() => _serviceActive = false);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                  'Impossible d\'arrêter le service. Vérifiez les paramètres Android.'),
              backgroundColor: StreetPhareTheme.danger,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
            ),
          );
        }
      }
    } else {
      // Activer — intercepter par le flux de permission guard().
      if (!mounted) return;

      await PermissionService.guard(
        context,
        sp: StreetPharePermission.notification,
        featureName: 'Service arrière-plan',
        onGranted: () => _activateBackgroundService(),
      );
    }
  }

  /// Activation effective du service arrière-plan (appelé uniquement
  /// après validation de la permission par [PermissionService.guard]).
  Future<void> _activateBackgroundService() async {
    try {
      await StreetPhareForegroundTask.start();
      // Le service avant-plan affiche désormais l'unique notification
      // « surveillance active » : on retire la notification persistante
      // générique pour éviter le doublon.
      await NotificationService.instance.dismissPersistentNotification();

      if (!mounted) return;
      setState(() => _serviceActive = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Service activé'),
          backgroundColor: Color(0xFF388E3C),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BackgroundService] erreur activation: $e');
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Échec de l\'activation du service.\n'
                'Vérifiez les permissions Android et réessayez.'),
            backgroundColor: StreetPhareTheme.danger,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final s = widget.strings;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SectionHeader(
            icon: Icons.notifications_active_outlined,
            title: s.backgroundServiceTitle,
            color: const Color(0xFFFFB300),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 30),
            child: Text(
              s.backgroundServiceDescription,
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.65),
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 30),
              child: ElevatedButton.icon(
                onPressed: _toggleService,
                icon: Icon(
                  _serviceActive
                      ? Icons.stop_circle_outlined
                      : Icons.notifications_active,
                  size: 18,
                ),
                label: Text(
                  _serviceActive ? 'Désactiver' : s.backgroundServiceEnable,
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _serviceActive
                      ? StreetPhareTheme.danger
                      : const Color(0xFFFFB300),
                  foregroundColor: _serviceActive ? Colors.white : Colors.black,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// [8b] Section ALERTES TRANSPORTS EN COMMUN (navigation TC)
// ============================================================================

class _TransitAlertsSection extends StatelessWidget {
  const _TransitAlertsSection();

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppPreferences>(
        valueListenable: AppPreferencesStore.instance,
        builder: (context, prefs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionHeader(
                icon: Icons.directions_bus,
                title: 'Alertes transports en commun',
                color: Color(0xFFE65100),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  'En navigation TC, StreetPhare prévient (message + vibration '
                  '+ son) à l\'avant-dernier arrêt qu\'il faut descendre au '
                  'suivant, et à l\'approche de l\'arrivée (−20 s puis −5 s).',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                title: Text(
                  'Son des alertes de descente',
                  style: TextStyle(color: onSurface, fontSize: 14),
                ),
                subtitle: Text(
                  prefs.transitAlightSoundEnabled
                      ? 'Son activé (la vibration reste toujours active)'
                      : 'Son coupé (vibration et message visuel conservés)',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
                value: prefs.transitAlightSoundEnabled,
                onChanged: (v) =>
                    AppPreferencesStore.instance.setTransitAlightSound(v),
                activeThumbColor: const Color(0xFFE65100),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// [8c] Section SONS DE L'APPLICATION (effets sonores)
// ============================================================================

class _AppSoundsSection extends StatelessWidget {
  const _AppSoundsSection();

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppPreferences>(
        valueListenable: AppPreferencesStore.instance,
        builder: (context, prefs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionHeader(
                icon: Icons.volume_up,
                title: "Sons de l'application",
                color: Color(0xFF6A1B9A),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  'Effets sonores de StreetPhare : démarrage de la carte, '
                  'nouvelle alerte, nouveau message et alerte panic '
                  'collective. Le timbre suit le skin actif (classique ou '
                  '« Mars Attacks »). Les notifications système et les '
                  'vibrations ne sont pas concernées.',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                title: Text(
                  "Sons de l'application",
                  style: TextStyle(color: onSurface, fontSize: 14),
                ),
                subtitle: Text(
                  prefs.soundEffectsEnabled
                      ? 'Sons activés'
                      : 'Sons coupés (alertes et messages restent visibles)',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
                value: prefs.soundEffectsEnabled,
                onChanged: (v) =>
                    AppPreferencesStore.instance.setSoundEffectsEnabled(v),
                activeThumbColor: const Color(0xFF6A1B9A),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// [9] Section CONTACTS PANIC
// ============================================================================

class _PanicContactsSection extends StatelessWidget {
  const _PanicContactsSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SectionHeader(
            icon: Icons.emergency,
            title: strings.panicContactsTitle,
            color: StreetPhareTheme.danger,
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 30),
            child: Text(
              strings.panicContactsDescription,
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.65),
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder<List<PanicContact>>(
            valueListenable: PanicContactStore.instance,
            builder: (context, contacts, _) {
              if (contacts.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    strings.panicContactsConfigError,
                    style: TextStyle(
                      color: onSurface.withValues(alpha: 0.7),
                      fontSize: 13,
                    ),
                  ),
                );
              }
              return Column(
                children: [
                  for (final c in contacts)
                    _ContactTile(
                      contact: c,
                      strings: strings,
                      onEdit: () => _openContactForm(context, c),
                      onDelete: () => _confirmDelete(context, c),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _openContactForm(context, null),
              icon: const Icon(Icons.add),
              label: Text(strings.panicContactsAdd),
            ),
          ),
          const Divider(height: 28),
          _EmergencyWipeBlock(strings: strings),
        ],
      ),
    );
  }

  Future<void> _openContactForm(
    BuildContext context,
    PanicContact? existing,
  ) async {
    final result = await showDialog<_ContactFormResult>(
      context: context,
      builder: (_) => _ContactFormDialog(existing: existing, strings: strings),
    );
    if (result == null) return;
    if (existing == null) {
      await PanicContactStore.instance.add(
        name: result.name,
        phone: result.phone,
      );
    } else {
      await PanicContactStore.instance.update(
        existing.id,
        name: result.name,
        phone: result.phone,
      );
    }
  }

  Future<void> _confirmDelete(BuildContext context, PanicContact c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        title: Text(
          strings.panicContactsDeleteTitle,
          style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface),
        ),
        content: Text(
          '${c.name} (${c.phoneNumber}) ${strings.panicContactsDeleteMessage}',
          style: TextStyle(
            color: Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.7),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(strings.cancel),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: StreetPhareTheme.danger,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(strings.delete),
          ),
        ],
      ),
    );
    if (ok == true) {
      await PanicContactStore.instance.remove(c.id);
    }
  }
}

/// Bloc « Effacement d'urgence » (kill switch PANIC).
///
/// Efface toutes les données personnelles de l'appareil ET celles des amis
/// (contacts d'urgence, groupe de confiance, messages, photos, journal) puis
/// coupe toutes les émissions réseau. Au prochain lancement, l'identité
/// éphémère (UUID) est neuve.
class _EmergencyWipeBlock extends StatelessWidget {
  const _EmergencyWipeBlock({required this.strings});

  final AppLocalizations strings;

  Future<void> _confirmAndWipe(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: StreetPhareTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: StreetPhareTheme.danger, width: 2),
        ),
        title: Row(
          children: [
            Icon(Icons.delete_forever, color: StreetPhareTheme.danger),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                strings.emergencyWipeConfirmTitle,
                style: TextStyle(color: StreetPhareTheme.textPrimary),
              ),
            ),
          ],
        ),
        content: Text(
          strings.emergencyWipeConfirmMessage,
          style: TextStyle(color: StreetPhareTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(strings.cancel),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: StreetPhareTheme.danger,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(strings.emergencyWipeButton),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;

    // Effacement + coupure des émissions réseau.
    final report = await EmergencyWipeService.instance.wipe(stopNetwork: true);
    if (!context.mounted) return;

    final detail = report.isComplete
        ? strings.emergencyWipeDoneMessage
        : '${strings.emergencyWipeDoneMessage}\n\n'
            '⚠️ ${report.failed.length} : ${report.failed.keys.join(', ')}';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: StreetPhareTheme.surface,
        title: Text(
          strings.emergencyWipeDoneTitle,
          style: TextStyle(color: StreetPhareTheme.textPrimary),
        ),
        content: Text(
          detail,
          style: TextStyle(color: StreetPhareTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(strings.confirm),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionHeader(
          icon: Icons.delete_forever,
          title: strings.emergencyWipeTitle,
          color: StreetPhareTheme.danger,
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.only(left: 30),
          child: Text(
            strings.emergencyWipeDescription,
            style: TextStyle(
              color: onSurface.withValues(alpha: 0.65),
              fontSize: 12,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: StreetPhareTheme.danger,
              side: BorderSide(color: StreetPhareTheme.danger),
            ),
            onPressed: () => _confirmAndWipe(context),
            icon: const Icon(Icons.delete_forever),
            label: Text(strings.emergencyWipeButton),
          ),
        ),
      ],
    );
  }
}

class _ContactTile extends StatelessWidget {
  const _ContactTile({
    required this.contact,
    required this.strings,
    required this.onEdit,
    required this.onDelete,
  });

  final PanicContact contact;
  final AppLocalizations strings;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
        backgroundColor: StreetPhareTheme.primary.withValues(alpha: 0.2),
        child: Text(
          contact.name.isEmpty ? '?' : contact.name[0].toUpperCase(),
          style: TextStyle(
            color: StreetPhareTheme.primary,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      title:
          Text(contact.name, style: TextStyle(color: onSurface, fontSize: 15)),
      subtitle: Text(
        contact.phoneNumber,
        style: TextStyle(
          color: onSurface.withValues(alpha: 0.65),
          fontSize: 13,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: Icon(Icons.edit_outlined,
                size: 20, color: onSurface.withValues(alpha: 0.6)),
            onPressed: onEdit,
          ),
          IconButton(
            icon: Icon(Icons.delete_outline,
                size: 20, color: onSurface.withValues(alpha: 0.6)),
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

class _ContactFormResult {
  const _ContactFormResult(this.name, this.phone);
  final String name;
  final String phone;
}

class _ContactFormDialog extends StatefulWidget {
  const _ContactFormDialog({this.existing, required this.strings});
  final PanicContact? existing;
  final AppLocalizations strings;

  @override
  State<_ContactFormDialog> createState() => _ContactFormDialogState();
}

class _ContactFormDialogState extends State<_ContactFormDialog> {
  late final TextEditingController _name;
  late final TextEditingController _phone;
  final _formKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.existing?.name ?? '');
    _phone = TextEditingController(text: widget.existing?.phoneNumber ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isEdit = widget.existing != null;
    final s = widget.strings;
    return AlertDialog(
      backgroundColor: Theme.of(context).colorScheme.surface,
      title: Text(
        isEdit ? s.panicContactsEditTitle : s.panicContactsNewTitle,
        style: TextStyle(color: onSurface),
      ),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              style: TextStyle(color: onSurface),
              decoration: InputDecoration(
                labelText: s.panicContactsFieldName,
                hintText: s.panicContactsNameHint,
              ),
              validator: (v) => (v == null || v.trim().isEmpty)
                  ? s.panicContactsNameRequired
                  : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              style: TextStyle(color: onSurface),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9+\s\-().]')),
              ],
              decoration: InputDecoration(
                labelText: s.panicContactsFieldPhone,
                hintText: s.panicContactsPhoneHint,
              ),
              validator: (v) {
                if (v == null || v.trim().isEmpty) {
                  return s.panicContactsPhoneRequired;
                }
                if (v.trim().length < 4) return s.panicContactsPhoneTooShort;
                return null;
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(s.cancel),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: StreetPhareTheme.primary,
            foregroundColor: Colors.black,
          ),
          onPressed: () {
            if (_formKey.currentState?.validate() != true) return;
            Navigator.of(context).pop(
              _ContactFormResult(_name.text, _phone.text),
            );
          },
          child: Text(isEdit ? s.save : s.panicContactsAdd),
        ),
      ],
    );
  }
}

// ============================================================================
// [10] Section TUTORIEL
// ============================================================================

class _TutorialSection extends StatelessWidget {
  const _TutorialSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ListTile(
        leading:
            Icon(Icons.help_outline, color: StreetPhareTheme.primary, size: 26),
        title: Text(
          strings.tutorialTitle,
          style: TextStyle(color: onSurface, fontWeight: FontWeight.w500),
        ),
        subtitle: Text(
          strings.tutorialDescription,
          style: TextStyle(
            color: onSurface.withValues(alpha: 0.65),
            fontSize: 12,
          ),
        ),
        trailing:
            Icon(Icons.chevron_right, color: onSurface.withValues(alpha: 0.4)),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const TutorialScreen(isFirstLaunch: false),
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// [10b] Section GROUPE DE CONFIANCE
// ============================================================================

class _TrustGroupSection extends StatelessWidget {
  const _TrustGroupSection();

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ListTile(
        leading: Icon(Icons.group, color: StreetPhareTheme.primary, size: 26),
        title: Text(
          'Groupe de confiance',
          style: TextStyle(color: onSurface, fontWeight: FontWeight.w500),
        ),
        subtitle: Text(
          'Repérez vos amis dans la foule (positions privées)',
          style: TextStyle(
            color: onSurface.withValues(alpha: 0.65),
            fontSize: 12,
          ),
        ),
        trailing:
            Icon(Icons.chevron_right, color: onSurface.withValues(alpha: 0.4)),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const TrustGroupScreen()),
        ),
      ),
    );
  }
}

// ============================================================================
// [11] Section À PROPOS
// ============================================================================

class _AboutSection extends StatelessWidget {
  const _AboutSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ListTile(
        leading:
            Icon(Icons.info_outline, color: StreetPhareTheme.primary, size: 26),
        title: Text(
          strings.aboutApp,
          style: TextStyle(color: onSurface, fontWeight: FontWeight.w500),
        ),
        subtitle: ValueListenableBuilder<AppLanguage>(
          valueListenable: AppLocale.instance,
          builder: (context, __, ___) {
            final vc = VersionCheckService.instance;
            final v = vc.isInitialized
                ? AppVersion.parse('${vc.currentVersion}+${vc.buildNumber}')
                    .label
                : 'v0.6.0-alpha (Alpha)';
            return Text(
              '${strings.aboutVersion} $v — ${strings.aboutLicense} GNU GPL v3',
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.65),
                fontSize: 12,
              ),
            );
          },
        ),
        trailing:
            Icon(Icons.chevron_right, color: onSurface.withValues(alpha: 0.4)),
        onTap: () => _showAboutDialog(context),
      ),
    );
  }

  void _showAboutDialog(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.lightbulb, color: StreetPhareTheme.primary, size: 28),
            const SizedBox(width: 10),
            Text(
              strings.appTitle,
              style: TextStyle(
                color: onSurface,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _AboutRow(
                label: strings.aboutVersion,
                value: _AboutRow._versionLabel,
              ),
              const SizedBox(height: 6),
              _AboutRow(label: strings.aboutPlatform, value: 'Flutter / Dart'),
              const SizedBox(height: 6),
              _AboutRow(label: strings.aboutLicense, value: 'GNU GPL v3'),
              const SizedBox(height: 6),
              _AboutRow(
                  label: strings.aboutEncryption,
                  value: 'Hive local + Ed25519'),
              const SizedBox(height: 12),
              Text(
                strings.aboutOpenSource,
                style: TextStyle(
                  color: StreetPhareTheme.primary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                strings.aboutDescription,
                style: TextStyle(
                  color: onSurface.withValues(alpha: 0.7),
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _checkForUpdates(ctx),
            child: const Text('Vérifier les mises à jour'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(strings.close),
          ),
        ],
      ),
    );
  }

  /// Vérifie manuellement les mises à jour GitHub et affiche le résultat.
  Future<void> _checkForUpdates(BuildContext context) async {
    final release = await GithubUpdateService.instance.checkForUpdate();
    if (!context.mounted) return;
    if (release != null) {
      await GithubUpdateService.instance.showUpdateDialog(context, release);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vous êtes à jour.')),
      );
    }
  }
}

class _AboutRow extends StatelessWidget {
  const _AboutRow({required this.label, required this.value});
  // Label de version dynamique (ex: v0.4.0-alpha (Alpha)).
  static String get _versionLabel {
    final vc = VersionCheckService.instance;
    if (vc.isInitialized) {
      return AppVersion.parse('${vc.currentVersion}+${vc.buildNumber}').label;
    }
    return 'v0.6.0-alpha (Alpha)';
  }

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Row(
      children: [
        Text(
          '$label : ',
          style: TextStyle(
            color: onSurface.withValues(alpha: 0.65),
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            color: onSurface,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// [4b] Section NOTIFICATIONS ANDROID SYSTÈME (canal séparé)
// ============================================================================

class _AndroidNotificationSection extends StatelessWidget {
  const _AndroidNotificationSection({required this.strings});
  final AppLocalizations strings;

  List<_AndroidChannel> get _channels => [
        _AndroidChannel(
          id: 'alerts',
          icon: Icons.warning_amber_outlined,
          title: strings.androidChannelAlertsTitle,
          subtitle: strings.androidChannelAlertsSubtitle,
          color: const Color(0xFFFF6F00),
        ),
        _AndroidChannel(
          id: 'events',
          icon: Icons.event_note_outlined,
          title: strings.androidChannelEventsTitle,
          subtitle: strings.androidChannelEventsSubtitle,
          color: const Color(0xFF1565C0),
        ),
        _AndroidChannel(
          id: 'panic',
          icon: Icons.emergency_outlined,
          title: strings.androidChannelPanicTitle,
          subtitle: strings.androidChannelPanicSubtitle,
          color: const Color(0xFFC62828),
        ),
        _AndroidChannel(
          id: 'messages',
          icon: Icons.forum_outlined,
          title: strings.androidChannelMessagesTitle,
          subtitle: strings.androidChannelMessagesSubtitle,
          color: const Color(0xFF00695C),
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ValueListenableBuilder<AppPreferences>(
        valueListenable: AppPreferencesStore.instance,
        builder: (context, prefs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.notification_important_outlined,
                title: strings.androidChannelSectionTitle,
                color: const Color(0xFF6A1B9A),
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  // Un peu long à traduire exactement, on garde la structure
                  strings.notificationFilterTitle,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              for (final ch in _channels)
                _AndroidChannelTile(
                  channel: ch,
                  enabled: prefs.isAndroidChannelEnabled(ch.id),
                  onChanged: (v) {
                    AppPreferencesStore.instance
                        .setAndroidChannelEnabled(ch.id, v);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          v
                              ? '${ch.title} : activé'
                              : '${ch.title} : désactivé',
                        ),
                        duration: const Duration(seconds: 1),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                ),
              const Divider(height: 20),
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.settings_outlined, size: 16),
                    label: Text(
                      strings.androidChannelManageSystem,
                      style: const TextStyle(fontSize: 12),
                    ),
                    onPressed: () => _openAndroidNotificationSettings(),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Color(0xFF6A1B9A)),
                      foregroundColor: const Color(0xFF6A1B9A),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  static Future<void> _openAndroidNotificationSettings() async {
    await AppSettings.openAppSettings();
  }
}

class _AndroidChannel {
  const _AndroidChannel({
    required this.id,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
  });
  final String id;
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
}

class _AndroidChannelTile extends StatelessWidget {
  const _AndroidChannelTile({
    required this.channel,
    required this.enabled,
    required this.onChanged,
  });
  final _AndroidChannel channel;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return SwitchListTile(
      secondary: Icon(channel.icon, color: channel.color, size: 22),
      title:
          Text(channel.title, style: TextStyle(color: onSurface, fontSize: 13)),
      subtitle: Text(
        channel.subtitle,
        style: TextStyle(color: onSurface.withValues(alpha: 0.6), fontSize: 11),
      ),
      value: enabled,
      onChanged: onChanged,
      activeThumbColor: channel.color,
      contentPadding: EdgeInsets.zero,
      dense: true,
    );
  }
}

// ============================================================================
// [3b] Section UTILISATEURS BLOQUÉS (Messagerie P2P)
// ============================================================================

class _BlockedUsersSection extends StatelessWidget {
  const _BlockedUsersSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final blockSvc = HiveBlockService.instance;
    return _Card(
      child: ListenableBuilder(
        listenable: blockSvc,
        builder: (context, _) {
          final blockedIds = blockSvc.blockedIds;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionHeader(
                icon: Icons.block_outlined,
                title: strings.blockedUsersTitle,
                color: StreetPhareTheme.danger,
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  strings.blockedUsersDescription,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.65),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              if (blockedIds.isEmpty)
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 30, vertical: 8),
                  child: Text(
                    strings.blockedUsersEmpty,
                    style: TextStyle(
                      color: onSurface.withValues(alpha: 0.5),
                      fontSize: 13,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.only(left: 30, bottom: 4),
                  child: Text(
                    strings.blockedUsersCount('${blockedIds.length}'),
                    style: TextStyle(
                      color: onSurface.withValues(alpha: 0.6),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                for (final id in blockedIds)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      backgroundColor:
                          StreetPhareTheme.danger.withValues(alpha: 0.15),
                      radius: 16,
                      child: Text(
                        id.length >= 2 ? id.substring(0, 2).toUpperCase() : id,
                        style: TextStyle(
                          color: StreetPhareTheme.danger,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    title: Text(
                      _truncateId(id),
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 13,
                        fontFamily: 'monospace',
                      ),
                    ),
                    trailing: TextButton.icon(
                      onPressed: () async {
                        await HiveBlockService.instance.unblockUser(id);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                '${_truncateId(id)} débloqué(e). Ses messages sont à nouveau visibles.',
                                style: const TextStyle(color: Colors.white),
                              ),
                              backgroundColor: StreetPhareTheme.primary,
                              duration: const Duration(seconds: 3),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      },
                      icon: Icon(Icons.lock_open,
                          size: 16, color: StreetPhareTheme.primary),
                      label: Text(
                        strings.blockedUsersUnblock,
                        style: TextStyle(
                          color: StreetPhareTheme.primary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }

  /// Tronque un UUID éphémère pour l'affichage.
  String _truncateId(String id) {
    if (id.length <= 16) return id;
    return '${id.substring(0, 8)}…${id.substring(id.length - 4)}';
  }
}

// ============================================================================
// [5b] Section SIGNALEMENT DE BUGS
// ============================================================================

class _BugReportSection extends StatelessWidget {
  const _BugReportSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SectionHeader(
            icon: Icons.bug_report_outlined,
            title: strings.bugReportSectionTitle,
            color: const Color(0xFF00838F),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF00838F).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: const Color(0xFF00838F).withValues(alpha: 0.3),
              ),
            ),
            child: Text(
              '${strings.bugReportSectionDescription}\n\n'
              '${strings.bugReportDescription}\n\n'
              '${strings.bugReportPrivacy}',
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.75),
                fontSize: 12,
                height: 1.5,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              ElevatedButton.icon(
                icon: const Icon(Icons.bug_report, size: 18),
                label: Text(strings.bugReportButton),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00838F),
                  foregroundColor: Colors.white,
                ),
                onPressed: () => UnifiedBugReportDialog.show(context),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.lightbulb_outline, size: 18),
                label: Text(strings.bugReportSuggest),
                onPressed: () => UnifiedBugReportDialog.show(context),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: Color(0xFF00838F)),
                  foregroundColor: const Color(0xFF00838F),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// [12] Section PARTAGE DE L'APK (BLUETOOTH / PROXIMITÉ)
// ============================================================================

class _ShareApkSection extends StatelessWidget {
  const _ShareApkSection({required this.strings});
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return _Card(
      child: ListTile(
        leading: Icon(Icons.share, color: StreetPhareTheme.primary, size: 26),
        title: Text(
          'Partager StreetPhare',
          style: TextStyle(
              color: onSurface, fontWeight: FontWeight.w600, fontSize: 16),
        ),
        subtitle: Text(
          'Envoyez l\'APK de StreetPhare via Bluetooth, WiFi Direct ou autre application.',
          style: TextStyle(
            color: onSurface.withValues(alpha: 0.65),
            fontSize: 12,
          ),
        ),
        trailing:
            Icon(Icons.chevron_right, color: onSurface.withValues(alpha: 0.4)),
        onTap: () => _showInstructionsDialog(context),
      ),
    );
  }

  /// Affiche la boîte de dialogue de procédure guidée en français, puis lance
  /// le partage après confirmation explicite de l'utilisateur.
  void _showInstructionsDialog(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.share, color: StreetPhareTheme.primary, size: 28),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Partager StreetPhare',
                style: TextStyle(
                  color: onSurface,
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                ),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Introduction
              Text(
                'Cette fonction vous permet d\'envoyer le fichier d\'installation '
                '(APK) de StreetPhare directement à un autre appareil Android, '
                'sans passer par le Play Store ni aucun autre store.',
                style: TextStyle(
                  color: onSurface.withValues(alpha: 0.85),
                  fontSize: 13,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 12),

              // Étape 1
              _InstructionStep(
                number: '1',
                title: 'Vérifiez la source',
                description:
                    'L\'APK partagé est celui actuellement installé sur votre '
                    'appareil. Assurez-vous de partager une version à jour et de '
                    'confiance (v0.6.0-alpha+).',
                color: StreetPhareTheme.primary,
                onSurface: onSurface,
              ),
              const SizedBox(height: 10),

              // Étape 2
              _InstructionStep(
                number: '2',
                title: 'Choisissez le canal de partage',
                description:
                    'Après avoir appuyé sur "Partager maintenant", la feuille de '
                    'partage Android s\'ouvrira. Choisissez Bluetooth, WiFi Direct, '
                    'ou une application de messagerie (Signal, Telegram, etc.).',
                color: const Color(0xFF0277BD),
                onSurface: onSurface,
              ),
              const SizedBox(height: 10),

              // Étape 3
              _InstructionStep(
                number: '3',
                title: 'Autorisez les sources inconnues',
                description:
                    'Sur l\'appareil destinataire, avant d\'installer l\'APK, '
                    'il sera nécessaire d\'autoriser les « sources inconnues » '
                    'dans les Paramètres Android → Sécurité → Installer des apps '
                    'inconnues.',
                color: const Color(0xFFE65100),
                onSurface: onSurface,
              ),
              const SizedBox(height: 10),

              // Étape 4
              _InstructionStep(
                number: '4',
                title: '⚠️ Avertissement de sécurité',
                description:
                    'Partagez cet APK uniquement avec des personnes de confiance. '
                    'Vérifiez toujours l\'intégrité du fichier avant installation. '
                    'StreetPhare est un projet open-source sous licence GNU GPL v3.',
                color: StreetPhareTheme.danger,
                onSurface: onSurface,
              ),
              const SizedBox(height: 16),

              // Note légale
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: StreetPhareTheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: StreetPhareTheme.primary.withValues(alpha: 0.3),
                  ),
                ),
                child: Text(
                  '📦 Aucune donnée personnelle n\'est incluse dans l\'APK. '
                  'Le code source est vérifiable sur GitHub.\n'
                  '🔒 Toutes les communications StreetPhare sont chiffrées '
                  'de bout en bout via Hive P2P et Ed25519.',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.75),
                    fontSize: 11,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Annuler'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.share, size: 18),
            label: const Text('Partager maintenant'),
            style: ElevatedButton.styleFrom(
              backgroundColor: StreetPhareTheme.primary,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              Navigator.of(ctx).pop();
              final apkOk =
                  await AppShareService.instance.shareApk(context: context);
              if (!apkOk && context.mounted) {
                await AppShareService.instance.shareAppLink(context: context);
              }
            },
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------------------------------
// Widget de numérotation des étapes d'instructions
// --------------------------------------------------------------------------

class _InstructionStep extends StatelessWidget {
  const _InstructionStep({
    required this.number,
    required this.title,
    required this.description,
    required this.color,
    required this.onSurface,
  });

  final String number;
  final String title;
  final String description;
  final Color color;
  final Color onSurface;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Cercle numéroté
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color.withValues(alpha: 0.15),
            border: Border.all(color: color, width: 1.5),
          ),
          alignment: Alignment.center,
          child: Text(
            number,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: onSurface,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                description,
                style: TextStyle(
                  color: onSurface.withValues(alpha: 0.7),
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// Widgets utilitaires partagés
// ============================================================================

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: child,
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.icon,
    required this.title,
    this.color,
  });

  final IconData icon;
  final String title;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Row(
      children: [
        Icon(icon, color: color ?? StreetPhareTheme.primary, size: 22),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              color: onSurface,
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
