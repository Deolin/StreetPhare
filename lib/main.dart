// Point d'entrée principal de l'application StreetPhare.
//
// Initialise très tôt le logger de débogage client
// (lib/debug/client_debug_logger.dart) pour qu'il commence
// à produire `CLIENT_DEBUG.md` dès la phase de bootstrap.
import 'dart:async';

import 'package:cryptography/cryptography.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:material_ui/material_ui.dart';

import 'core/bootstrap/app_bootstrap.dart';
import 'core/i18n/app_locale.dart';
import 'core/network/url_strategy_noop.dart'
    if (dart.library.js_util) 'package:flutter_streetphare/core/network/url_strategy_web.dart';
import 'core/security/keystore_service.dart';
import 'core/theme/app_skin.dart';
import 'core/theme/skin_controller.dart';
import 'core/theme/theme_controller.dart';
import 'database/crypto_utils.dart';
import 'debug/client_debug_logger.dart';
import 'debug/debug_log.dart';
import 'features/bug_report/presentation/bug_report_fab.dart';
import 'features/bug_report/presentation/bug_report_service.dart';
import 'features/events/presentation/event_manager.dart';
import 'features/geofencing/presentation/geofencing_service.dart';
import 'features/geofencing/presentation/proximity_validation_service.dart';
import 'features/map/local_first_tile_provider.dart';
import 'features/messaging/presentation/hive_messaging_service.dart';
import 'features/messaging/presentation/thread_invite_dialog.dart';
import 'features/routing/data/avoidance_filter_store.dart';
import 'features/routing/infrastructure/osmand_native_channel.dart';
import 'features/settings/data/app_preferences_store.dart';
import 'features/settings/data/panic_contact_store.dart';
import 'features/settings/data/settings_store.dart';
import 'features/splash/presentation/splash_screen.dart';
import 'features/start_screen/data/start_screen_store.dart';
import 'features/streetmedic/presentation/streetmedic_service.dart';
import 'features/trust_group/presentation/follow_request_dialog.dart';
import 'features/trust_group/presentation/trust_group_service.dart';
import 'features/tutorial/data/tutorial_store.dart';
import 'l10n/app_localizations.dart';
import 'network/bootstrap.dart';
import 'network/network_config.dart';
import 'network/network_coordinator.dart';
import 'network/server_heartbeat_service.dart';
import 'services/apk_backup_service.dart';
import 'services/app_share_service.dart';
import 'services/background_monitor_guard.dart';
import 'services/background_surveillance.dart';
import 'services/connectivity_service.dart';
import 'services/github_update_service.dart';
import 'services/greeting_service.dart';
import 'services/notification_dedup_store.dart';
import 'services/notification_service.dart';
import 'services/server_config_service.dart';
import 'services/streetphare_foreground_task.dart';
import 'services/version_check_service.dart';
import 'services/whats_new_service.dart';

