// lib/core/changelog/app_changelog.dart
//
// Journal des nouveautés (« What's new ») de StreetPhare.
//
// Le panneau correspondant (`WhatsNewPanel`, `WhatsNewService`) est affiché
// UNE SEULE FOIS après une mise à jour : il résume les changements de la
// version installée, dans les 4 langues de l'application.
//
// ➜ AJOUTER UNE VERSION : ajouter une entrée EN TÊTE de [AppChangelog.entries]
//   avec sa `version` (identique à `pubspec.yaml` sans le `+build`, ex.
//   `0.6.2-alpha`) et ses points clés dans les 4 langues (`fr`, `en`, `nl`,
//   `de`). Le test `test/whats_new_service_test.dart` échoue si une langue
//   manque ou est vide.
//
// Le panneau n'est présenté que si la version installée a une entrée : une
// version sans entrée est silencieusement mémorisée (aucun panneau vide).

import '../i18n/app_locale.dart';

/// Changements d'une version, traduits dans les 4 langues de l'application.
class ChangelogEntry {
  const ChangelogEntry({
    required this.version,
    required this.highlights,
  });

  /// Version applicative concernée (format `X.Y.Z[-pre]`, sans préfixe `v`).
  final String version;

  /// Points clés par langue — clés : codes ISO `fr`, `en`, `nl`, `de`.
  final Map<String, List<String>> highlights;

  /// Points clés traduits pour [language] (repli : français).
  List<String> highlightsFor(AppLanguage language) =>
      highlights[language.code] ?? highlights['fr'] ?? const <String>[];

  /// Langues effectivement traduites (doit contenir les 4 langues).
  Iterable<String> get availableLanguages => highlights.keys;
}

/// Journal des nouveautés, du plus récent au plus ancien.
class AppChangelog {
  AppChangelog._();

