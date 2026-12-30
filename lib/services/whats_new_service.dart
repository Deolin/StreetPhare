// lib/services/whats_new_service.dart
//
// Panneau « Nouveautés » affiché UNE SEULE FOIS après une mise à jour.
//
// Fonctionnement :
//   - la version installée est lue via `package_info_plus` (`init()`) ;
//   - au démarrage, `showIfNeeded(context)` compare la version installée à la
//     dernière version mémorisée (`streetphare_whats_new_seen_version`) :
//       · aucune valeur  → première installation : on mémorise, on n'affiche
//         rien ;
//       · identique     → déjà annoncé : rien ;
//       · différente    → si `AppChangelog.forVersion()` a une entrée, le
//         panneau est affiché puis la version est mémorisée (donc jamais
//         réaffiché pour cette version).
//   - le contenu vient de `lib/core/changelog/app_changelog.dart` (4 langues).

import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/changelog/app_changelog.dart';
import '../core/i18n/app_locale.dart';
import '../core/i18n/strings.dart';
import '../core/theme/streetphare_theme.dart';

/// Clé SharedPreferences de la dernière version déjà annoncée.
const String _kWhatsNewSeenKey = 'streetphare_whats_new_seen_version';

/// Service singleton du panneau « Nouveautés ».
class WhatsNewService {
  WhatsNewService._();
  static final WhatsNewService instance = WhatsNewService._();

  String _currentVersion = '';
  bool _isInitialized = false;

  /// Version installée (ex. `0.6.1-alpha`).
  String get currentVersion => _currentVersion;
  bool get isInitialized => _isInitialized;

  /// Charge la version installée depuis [PackageInfo.fromPlatform].
  Future<void> init() async {
    if (_isInitialized) return;
    try {
      final info = await PackageInfo.fromPlatform();
      _currentVersion = info.version;
      _isInitialized = true;
      debugPrint('[WhatsNew] version installée=$_currentVersion');
    } catch (e) {
      debugPrint('[WhatsNew] Échec lecture PackageInfo : $e');
    }
  }

  /// Décision PURE (sans effet de bord ni affichage) : faut-il présenter le
  /// panneau ?
  ///
  /// - `seenVersion` : version déjà annoncée (`null` = première installation).
  /// - Retourne l'entrée de journal à afficher, ou `null`.
  @visibleForTesting
  static ChangelogEntry? resolve({
    required String currentVersion,
    required String? seenVersion,
  }) {
    final current = AppChangelog.normalizeVersion(currentVersion);
    final seen = AppChangelog.normalizeVersion(seenVersion ?? '');
    if (current.isEmpty) return null;
    if (seen.isEmpty) return null; // première installation → rien à annoncer
    if (seen == current) return null; // déjà annoncé pour cette version
    return AppChangelog.forVersion(current);
  }

  /// Version déjà annoncée (persistée), ou `null`.
  Future<String?> seenVersion() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kWhatsNewSeenKey);
  }

  /// Mémorise [version] comme déjà annoncée.
  Future<void> markSeen(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kWhatsNewSeenKey,
      AppChangelog.normalizeVersion(version),
    );
  }

  /// Affiche le panneau si nécessaire (au plus une fois par version).
  ///
  /// Retourne `true` si le panneau a été présenté. Ne lève jamais : un échec
  /// d'affichage ne doit pas perturber le démarrage.
  Future<bool> showIfNeeded(BuildContext context,
      {String? currentVersion}) async {
    try {
      final current =
          AppChangelog.normalizeVersion(currentVersion ?? _currentVersion);
      if (current.isEmpty) return false;

      final prefs = await SharedPreferences.getInstance();
      final seen = prefs.getString(_kWhatsNewSeenKey);

      final entry = resolve(currentVersion: current, seenVersion: seen);

      if (entry == null) {
        // Première installation, version déjà annoncée ou version sans journal :
        // on mémorise la version courante sans rien afficher.
        await prefs.setString(_kWhatsNewSeenKey, current);

        return false;
      }

      // Mémorisé AVANT l'affichage : si l'app est tuée pendant le panneau, il
      // ne sera pas rejoué (une seule fois garantie).
      await prefs.setString(_kWhatsNewSeenKey, current);

      if (!context.mounted) return false;
      await showWhatsNewPanel(context, entry);
      return true;
    } catch (e) {
      debugPrint('[WhatsNew] panneau non affiché : $e');
      return false;
    }
  }
}

// ============================================================================
// Panneau « Nouveautés »
// ============================================================================

/// Affiche le panneau « Nouveautés » en bottom sheet modal (refermable).
Future<void> showWhatsNewPanel(BuildContext context, ChangelogEntry entry) {
  final locale = AppLocale.instance;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.7),
    builder: (_) => WhatsNewPanel(
      entry: entry,
      strings: locale.strings,
      language: locale.value,
    ),
  );
}

/// Contenu du panneau « Nouveautés » : titre, version installée et liste des
/// changements traduits pour [language].
class WhatsNewPanel extends StatelessWidget {
  const WhatsNewPanel({
    super.key,
    required this.entry,
    required this.strings,
    required this.language,
  });

  /// Entrée de journal à présenter.
  final ChangelogEntry entry;

  /// Chaînes traduites de la langue courante.
  final AppStrings strings;

  /// Langue dans laquelle afficher les points clés.
  final AppLanguage language;

  @override
  Widget build(BuildContext context) {
    final items = entry.highlightsFor(language);
    final versionLabel =
        strings.whatsNewVersionLabel.replaceFirst('{version}', entry.version);
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final maxHeight = MediaQuery.of(context).size.height * 0.78;
    final muted = StreetPhareTheme.textSecondary;

    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(
          color: StreetPhareTheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.all(
            color: StreetPhareTheme.primary.withValues(alpha: 0.35),
          ),
        ),
        padding: EdgeInsets.fromLTRB(20, 12, 20, 16 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Poignée du bottom sheet.
            Center(
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: muted.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            _Header(
              title: strings.whatsNewTitle,
              subtitle: strings.whatsNewSubtitle,
              versionLabel: versionLabel,
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: muted.withValues(alpha: 0.2)),
            const SizedBox(height: 12),
            Flexible(child: _Highlights(items: items)),
            const SizedBox(height: 16),
            SizedBox(
              height: 46,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: StreetPhareTheme.primary,
                  foregroundColor: Colors.black,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () => Navigator.of(context).pop(),
                child: Text(
                  strings.whatsNewClose,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// En-tête du panneau : icône, titre, sous-titre et badge de version.
class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.subtitle,
    required this.versionLabel,
  });

  final String title;
  final String subtitle;
  final String versionLabel;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(Icons.auto_awesome, color: StreetPhareTheme.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: StreetPhareTheme.primary,
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: StreetPhareTheme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: StreetPhareTheme.primary.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: StreetPhareTheme.primary.withValues(alpha: 0.4),
            ),
          ),
          child: Text(
            versionLabel,
            style: TextStyle(
              color: StreetPhareTheme.primary,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

/// Liste à puces des nouveautés.
class _Highlights extends StatelessWidget {
  const _Highlights({required this.items});

  final List<String> items;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, index) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              Icons.check_circle,
              size: 16,
              color: StreetPhareTheme.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              items[index],
              style: TextStyle(
                color: StreetPhareTheme.textPrimary,
                fontSize: 14,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