/// Point d'entrée principal de l'application StreetPhare.
///
/// Le premier frame (splash) est affiché IMMÉDIATEMENT : le bootstrap lourd
/// (stores, keystore, réseau, services) tourne ensuite en arrière-plan dans
/// [_bootstrapApp]. Le SplashScreen attend `AppBootstrap.ready`.
void main() {
  configureUrlStrategy();
  WidgetsFlutterBinding.ensureInitialized();

  // ── Empreinte mémoire (anti-kill système / anti-« crash » à la reprise) ──
  // 1. Le cache d'images décodées de Flutter est de 100 Mo / 1000 images par
  //    défaut : trop pour une app de cartographie. On le plafonne.
  // 2. Quand l'app passe en arrière-plan, on rend les caches graphiques au
  //    système (cf. [_MemoryTrimObserver]) : sans cela la PSS dépasse 400 Mo
  //    et Android/MIUI tue le process — la reprise se fait alors par un
  //    redémarrage à froid très lent (écran noir) perçu comme un plantage.
  try {
    final imageCache = PaintingBinding.instance.imageCache;
    imageCache.maximumSize = 200;
    imageCache.maximumSizeBytes = 32 << 20; // 32 Mo
  } catch (_) {
    // Non critique (survit dans un environnement de test sans binding).
  }
  _MemoryTrimObserver.install();

  // Ouvre le canal de communication avec le service avant-plan et enregistre
  // ses options (nécessaire au service d'arrière-plan « surveillance »).
  StreetPhareForegroundTask.initCommunication();

  // Prévient l'utilisateur (notification + message in-app) si l'app passe en
  // arrière-plan alors que le service de surveillance n'est pas activé.
  BackgroundMonitorGuard.instance.start();

  // ═══════════════════════════════════════════════════════════════════
  // Catcher de crash global — StreetPhare Offline-First Bug Report
  // ═══════════════════════════════════════════════════════════════════
  // Capture TOUTES les erreurs Flutter non interceptées et les
  // envoie au BugReportService pour stockage local + envoi différé.
  // Le service est blindé : il ne peut PAS provoquer un crash
  // secondaire (try-catch dans toutes les méthodes).
  //
  // Inclut le filtre du bug connu geolocator_windows (thread non-UI).
  FlutterError.onError = (details) {
    final msg = details.exceptionAsString();
    // Filtre le bug connu geolocator_windows.
    if (msg.contains('geolocator_updates') &&
        msg.contains('non-platform thread')) {
      return; // Ignorée : bug connu, données GPS OK.
    }
    // Capture le crash pour le bug report.
    try {
      BugReportService.instance.submitCrash(
        error: msg,
        stackTrace: details.stack.toString(),
      );
    } catch (_) {
      // Silence absolu — le catcher ne doit jamais crasher.
    }
    FlutterError.presentError(details);
  };

  // Capture les erreurs de la PlatformDispatcher (isolate principal).
  PlatformDispatcher.instance.onError = (error, stack) {
    try {
      BugReportService.instance.submitCrash(
        error: error.toString(),
        stackTrace: stack.toString(),
      );
    } catch (_) {
      // Silence.
    }
    return false; // Laisse Flutter gérer l'erreur normalement aussi.
  };

  // Orientation verrouillée en portrait
  final orientationFuture = SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  // ── Edge-to-edge (bord à bord) ─────────────────────────────────────────
  // L'interface s'étend sous les barres système (statut + navigation).
  // Les insets système sont ensuite appliqués dans le conteneur racine
  // (StreetPhareApp.builder) via SafeArea pour que le contenu ne passe
  // jamais derrière la barre de navigation (les 3 boutons en bas).
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
      systemNavigationBarContrastEnforced: false,
    ),
  );

  // ═══════════════════════════════════════════════════════════════════
  // Démarrage à froid : premier frame IMMÉDIAT
  // ═══════════════════════════════════════════════════════════════════
  // Le splash (animation + astuces) s'affiche sans attendre le bootstrap :
  // stores, keystore, réseau et services sont initialisés en arrière-plan
  // par [_bootstrapApp]. Le SplashScreen attend `AppBootstrap.ready` avant
  // de poursuivre sa propre séquence (permissions, version, cache, GPS…).
  runApp(const StreetPhareApp());
  unawaited(_bootstrapApp(orientationFuture));
}

/// Exécute une étape d'initialisation en la protégeant : timeout court et
/// erreurs journalisées (jamais propagées) pour que le démarrage continue
/// même si un store ou un service ne répond pas.
Future<void> _safeInit(
  String name,
  Future<void> Function() action, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  try {
    await action().timeout(timeout);
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[main] ⚠ init « $name » : $e');
    }
    ClientDebugLogger.instance.log(
      'Init « $name » échouée',
      details: e.toString(),
      emoji: '⏱️',
    );
  }
}

