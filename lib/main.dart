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
import 'features/bug_report/presentation/bug_report_fab.dart';
import 'features/bug_report/presentation/bug_report_service.dart';
import 'features/events/presentation/event_manager.dart';
import 'features/geofencing/presentation/geofencing_service.dart';
import 'features/geofencing/presentation/proximity_validation_service.dart';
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
import 'services/notification_dedup_store.dart';
import 'services/notification_service.dart';
import 'services/server_config_service.dart';
import 'services/streetphare_foreground_task.dart';
import 'services/version_check_service.dart';

/// Point d'entrée principal de l'application StreetPhare.
///
/// Le premier frame (splash) est affiché IMMÉDIATEMENT : le bootstrap lourd
/// (stores, keystore, réseau, services) tourne ensuite en arrière-plan dans
/// [_bootstrapApp]. Le SplashScreen attend `AppBootstrap.ready`.
void main() {
  configureUrlStrategy();
  WidgetsFlutterBinding.ensureInitialized();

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

/// Bootstrap lourd lancé APRÈS le premier frame (cf. `main()`).
///
/// Termine TOUJOURS par `AppBootstrap.complete()` (succès, erreur, timeout)
/// pour ne jamais bloquer le splash.
Future<void> _bootstrapApp(Future<void> orientationFuture) async {
  try {
    // === Étape 1 : Chargement des préférences locales (thème + contacts PANIC
    //     + filtres d'évitement Safe Path + flag premier démarrage tutoriel)
    // On parallélise le chargement des stores et l'initialisation des services de base.
    // Timeout de sécurité à 15 secondes : si un store bloque (ex: SharedPreferences
    // corrompu), on ne bloque pas l'application indéfiniment.
    try {
      await Future.wait([
        ClientDebugLogger.instance.init(),
        NotificationService.instance.init(),
        NotificationDedupStore.instance.load(),
        VersionCheckService.instance.init(),
        GithubUpdateService.instance.init(),
        TrustGroupService.instance.init(),
        AppLocale.instance.load(),
        ThemeController.instance.load(),
        SkinController.instance.load(),
        PanicContactStore.instance.load(),
        AvoidanceFilterStore.instance.load(),
        AppPreferencesStore.instance.load(),
        TutorialStore.instance.load(),
        StartScreenStore.instance.load(),
        orientationFuture,
      ]).timeout(const Duration(seconds: 15));
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[main] ⚠ Timeout ou erreur init parallèle : $e\n$st');
      }
      ClientDebugLogger.instance.log(
        'Timeout init parallèle',
        details: e.toString(),
        emoji: '⏱️',
      );
    }

    // === Étape 2 : Sauvegarde de l'APK source (premier lancement uniquement) ===
    // Non-bloquant : s'exécute en arrière-plan sans retarder le démarrage.
    // Copie l'APK installé vers le stockage Documents persistant pour
    // la fonctionnalité de distribution P2P (partage sans Play Store).
    unawaited(
      ApkBackupService.instance.init().catchError((e, st) {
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
        initialBackupChain: NetworkConfig.initialSecondaryServer.isEmpty
            ? const []
            : await _seedSingleBackup(
                NetworkConfig.initialSecondaryServer, masterKey),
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

/// Vérifie silencieusement les mises à jour GitHub et affiche un dialogue
/// si une nouvelle release est disponible. Ne fait rien en cas d'échec
/// réseau ou si la version a déjà été signalée.
Future<void> _checkGithubUpdate() async {
  // Délai : laisse le temps à l'UI de se stabiliser après le splash.
  await Future.delayed(const Duration(seconds: 10));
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
                          // Ajout des délégués requis pour les composants Material (comme DropdownButton)
                          localizationsDelegates: const [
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