  /// Entrées publiées (la plus récente en premier).
  static const List<ChangelogEntry> entries = <ChangelogEntry>[
    ChangelogEntry(
      version: '0.6.1-alpha',
      highlights: <String, List<String>>{
        'fr': <String>[
          '« Effacement d\'urgence » : depuis le bouton PANIC ou les Paramètres, '
              'vos contacts d\'urgence, le groupe de confiance, les messages, '
              'les photos et le journal local sont supprimés.',
          'Kill switch de version : une version trop ancienne affiche un écran '
              'bloquant et coupe toutes les émissions réseau.',
          'Signature Android stable : les mises à jour s\'installent en place, '
              'sans désinstallation ni perte de données.',
          'Paramètres : nouvelle section « Demandes de validation » et '
              'notifications purgées automatiquement.',
          'Carte et réseau plus fiables : cache de tuiles LRU, boussole sans '
              'reconstructions inutiles, failover et heartbeat renforcés.',
        ],
        'en': <String>[
          '“Emergency wipe”: from the PANIC button or Settings, your emergency '
              'contacts, trust group, messages, photos and local log are deleted.',
          'Version kill switch: an outdated build shows a blocking screen and '
              'stops all network emissions.',
          'Stable Android signature: updates install in place, with no uninstall '
              'and no data loss.',
          'Settings: new “Validation requests” section and automatically '
              'purged notifications.',
          'More reliable map and network: LRU tile cache, compass without '
              'needless rebuilds, hardened failover and heartbeat.',
        ],
        'nl': <String>[
          '“Nooduitwissing”: via de PANIEK-knop of Instellingen worden je '
              'noodcontacten, vertrouwensgroep, berichten, foto\'s en het lokale '
              'logboek verwijderd.',
          'Versie-killswitch: een verouderde versie toont een blokkerend scherm '
              'en stopt alle netwerkverzendingen.',
          'Stabiele Android-signatuur: updates installeren ter plaatse, zonder '
              'verwijderen of gegevensverlies.',
          'Instellingen: nieuw onderdeel “Validatieverzoeken” en automatisch '
              'opgeruimde meldingen.',
          'Betrouwbaardere kaart en netwerk: LRU-tegelcache, kompas zonder '
              'overbodige rebuilds, robuustere failover en heartbeat.',
        ],
        'de': <String>[
          '„Notfall-Löschung“: über die PANIK-Taste oder die Einstellungen '
              'werden Notfallkontakte, Vertrauensgruppe, Nachrichten, Fotos und '
              'das lokale Protokoll gelöscht.',
          'Versions-Kill-Switch: Eine veraltete Version zeigt einen blockierenden '
              'Bildschirm und stoppt alle Netzwerksendungen.',
          'Stabile Android-Signatur: Updates installieren direkt, ohne '
              'Deinstallation und ohne Datenverlust.',
          'Einstellungen: neuer Bereich „Validierungsanfragen“ und automatisch '
              'bereinigte Benachrichtigungen.',
          'Zuverlässigere Karte und Netzwerk: LRU-Kachelcache, Kompass ohne '
              'unnötige Rebuilds, robusteres Failover und Heartbeat.',
        ],
      },
    ),
    ChangelogEntry(
      version: '0.6.0-alpha',
      highlights: <String, List<String>>{
        'fr': <String>[
          'Surveillance en arrière-plan : les alertes et les messages continuent '
              'd\'arriver même application fermée (service de premier plan).',
          'Notifications enrichies : position des alertes et déduplication des '
              'doublons.',
          'Trajets plus fluides : zoom de navigation, lissage du tracé et '
              'métadonnées d\'itinéraire.',
          'Diagnostic réseau : journal de débogage local (serveur actif, '
              'bascule, mode dégradé).',
        ],
        'en': <String>[
          'Background surveillance: alerts and messages keep arriving even with '
              'the app closed (foreground service).',
          'Richer notifications: alert position and duplicate de-duplication.',
          'Smoother trips: navigation zoom, path smoothing and route metadata.',
          'Network diagnostics: local debug log (active server, failover, '
              'degraded mode).',
        ],
        'nl': <String>[
          'Achtergrondbewaking: meldingen en berichten blijven binnenkomen, ook '
              'als de app gesloten is (voorgrondservice).',
          'Rijkere meldingen: positie van de melding en ontdubbeling.',
          'Vloeiendere trajecten: navigatiezoom, vloeiendere route en '
              'routemetadata.',
          'Netwerkdiagnose: lokaal debuglogboek (actieve server, failover, '
              'gedegradeerde modus).',
        ],
        'de': <String>[
          'Hintergrundüberwachung: Meldungen und Nachrichten kommen auch bei '
              'geschlossener App an (Vordergrunddienst).',
          'Reichhaltigere Benachrichtigungen: Position der Meldung und '
              'Deduplizierung.',
          'Flüssigere Routen: Navigationszoom, geglättete Route und '
              'Routen-Metadaten.',
          'Netzwerkdiagnose: lokales Debug-Protokoll (aktiver Server, Failover, '
              'degradierter Modus).',
        ],
      },
    ),
  ];

  /// Entrée correspondant à [version], ou `null` si la version n'a pas de
  /// journal (le panneau n'est alors pas affiché).
  ///
  /// La comparaison ignore le préfixe `v`/`V`, le numéro de build `+N` et la
  /// casse (`0.6.1-alpha`, `v0.6.1-Alpha`, `0.6.1-alpha+7` → même version).
  static ChangelogEntry? forVersion(String version) {
    final target = normalizeVersion(version);
    if (target.isEmpty) return null;
    for (final entry in entries) {
      if (normalizeVersion(entry.version) == target) return entry;
    }
    return null;
  }

  /// Normalise une version pour comparaison : sans `v`/`V`, sans `+build`,
  /// en minuscules.
  static String normalizeVersion(String raw) {
    var v = raw.trim();
    if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
    final plus = v.indexOf('+');
    if (plus >= 0) v = v.substring(0, plus);
    return v.toLowerCase();
  }
}