/// Bootstrap lourd lancé APRÈS le premier frame (cf. `main()`).
///
/// Termine TOUJOURS par `AppBootstrap.complete()` (succès, erreur, timeout)
/// pour ne jamais bloquer le splash.
Future<void> _bootstrapApp(Future<void> orientationFuture) async {
  try {
    // === Étape 1 : Chargement des préférences locales (thème + contacts PANIC
    //     + filtres d'évitement Safe Path + flag premier démarrage tutoriel)
    // Chaque initialisation est isolée (timeout court + catch) et lancée en
    // parallèle : un store lent ou en échec ne bloque ni les autres ni le
    // démarrage. Auparavant un `Future.wait(...).timeout(15 s)` global
    // pouvait figer le splash jusqu'à 15 s avant de basculer en mode dégradé.
    await Future.wait<void>([
      _safeInit('logger', ClientDebugLogger.instance.init),
      _safeInit('notifications', NotificationService.instance.init),
      _safeInit(
          'déduplication notifications', NotificationDedupStore.instance.load),
      _safeInit('version', VersionCheckService.instance.init),
      _safeInit('mises à jour', GithubUpdateService.instance.init),
      _safeInit('nouveautés', WhatsNewService.instance.init),
      _safeInit('groupe de confiance', TrustGroupService.instance.init),
      _safeInit('langue', AppLocale.instance.load),
      _safeInit('thème', ThemeController.instance.load),
      _safeInit('skin', SkinController.instance.load),
      _safeInit('contacts PANIC', PanicContactStore.instance.load),
      _safeInit('filtres Safe Path', AvoidanceFilterStore.instance.load),
      _safeInit('préférences', AppPreferencesStore.instance.load),
      _safeInit('tutoriel', TutorialStore.instance.load),
      _safeInit('message de bienvenue', GreetingService.instance.load),
      _safeInit('écran de démarrage', StartScreenStore.instance.load),
      _safeInit('orientation', () => orientationFuture),
    ]);

    // === Étape 2 : Sauvegarde de l'APK source (premier lancement uniquement) ===
    // Non-bloquant : s'exécute en arrière-plan sans retarder le démarrage.
    // Copie l'APK installé vers le stockage Documents persistant pour
    // la fonctionnalité de distribution P2P (partage sans Play Store).
    unawaited(
      ApkBackupService.instance.init().catchError((Object e, StackTrace st) {
        if (kDebugMode) {
          debugPrint('[main] ⚠ Erreur init APK backup : $e\n$st');
        }
        ClientDebugLogger.instance.log(
          'Erreur APK backup',
          details: e.toString(),
          emoji: '📦',
        );
      }),
    );

    if (kDebugMode) {
      debugPrint('[main] orientation verrouillée + logger client initialisé');
    }

    // === Étape 3 : Initialisation de la "ruche" réseau décentralisée ===
    if (kDebugMode) {
      try {
        debugPrint('[main] ${NetworkConfig.describe()}');
      } catch (_) {
        debugPrint('[main] NetworkConfig indisponible');
      }
    }

    // Flag indiquant si l'initialisation réseau a réussi. Si false,
    // les services dépendants de Hive (Geofencing, Proximity) ne
    // démarrent pas, évitant la cascade "Bad state: HiveAlertDatabase
    // non initialisée".
    var networkInitOk = false;

    try {
      // Charge la clé maîtresse depuis le keystore sécurisé
      // (Android Keystore / iOS Keychain). Génère une clé
      // aléatoire au premier lancement si nécessaire.
      final masterKey = await KeyStoreService.instance.loadOrCreateMasterKey();

      ClientDebugLogger.instance.log(
        'Démarrage app',
        details: 'Web mode',
        emoji: '🚀',
      );

      final bootstrap = await buildNetworkBootstrap(
        primaryServer: NetworkConfig.primaryServer,
        relayUrl: NetworkConfig.relayUrl,
        masterKey: masterKey,
        initialBackupChain: await _loadOrSeedBackupChain(masterKey),
      );

      await NetworkCoordinator.instance.init(
        failoverConfig: bootstrap.failoverConfig,
        transports: bootstrap.transports,
        localPeerId: bootstrap.peerId,
      );

      if (kDebugMode) {
        debugPrint('[main] réseau StreetPhare initialisé sur '
            '${describePlatform()}');
      }

      // === Étape 5 : Intelligence StreetPhare (services légers uniquement) ===
      // Les services sans accès natif lourd démarrent ici.
      ConnectivityService.instance.start();
      EventManager.instance.start();
      unawaited(AppShareService.instance.initDeepLinks());
      HiveMessagingService.instance.start();
      unawaited(NotificationService.instance.showPersistentNotification());
      unawaited(StreetMedicService.instance.init());

      networkInitOk = true;

      // Démarre le heartbeat serveur après l'init réseau (FailoverManager prêt).
      ServerHeartbeatService.instance.start();

      // Démarre le service de bug report offline-first.
      unawaited(BugReportService.instance.start());

      // Pont vers la surveillance d'arrière-plan (service avant-plan) :
      // publie l'identité locale + maintient le battement de cœur « app
      // vivante » pour que l'isolate du service prenne le relais (alertes et
      // messages) dès que l'application est fermée.
      BackgroundSurveillanceBridge.start(
        selfSenderId: NetworkCoordinator.instance.ephemeralUserId,
      );

      // Prépare le moteur de routage GraphHopper embarqué en arrière-plan.
      // Nécessite le fichier assets/osm/fleurus.osm.pbf (sinon le moteur
      // reste désactivé et la cascade bascule sur OSRM public).
      unawaited(OsmAndNativeChannel.instance.initEngine());
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[main] ERREUR initialisation réseau : $e\n$st');
      }
      ClientDebugLogger.instance.log(
        'ERREUR init réseau',
        details: e.toString(),
        emoji: '❌',
      );
    }

    // === Étape 6 : Services géolocalisés ===
    // Le GeofencingService et ProximityValidationService ouvrent des flux
    // natifs (Geolocator.getPositionStream) qui peuvent saturer le thread UI
    // et provoquer des drops de frames. L'app est déjà affichée (`runApp` a
    // été appelé avant le bootstrap) : un microtask suffit à différer leur
    // démarrage sans bloquer la suite.
    //
    // ⚠️ Si l'init réseau a échoué, Hive n'a jamais été ouverte. On bloque
    //    le démarrage pour éviter la cascade "Bad state: HiveAlertDatabase
    //    non initialisée" en boucle.
    if (networkInitOk) {
      scheduleMicrotask(() {
        GeofencingService.instance.start();
        ProximityValidationService.instance.start();
      });
    }

    // === Étape 7 : Vérification des mises à jour GitHub (non bloquante) ===
    // Lancée après le premier rendu, avec un délai pour ne pas gêner le
    // démarrage. Si une nouvelle release est détectée, une boîte de dialogue
    // informe l'utilisateur (via la clé globale du navigateur).
    // === Étape 7b : Sync de la config serveur (non bloquante) ===
    // Récupère GET /api/config et applique les paramètres distants (rayon de
    // fusion, seuil de consensus, densité, TTLs). En cas d'échec, les valeurs
    // par défaut locales restent actives.
    unawaited(ServerConfigService.instance.fetchAndApply());

    unawaited(_checkGithubUpdate());

    // === Étape 7c : panneau « Nouveautés » (une seule fois après MAJ) ===
    unawaited(_showWhatsNewIfNeeded());

    // Écoute les demandes de suivi de position (groupe de confiance) : affiche
    // une boîte de dialogue de consentement (accepter / refuser / suivre en retour)
    // quand l'application est au premier plan.
    TrustGroupService.instance.lastIncomingRequest
        .addListener(_onIncomingFollowRequest);

    // Écoute les invitations à rejoindre une discussion de groupe : affiche un
    // dialogue de consentement quand l'application est au premier plan.
    HiveMessagingService.instance.lastIncomingInvite
        .addListener(_onIncomingThreadInvite);
  } catch (e, st) {
    // Le bootstrap ne doit jamais faire échouer l'app : on journalise et le
    // splash poursuit sa séquence (mode dégradé, comme avant).
    if (kDebugMode) {
      debugPrint('[main] ⚠ Erreur bootstrap : $e\n$st');
    }
    ClientDebugLogger.instance.log(
      'Erreur bootstrap',
      details: e.toString(),
      emoji: '❌',
    );
  } finally {
    // Dans TOUS les cas (succès, erreur, timeout), le splash doit poursuivre.
    AppBootstrap.complete();
  }
}

Future<List<String>> _seedSingleBackup(
  String address,
  SecretKey masterKey,
) async {
  if (address.isEmpty) return const [];
  try {
    final ciphered =
        await CryptoUtils.instance.encryptAddress(address, masterKey);
    return [ciphered];
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[main] ⚠ Erreur chiffrement backup: $e');
    }
    ClientDebugLogger.instance.log(
      'Erreur chiffrement backup',
      details: e.toString(),
      emoji: '🔑',
    );
    return const [];
  }
}

/// Chaîne de secours du bootstrap : réutilise la chaîne CHIFFRÉE persistée
/// au premier lancement, sinon l'amorce (chiffrement PBKDF2, coûteux) et la
/// persiste.
///
/// Évite un chiffrement PBKDF2 (~4 s de CPU) à chaque démarrage. Si la clé
/// maîtresse a changé (keystore réinitialisé), [loadPersistedBackupChain]
/// retourne une liste vide → la chaîne est régénérée pour la nouvelle clé.
Future<List<String>> _loadOrSeedBackupChain(SecretKey masterKey) async {
  List<String> persisted = const [];
  try {
    persisted = await loadPersistedBackupChain(masterKey: masterKey);
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[main] ⚠ Lecture chaîne de secours persistée : $e');
    }
  }
  if (persisted.isNotEmpty) return persisted;

  if (NetworkConfig.initialSecondaryServer.isEmpty) return const [];

  final seeded =
      await _seedSingleBackup(NetworkConfig.initialSecondaryServer, masterKey);
  if (seeded.isNotEmpty) {
    // Persistance best-effort : un échec n'empêche pas le démarrage.
    unawaited(
      persistBackupChain(seeded, masterKey: masterKey).catchError((Object e) {
        if (kDebugMode) {
          debugPrint('[main] ⚠ Persistance chaîne de secours : $e');
        }
      }),
    );
  }
  return seeded;
}

/// Vérifie silencieusement les mises à jour GitHub et affiche un dialogue
/// si une nouvelle release est disponible. Ne fait rien en cas d'échec
/// réseau ou si la version a déjà été signalée.
Future<void> _checkGithubUpdate() async {
  // Délai : laisse le temps à l'UI de se stabiliser après le splash.
  await Future<void>.delayed(const Duration(seconds: 10));
  try {
    final release = await GithubUpdateService.instance.checkAndRemember();
    if (release == null) return;
    final context = navigatorKey.currentContext;
    if (context != null && context.mounted) {
      await GithubUpdateService.instance.showUpdateDialog(context, release);
    }
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[main] ⚠ Erreur vérification GitHub : $e');
    }
  }
}

/// Présente le panneau « Nouveautés » UNE SEULE FOIS après une mise à jour.
///
/// - première installation (aucune version mémorisée) : rien n'est affiché, la
///   version est simplement enregistrée ;
/// - version inchangée : rien ;
/// - version modifiée avec une entrée de journal : panneau affiché, puis la
///   version est mémorisée (jamais rejoué pour cette version).
///
/// Le panneau est délibérément affiché APRÈS le splash (délai court) et jamais
/// lorsque le kill switch de version bloque l'application.
Future<void> _showWhatsNewIfNeeded() async {
  await Future<void>.delayed(const Duration(seconds: 3));
  if (VersionCheckService.instance.isObsolete) return;
  try {
    final context = navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    await WhatsNewService.instance.showIfNeeded(context);
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[main] ⚠ Erreur panneau nouveautés : $e');
    }
  }
}

/// Affiche la boîte de dialogue de consentement lorsqu'une demande de suivi
/// de position est reçue (groupe de confiance).
void _onIncomingFollowRequest() {
  final request = TrustGroupService.instance.lastIncomingRequest.value;
  if (request == null) return;
  // One-shot : consomme la demande pour ne pas rejouer le dialogue.
  TrustGroupService.instance.lastIncomingRequest.value = null;
  final context = navigatorKey.currentContext;
  if (context != null && context.mounted) {
    unawaited(showFollowRequestDialog(context, request));
  }
}

/// Affiche la boîte de dialogue d'invitation à une discussion de groupe.
void _onIncomingThreadInvite() {
  final invite = HiveMessagingService.instance.lastIncomingInvite.value;
  if (invite == null) return;
  // One-shot : consomme l'invitation pour ne pas rejouer le dialogue.
  HiveMessagingService.instance.lastIncomingInvite.value = null;
  // Le dialogue est poussé sur le Navigator : jamais pendant une phase de
  // build/layout, sinon `setState() or markNeedsBuild() called during build`.
  final binding = SchedulerBinding.instance;
  if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
    binding.addPostFrameCallback((_) => _showThreadInviteDialog(invite));
  } else {
    _showThreadInviteDialog(invite);
  }
}

/// Affiche effectivement le dialogue d'invitation à discuter.
void _showThreadInviteDialog(IncomingThreadInvite invite) {
  final context = navigatorKey.currentContext;
  if (context != null && context.mounted) {
    unawaited(showThreadInviteDialog(context, invite));
  }
}

/// Widget racine de l'application StreetPhare.
/// Clé globale du navigateur, utilisée par le bouton de bug global
/// pour ouvrir le dialogue sans dépendre du contexte du builder.
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// Libère les caches graphiques quand l'application passe en arrière-plan.
///
/// Sans cela, la mémoire résidente (PSS) atteint 400–500 Mo (cache d'images
/// Flutter 100 Mo + tuiles décodées + tas Dart) : Android / MIUI tue alors le
/// process en arrière-plan. À la reprise, l'app redémarre à froid, très
/// lentement sur un téléphone en pression mémoire → écran noir perçu comme un
/// plantage.
class _MemoryTrimObserver with WidgetsBindingObserver {
  _MemoryTrimObserver._();

  static _MemoryTrimObserver? _instance;

  /// Enregistre l'observateur (une seule fois).
  static void install() {
    if (_instance != null) return;
    final observer = _MemoryTrimObserver._();
    _instance = observer;
    try {
      WidgetsBinding.instance.addObserver(observer);
    } catch (_) {
      // Binding indisponible (tests) : sans effet.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden) {
      return;
    }
    // 1) Images décodées (tuiles de carte, icônes, avatars…).
    try {
      final cache = PaintingBinding.instance.imageCache;
      cache.clear();
      cache.clearLiveImages();
    } catch (e) {
      debugIgnored('main', e);
    }
    // 2) Cache mémoire des tuiles (octets bruts) des providers de carte.
    try {
      LocalFirstTileProvider.clearAllMemoryCaches();
    } catch (e) {
      debugIgnored('main', e);
    }
  }
}

class StreetPhareApp extends StatelessWidget {
  const StreetPhareApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppSkin>(
      valueListenable: SkinController.instance,
      builder: (context, skin, _) {
        return ValueListenableBuilder<AppThemeMode>(
          valueListenable: ThemeController.instance,
          builder: (context, mode, _) {
            return ValueListenableBuilder<AppLanguage>(
              valueListenable: AppLocale.instance,
              builder: (context, language, _) {
                return ValueListenableBuilder<AppPreferences>(
                  valueListenable: AppPreferencesStore.instance,
                  builder: (context, prefs, _) {
                    return ValueListenableBuilder<bool>(
                      valueListenable: VisualImpairedStore.instance,
                      builder: (context, isVisualImpaired, _) {
                        return MaterialApp(
                          title: 'StreetPhare',
                          debugShowCheckedModeBanner: false,
                          navigatorKey: navigatorKey,
                          scaffoldMessengerKey: appScaffoldMessengerKey,

                          // Thèmes clair & sombre (fournis par le skin courant).
                          theme: skin.lightTheme(),
                          darkTheme: skin.darkTheme(),

                          // ThemeMode est piloté par le ThemeController
                          // (système / clair / sombre, persistant).
                          themeMode: mode.toThemeMode(),

                          // Support multilingue
                          locale: language.locale,
                          // Délégués de localisation :
                          //   - AppLocalizations.delegate : traductions de l'application
                          //     (ARB `lib/l10n/*.arb`, cf. l10n.yaml — option A, audit §2.4) ;
                          //   - les délégués globaux : libellés internes des composants
                          //     Material/Cupertino (ex. DropdownButton, date pickers).
                          localizationsDelegates: const [
                            AppLocalizations.delegate,
                            GlobalMaterialLocalizations.delegate,
                            GlobalWidgetsLocalizations.delegate,
                            GlobalCupertinoLocalizations.delegate,
                          ],
                          // Déclaration des locales supportées par la Ruche et la vitrine
                          supportedLocales: const [
                            Locale('fr', ''),
                            Locale('en', ''),
                            Locale('nl', ''),
                            Locale('de', ''),
                          ],

                          // Facteur d'échelle du texte global (accessibilité / malvoyant)
                          // + bouton de débogage global permanent.
                          builder: (context, child) {
                            final factor =
                                isVisualImpaired ? 1.5 : prefs.textScaleFactor;
                            return MediaQuery(
                              data: MediaQuery.of(context).copyWith(
                                textScaler: TextScaler.linear(factor),
                              ),
                              child: SafeArea(
                                // Applique les insets système (barre de
                                // navigation en bas + encoches latérales) au
                                // conteneur principal. `top: false` : la barre
                                // de statut est gérée par chaque écran.
                                top: false,
                                child: Stack(
                                  children: [
                                    if (child != null) child,
                                    const BugReportFab(),
                                  ],
                                ),
                              ),
                            );
                          },

                          home: const SplashScreen(),
                        );
                      },
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}
