// lib/services/notification_service.dart
//
// Service de notifications locales pour StreetPhare.
//
// Fonctionnalités :
//   1. Notification persistante "StreetPhare actif" avec bouton "Quitter".
//   2. Notifications d'alerte critique (danger à proximité en arrière-plan).
//   3. Notifications de messagerie P2P (style conversation Android MessagingStyle).
//   4. Dialogue pédagogique d'autorisation arrière-plan.
//   5. Multiplateforme : Android, iOS, Windows (graceful fallback).

import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../features/map/presentation/map_focus_service.dart';
import '../features/messaging/domain/models/hive_message.dart';
import '../main.dart' show navigatorKey;
import 'streetphare_foreground_task.dart';

// ============================================================================
// IDs de notifications
// ============================================================================

const int _kPersistentNotifId = 1001;
const int _kIsolationNotifId = 1002;
const int _kBackgroundStopNotifId = 1003;
const int _kAlertNotifBaseId = 2000;

/// Nombre de « slots » de notification réservés aux signalements
/// (`_kAlertNotifBaseId` … `_kAlertNotifBaseId + 99`).
const int _kAlertNotifSlots = 100;

/// Plage des notifications fonctionnelles (hors signalements : demande de
/// suivi du groupe de confiance, mission street-medic…). Séparée de
/// [_kAlertNotifBaseId] pour qu'une purge des notifications de signalement
/// orphelines ne les touche jamais.
const int _kActionNotifBaseId = 2100;

const int _kMessageNotifBaseId = 3000;

/// Payload de base d'une notification d'alerte (signalement).
///
/// Format : `alert_tap` (sans position) ou `alert_tap:lat,lon` — la position
/// permet de centrer la carte sur le signalement quand l'utilisateur touche
/// la notification.
const String _kAlertTapPayload = 'alert_tap';

// ============================================================================
// ID de canaux Android
// ============================================================================

const String _kAlertChannelId = 'streetphare_alerts';
const String _kPersistentChannelId = 'streetphare_persistent';
const String _kMessagesChannelId = 'messages_channel';
const String _kIsolationChannelId = 'streetphare_isolation';
const String _kBackgroundStopChannelId = 'streetphare_background_warning';

// ============================================================================
// NotificationService
// ============================================================================

/// Service singleton de notifications locales pour StreetPhare.
class NotificationService {
  NotificationService._()
      : _plugin = FlutterLocalNotificationsPlugin(),
        _mobilePlatformOverride = null;

  /// Construit un service avec un plugin factice (tests uniquement) et,
  /// optionnellement, une prise en charge « mobile » forcée : les tests
  /// s'exécutent sur la machine hôte (Windows/Linux), où les notifications
  /// natives ne sont pas disponibles.
  @visibleForTesting
  NotificationService.forTesting(
    this._plugin, {
    bool supportedMobilePlatform = true,
  }) : _mobilePlatformOverride = supportedMobilePlatform;

  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin;

  /// Force la valeur de « plateforme mobile supportée » (tests uniquement).
  final bool? _mobilePlatformOverride;

  bool _initialized = false;

  /// Vrai quand la notification persistante « StreetPhare est actif » a été
  /// masquée au profit de l'avertissement « surveillance interrompue »
  /// (elle est alors rétablie au retour au premier plan).
  bool _persistentHiddenByStopWarning = false;

  /// Vrai si l'avertissement « ⚠️ Surveillance interrompue » a masqué la
  /// notification persistante « StreetPhare est actif ».
  @visibleForTesting
  bool get persistentHiddenByStopWarning => _persistentHiddenByStopWarning;

  /// Vrai si les notifications mobiles (Android / iOS) sont disponibles.
  bool get _isMobileSupported =>
      _mobilePlatformOverride ??
      (!kIsWeb && (io.Platform.isAndroid || io.Platform.isIOS));

  /// Vrai si la notification persistante « StreetPhare est actif » est
  /// supportée (Android, iOS et macOS).
  bool get _isPersistentSupported =>
      _mobilePlatformOverride ??
      (!kIsWeb &&
          (io.Platform.isAndroid || io.Platform.isIOS || io.Platform.isMacOS));

  // --------------------------------------------------------------------------
  // Textes des notifications de surveillance (partagés avec les tests)
  // --------------------------------------------------------------------------

  /// Titre de la notification persistante « StreetPhare est actif ».
  static const String kPersistentTitle = '🔦 StreetPhare est actif';

  /// Texte de la notification persistante « StreetPhare est actif ».
  ///
  /// Elle est affichée quand le service avant-plan (« surveillance active »)
  /// n'est PAS en cours d'exécution : elle ne doit donc jamais annoncer une
  /// surveillance en cours, sous peine de contredire l'avertissement
  /// « ⚠️ Surveillance interrompue » affiché au passage en arrière-plan.
  static const String kPersistentBody =
      'Surveillance en arrière-plan désactivée : activez le service '
      'arrière-plan dans Réglages pour rester prévenu(e) hors de l\'app.';

  /// Titre de l'avertissement affiché quand l'app quitte le premier plan sans
  /// service de surveillance actif.
  static const String kBackgroundStopTitle = '⚠️ Surveillance interrompue';

  /// Texte de l'avertissement « ⚠️ Surveillance interrompue ».
  static const String kBackgroundStopBody =
      'StreetPhare est en arrière-plan sans surveillance active : vous '
      'ne recevrez plus d\'alertes. Activez la surveillance en '
      'arrière-plan dans les réglages pour rester prévenu(e).';

  // --------------------------------------------------------------------------
  // Icônes des notifications Android (drawables vectoriels res/drawable/)
  // --------------------------------------------------------------------------
  //
  // ⚠️ flutter_local_notifications résout `icon:` avec
  // `getIdentifier(nom, "drawable", package)` : il faut un NOM DE DRAWABLE nu
  // (ex. `ic_notif_alert`), jamais une référence `@mipmap/...` — celle-ci
  // renvoie l'id 0 et Android affiche un carré blanc/vide dans la barre d'état.
  // Les drawables sont monochromes blanc sur transparent (Material Icons).
  //
  // ⚠️ Ces noms n'étant référencés par aucune ressource Android, le shrinker
  // d'AGP (`isShrinkResources = true` en release) les SUPPRIME de l'APK :
  // `android/app/src/main/res/raw/keep.xml` les conserve via `tools:keep`.
  // Toute nouvelle icône doit y être ajoutée (test de non-régression dans
  // `test/surveillance_notifications_test.dart`).

  /// Code d'erreur renvoyé par flutter_local_notifications (Android) quand le
  /// drawable de la petite icône est introuvable dans l'APK.
  static const String kInvalidIconErrorCode = 'invalid_icon';

  /// Icône de repli quand une notification ne précise pas d'icône
  /// (triangle d'alerte).
  static const String kIconDefault = 'ic_notif_alert';

  /// Œil : surveillance en arrière-plan ACTIVE.
  static const String kIconSurveillance = 'ic_notif_surveillance';

  /// Œil barré : surveillance en arrière-plan interrompue / désactivée.
  static const String kIconSurveillanceOff = 'ic_notif_surveillance_off';

  /// Triangle d'alerte : signalement de danger à proximité.
  static const String kIconAlert = 'ic_notif_alert';

  /// Bulle de dialogue : messages Hive P2P.
  static const String kIconMessage = 'ic_notif_message';

  /// Nuage barré : isolement réseau.
  static const String kIconIsolation = 'ic_notif_isolation';

  /// Icônes essayées, dans l'ordre, quand la petite icône demandée est absente
  /// de l'APK (voir [_show]).
  ///
  /// La DERNIÈRE est [kIconSurveillance] : ce drawable est référencé par le
  /// manifeste Android (`com.streetphare.notification_icon_surveillance_active`
  /// → `@drawable/ic_notif_surveillance`), donc le shrinker de ressources d'AGP
  /// ne peut JAMAIS le supprimer. C'est la garantie qu'une notification reste
  /// affichable même si un drawable a été oublié dans `res/raw/keep.xml`.
  ///
  /// ⚠️ Ce n'est pas théorique : en 0.7.1-alpha, l'APK release publié ne
  /// contenait QUE `ic_notif_surveillance` (les 4 autres ayant été élaguées) →
  /// toutes les notifications d'alerte/message étaient perdues silencieusement
  /// en release, alors qu'elles fonctionnaient en debug.
  static const List<String> kFallbackIcons = <String>[
    kIconDefault,
    kIconSurveillance,
  ];

  // --------------------------------------------------------------------------
  // Buffer de regroupement des messages Hive P2P
  // --------------------------------------------------------------------------

  /// Buffer de messages reçus en attente d'affichage groupé.
  /// Chaque entrée contient le texte formaté pour l'affichage
  /// et l'horodatage d'origine.
  final List<_BufferedMessage> _hiveBuffer = [];

  /// Timer de debounce pour regrouper les bursts de messages.
  Timer? _hiveBufferTimer;

  /// Nombre maximum de lignes affichées dans la notification groupée.
  static const int _kMaxInboxLines = 8;

  /// Délai de debounce : on attend ce délai après le dernier message
  /// avant d'afficher/mettre à jour la notification groupée.
  static const Duration _kHiveDebounce = Duration(milliseconds: 1500);

  /// ID fixe de la notification groupée (toujours le même, mis à jour).
  static const int _kHiveGroupNotifId = 3999;

  // --------------------------------------------------------------------------
  // Enqueue Hive message → affichage groupé différé
  // --------------------------------------------------------------------------

  /// Ajoute un message Hive au buffer et planifie l'affichage groupé.
  ///
  /// Remplace [showMessageNotification] qui créait une notification
  /// distincte par message. Avec cette méthode, tous les messages
  /// reçus pendant une fenêtre de [_kHiveDebounce] sont regroupés
  /// dans UNE SEULE notification avec un style Inbox (défilement).
  ///
  /// Sur Android, on utilise [InboxStyleInformation] pour afficher
  /// jusqu'à [_kMaxInboxLines] lignes dans la notification.
  /// Chaque ligne a le format : « Expéditeur : contenu ».
  void enqueueHiveMessage(HiveMessage message) {
    if (kIsWeb || !io.Platform.isAndroid) return;

    // Formatage : « Expéditeur : contenu » tronqué si nécessaire.
    final sender =
        message.isFromAdmin ? '📟 Admin' : _senderDisplayName(message);
    final content = message.content.length > 120
        ? '${message.content.substring(0, 120)}…'
        : message.content;
    final line = '$sender: $content';

    _hiveBuffer.add(_BufferedMessage(
      line: line,
      receivedAt: message.sentAt,
      messageId: message.id,
    ));

    // Limiter le buffer pour éviter l'accumulation infinie.
    while (_hiveBuffer.length > _kMaxInboxLines * 3) {
      _hiveBuffer.removeAt(0);
    }

    // Reset du timer de debounce : on repousse l'affichage
    // pour accumuler les messages arrivant en burst.
    _hiveBufferTimer?.cancel();
    _hiveBufferTimer = Timer(_kHiveDebounce, _flushHiveBuffer);

    if (kDebugMode) {
      debugPrint(
        '[NotificationService] buffer Hive: ${_hiveBuffer.length} msg(s)',
      );
    }
  }

  /// Vide le buffer Hive et affiche/met à jour la notification groupée.
  ///
  /// La notification utilise [InboxStyleInformation] sur Android pour
  /// produire un rendu avec lignes empilées (similaire à Gmail/WhatsApp
  /// quand plusieurs messages arrivent). Chaque ligne affiche
  /// « Expéditeur : contenu ».
  ///
  /// Si le buffer est vide, on annule la notification existante
  /// (tous les messages ont expiré ou ont été consommés).
  Future<void> _flushHiveBuffer() async {
    if (_hiveBuffer.isEmpty) {
      // Plus rien à afficher : annuler la notification groupée.
      await _plugin.cancel(id: _kHiveGroupNotifId);
      return;
    }

    if (!_initialized) await init();

    // Extraire les N dernières lignes (les plus récentes en bas).
    final lines = _hiveBuffer
        .skip(_hiveBuffer.length > _kMaxInboxLines
            ? _hiveBuffer.length - _kMaxInboxLines
            : 0)
        .map((b) => b.line)
        .toList();

    final count = _hiveBuffer.length;
    final title = '📡 Messages Hive ($count)';

    // Corps : dernière ligne reçue (affiché sous le titre dans la preview).
    final summaryLine = lines.last;

    // Style Inbox Android.
    final inboxStyle = InboxStyleInformation(
      lines,
      contentTitle: title,
      summaryText:
          '$count message${count > 1 ? 's' : ''} reçu${count > 1 ? 's' : ''}',
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      categoryIdentifier: 'hive_message',
    );

    try {
      await _show(
        id: _kHiveGroupNotifId,
        title: title,
        body: summaryLine,
        icon: kIconMessage,
        detailsFor: (icon) => NotificationDetails(
          android: AndroidNotificationDetails(
            _kMessagesChannelId,
            'Messages',
            channelDescription:
                'Messages P2P reçus via le réseau Hive StreetPhare.',
            icon: icon,
            importance: Importance.max,
            priority: Priority.high,
            color: const Color(0xFFFFB300),
            autoCancel: false,
            category: AndroidNotificationCategory.message,
            styleInformation: inboxStyle,
            groupKey: 'hive_messages',
            setAsGroupSummary: true,
            showWhen: true,
            when: _hiveBuffer.last.receivedAt.millisecondsSinceEpoch,
          ),
          iOS: iosDetails,
        ),
        payload: 'hive_inbox_tap',
      );
      if (kDebugMode) {
        debugPrint(
          '[NotificationService] notification groupée affichée: '
          '$count message(s)',
        );
      }
    } catch (e) {
      // Fallback simple sans InboxStyle.
      if (kDebugMode) {
        debugPrint(
          '[NotificationService] échec InboxStyle, fallback simple: $e',
        );
      }
      await _show(
        id: _kHiveGroupNotifId,
        title: title,
        body: lines.join('\n'),
        icon: kIconMessage,
        detailsFor: (icon) => NotificationDetails(
          android: AndroidNotificationDetails(
            _kMessagesChannelId,
            'Messages',
            channelDescription:
                'Messages P2P reçus via le réseau Hive StreetPhare.',
            icon: icon,
            importance: Importance.max,
            priority: Priority.high,
            color: const Color(0xFFFFB300),
            autoCancel: false,
            category: AndroidNotificationCategory.message,
          ),
          iOS: iosDetails,
        ),
        payload: 'hive_inbox_tap',
      );
    }

    // Une fois affiché, on vide le buffer.
    _hiveBuffer.clear();
  }

  /// Vide le buffer Hive et annule la notification groupée.
  /// Appelé par exemple quand l'utilisateur ouvre l'application.
  void dismissHiveGroup() {
    _hiveBufferTimer?.cancel();
    _hiveBufferTimer = null;
    _hiveBuffer.clear();
    unawaited(_plugin.cancel(id: _kHiveGroupNotifId));
  }

  // --------------------------------------------------------------------------
  // Initialisation
  // --------------------------------------------------------------------------

  /// Future d'initialisation en cours (un seul `initialize()` du plugin est
  /// exécuté, même si [init] est appelé plusieurs fois en parallèle).
  Future<void>? _initFuture;

  /// Initialise le plugin de notifications (idempotent et thread-safe).
  ///
  /// Au démarrage, deux appelants peuvent invoquer [init] simultanément
  /// (`BackgroundMonitorGuard` avant `runApp` + bootstrap dans `main`) :
  /// sans mutualisation, `initialize()` était appelé deux fois en parallèle,
  /// ce qui pouvait échouer aléatoirement (erreur avalée → notifications
  /// muettes) et polluait les logs (« initialisé » 2×).
  Future<void> init() {
    if (_initialized) return Future.value();
    return _initFuture ??= _initInternal();
  }

  Future<void> _initInternal() async {
    try {
      await _initializePlatform();
    } catch (e) {
      // Plugin indisponible / erreur d'initialisation : on dégrade proprement
      // (aucune propagation : le démarrage de l'app ne doit pas échouer).
      _initialized = true;
      if (kDebugMode) {
        debugPrint('[NotificationService] échec initialisation : $e');
      }
    } finally {
      if (!_initialized) _initFuture = null; // permet une nouvelle tentative
    }
  }

  Future<void> _initializePlatform() async {
    // ── Graceful fallback pour Desktop & Web ──────────────────────────────
    // Sur Windows, macOS et Linux, flutter_local_notifications requiert
    // des réglages spécifiques. On les fournit ici ; en cas d'échec
    // (runtime non supporté) on dégrade proprement.
    if (!kIsWeb &&
        (io.Platform.isWindows || io.Platform.isMacOS || io.Platform.isLinux)) {
      try {
        const windowsSettings = WindowsInitializationSettings(
          appName: 'StreetPhare',
          appUserModelId: 'com.streetphare.streetphare',
          guid: 'a4b2c3d4-e5f6-7890-abcd-ef1234567890',
        );
        final linuxSettings = LinuxInitializationSettings(
          defaultActionName: 'Open StreetPhare',
          defaultIcon: AssetsLinuxIcon('assets/icons/app_icon.png'),
        );
        const darwinSettings = DarwinInitializationSettings(
          requestAlertPermission: true,
          requestBadgePermission: true,
          requestSoundPermission: true,
        );

        await _plugin.initialize(
          settings: InitializationSettings(
            windows: windowsSettings,
            linux: linuxSettings,
            macOS: darwinSettings,
          ),
          onDidReceiveNotificationResponse: _onNotificationTap,
        );
        _initialized = true;
        if (kDebugMode) {
          debugPrint('[NotificationService] initialisé (Desktop)');
        }
        return;
      } catch (e) {
        _initialized = true;
        if (kDebugMode) {
          debugPrint('[NotificationService] Desktop fallback: $e');
        }
        return;
      }
    }

    // ── Android + iOS ──────────────────────────────────────────────────────
    // Icône par défaut (repli) : nom d'un drawable vectoriel monochrome
    // (`res/drawable/ic_notif_alert.xml`) — surtout pas `@mipmap/ic_launcher`
    // qui ne se résout pas et produit un carré blanc dans la barre d'état.
    const androidSettings = AndroidInitializationSettings(kIconDefault);
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    await _plugin.initialize(
      settings: const InitializationSettings(
        android: androidSettings,
        iOS: iosSettings,
      ),
      onDidReceiveNotificationResponse: _onNotificationTap,
    );

    _initialized = true;
    if (kDebugMode) debugPrint('[NotificationService] initialisé');

    // App lancée par le tap sur une notification (application terminée) :
    // applique le payload de lancement (ex : centrage carte sur signalement).
    unawaited(_handleLaunchNotification());
  }

  // --------------------------------------------------------------------------
  // Affichage tolérant aux icônes manquantes
  // --------------------------------------------------------------------------

  /// Affiche une notification en se protégeant d'une petite icône absente du
  /// build Android.
  ///
  /// En release, le shrinker de ressources d'AGP peut supprimer les drawables
  /// `ic_notif_*` (référencés uniquement par leur nom, donc invisibles pour
  /// lui) : le plugin lève alors
  /// `PlatformException(invalid_icon, The resource ic_notif_… could not be
  /// found…)`. Cette exception remontait telle quelle dans les chemins
  /// appelants (`BackgroundMonitorGuard`, bootstrap…) et faisait planter
  /// l'application (cf. `res/raw/keep.xml`, correctif de fond).
  ///
  /// Comportement ici : on essaie l'icône demandée puis chaque repli de
  /// [kFallbackIcons] (icône générique, puis icône référencée par le manifeste
  /// — jamais élaguée). **Une notification n'est abandonnée que si TOUTES les
  /// candidates sont absentes**, et une icône manquante ne doit JAMAIS produire
  /// d'exception non gérée.
  ///
  /// Sans cette chaîne de replis, un APK release dont le shrinker a supprimé
  /// les `ic_notif_*` (cas réel de 0.7.1-alpha) perdait *toutes* ses
  /// notifications : l'icône de repli elle-même manquait.
  ///
  /// [detailsFor] construit les détails de notification pour une icône donnée ;
  /// [icon] est l'icône souhaitée (constante `kIcon*`).
  Future<void> _show({
    required int id,
    required String? title,
    required String? body,
    required String icon,
    required NotificationDetails Function(String icon) detailsFor,
    String? payload,
  }) async {
    // Icône demandée d'abord, puis les replis (sans doublon).
    final candidates = <String>[icon];
    for (final fallback in kFallbackIcons) {
      if (!candidates.contains(fallback)) candidates.add(fallback);
    }

    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      try {
        await _plugin.show(
          id: id,
          title: title,
          body: body,
          notificationDetails: detailsFor(candidate),
          payload: payload,
        );
        if (i > 0 && kDebugMode) {
          debugPrint('[NotificationService] icône « $icon » introuvable dans '
              'l\'APK, repli sur « $candidate » (id=$id)');
        }
        return;
      } on PlatformException catch (e) {
        if (e.code != kInvalidIconErrorCode) rethrow;
        // Icône absente de l'APK : on tente la candidate suivante.
      }
    }

    // Toutes les icônes candidates sont absentes : APK mal construit (voir
    // `res/raw/keep.xml`). On ignore la notification plutôt que de planter.
    if (kDebugMode) {
      debugPrint('[NotificationService] aucune icône de notification '
          'disponible (ic_notif_* absents de l\'APK) : notification '
          'id=$id ignorée');
    }
  }

  // --------------------------------------------------------------------------
  // Notification persistante "StreetPhare actif"
  // --------------------------------------------------------------------------

  /// Affiche la notification persistante « 🔦 StreetPhare est actif ».
  ///
  /// Elle n'annonce jamais une surveillance en cours : quand le service
  /// avant-plan « surveillance active » tourne, c'est SA notification qui fait
  /// foi et celle-ci est retirée. Sinon, son texte signale que la surveillance
  /// en arrière-plan est désactivée (elle ne doit pas contredire
  /// l'avertissement « ⚠️ Surveillance interrompue », cf.
  /// [showBackgroundStopWarning]).
  Future<void> showPersistentNotification() async {
    if (!_initialized) await init();
    if (!_isPersistentSupported) return;

    // Une seule notification de surveillance : quand le service avant-plan
    // « surveillance active » tourne, sa notification persistante (obligatoire
    // côté Android) fait foi. On retire celle-ci pour éviter le doublon.
    try {
      if (await StreetPhareForegroundTask.isRunning) {
        await dismissPersistentNotification();
        if (kDebugMode) {
          debugPrint('[NotificationService] notification persistante ignorée '
              '(service avant-plan « surveillance active » déjà affiché)');
        }
        return;
      }
    } catch (_) {
      // En cas de doute (plugin indisponible), on affiche normalement.
    }

    const iosDetails = DarwinNotificationDetails(
      categoryIdentifier: 'streetphare_persistent',
      presentAlert: false,
      presentBadge: false,
      presentSound: false,
    );

    await _show(
      id: _kPersistentNotifId,
      title: kPersistentTitle,
      body: kPersistentBody,
      // Œil barré : le service avant-plan « surveillance active » ne tourne
      // pas (sinon cette notification serait retirée au profit de la sienne).
      icon: kIconSurveillanceOff,
      detailsFor: (icon) => NotificationDetails(
        android: AndroidNotificationDetails(
          _kPersistentChannelId,
          'StreetPhare Actif',
          channelDescription:
              'Indique que StreetPhare est actif. Le texte précise si la '
              'surveillance en arrière-plan est désactivée.',
          icon: icon,
          importance: Importance.low,
          priority: Priority.low,
          ongoing: true,
          autoCancel: false,
          showWhen: false,
          color: const Color(0xFFFFB300),
          actions: const <AndroidNotificationAction>[
            AndroidNotificationAction(
              'action_quit',
              'Quitter',
              cancelNotification: true,
              showsUserInterface: false,
            ),
          ],
        ),
        iOS: iosDetails,
      ),
      payload: 'bring_to_foreground',
    );

    if (kDebugMode) {
      debugPrint('[NotificationService] notification persistante affichée');
    }
  }

  Future<void> dismissPersistentNotification() async {
    await _plugin.cancel(id: _kPersistentNotifId);
  }

  // --------------------------------------------------------------------------
  // Avertissement « surveillance interrompue » (service arrière-plan inactif)
  // --------------------------------------------------------------------------

  /// Affiche une notification d'alerte quand StreetPhare passe en arrière-plan
  /// alors que le service de surveillance continue n'est pas actif : la
  /// surveillance s'arrête et l'utilisateur risque de ne plus recevoir
  /// d'alertes tant qu'il n'a pas rouvert l'application.
  ///
  /// Importance haute pour apparaître en bannière (heads-up) au moment où
  /// l'utilisateur change d'application ou revient à l'écran d'accueil.
  ///
  /// Une seule notification de surveillance à l'écran : l'avertissement
  /// remplace la notification persistante « StreetPhare est actif » tant
  /// qu'il est affiché (sinon les deux messages se contrediraient dans le
  /// volet de notifications). Elle est rétablie par
  /// [dismissBackgroundStopWarning] au retour au premier plan.
  Future<void> showBackgroundStopWarning() async {
    if (!_initialized) await init();
    if (!_isMobileSupported) return;

    // Masque la notification persistante « StreetPhare est actif » AVANT
    // d'afficher l'avertissement : jamais les deux à la fois.
    await _plugin.cancel(id: _kPersistentNotifId);
    _persistentHiddenByStopWarning = true;

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: false,
      presentSound: true,
    );

    await _show(
      id: _kBackgroundStopNotifId,
      title: kBackgroundStopTitle,
      body: kBackgroundStopBody,
      // Œil barré : la surveillance en arrière-plan vient de s'arrêter.
      icon: kIconSurveillanceOff,
      detailsFor: (icon) => NotificationDetails(
        android: AndroidNotificationDetails(
          _kBackgroundStopChannelId,
          'Surveillance interrompue',
          channelDescription:
              "Avertit que la surveillance s'arrête quand StreetPhare passe en "
              'arrière-plan sans service de surveillance actif.',
          icon: icon,
          importance: Importance.high,
          priority: Priority.high,
          color: const Color(0xFFFFB300),
          autoCancel: true,
          category: AndroidNotificationCategory.status,
        ),
        iOS: iosDetails,
      ),
      payload: 'background_stop_warning',
    );

    if (kDebugMode) {
      debugPrint(
          '[NotificationService] avertissement surveillance interrompue');
    }
  }

  /// Retire l'avertissement « surveillance interrompue » (retour au premier
  /// plan ou nouvel avertissement à venir).
  ///
  /// Si l'avertissement avait masqué la notification persistante « StreetPhare
  /// est actif », celle-ci est rétablie (elle reflète l'état réel du service
  /// de surveillance via [showPersistentNotification]).
  Future<void> dismissBackgroundStopWarning() async {
    if (!_initialized) await init();
    await _plugin.cancel(id: _kBackgroundStopNotifId);
    if (!_persistentHiddenByStopWarning) return;
    _persistentHiddenByStopWarning = false;
    await showPersistentNotification();
  }

  // --------------------------------------------------------------------------
  // Notification persistante d'isolement réseau
  // --------------------------------------------------------------------------

  /// Affiche une notification persistante (ongoing) tant que l'appareil est
  /// isolé (aucun pair Hive ET aucun serveur joignable).
  Future<void> showIsolationNotification() async {
    if (!_initialized) await init();
    if (!_isMobileSupported) return;

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    await _show(
      id: _kIsolationNotifId,
      title: 'Attention, vous êtes isolé',
      body: "Vous n'êtes plus connecté aux autres.",
      // Nuage barré : plus aucun lien avec les autres appareils.
      icon: kIconIsolation,
      detailsFor: (icon) => NotificationDetails(
        android: AndroidNotificationDetails(
          _kIsolationChannelId,
          'Isolement réseau',
          channelDescription:
              "Vous avertit quand vous n'êtes plus connecté au réseau "
              'StreetPhare (Hive ou serveur).',
          icon: icon,
          importance: Importance.high,
          priority: Priority.high,
          ongoing: true,
          autoCancel: false,
          showWhen: false,
          color: const Color(0xFFF85149),
        ),
        iOS: iosDetails,
      ),
      payload: 'isolation',
    );

    if (kDebugMode) {
      debugPrint("[NotificationService] notification d'isolement affichée");
    }
  }

  /// Retire la notification d'isolement (au rétablissement du réseau).
  Future<void> dismissIsolationNotification() async {
    if (!_initialized) await init();
    await _plugin.cancel(id: _kIsolationNotifId);
  }

  // --------------------------------------------------------------------------
  // Notification d'alerte critique
  // --------------------------------------------------------------------------

  /// Notification d'alerte critique (signalement).
  ///
  /// [latitude] / [longitude] : position du signalement (optionnelle). Si
  /// fournie, un tap sur la notification centre la carte sur ce point.
  Future<void> showAlertNotification({
    required String title,
    required String body,
    int id = 0,
    double? latitude,
    double? longitude,
  }) =>
      _showHighPriorityNotification(
        notifId: _kAlertNotifBaseId + (id.abs() % _kAlertNotifSlots),
        title: title,
        body: body,
        latitude: latitude,
        longitude: longitude,
        logLabel: 'alerte',
      );

  /// Notification « fonctionnelle » (hors signalements) : demande de suivi du
  /// groupe de confiance, mission street-medic…
  ///
  /// Stockée dans une plage d'ids dédiée ([_kActionNotifBaseId]) pour ne
  /// jamais être confondue avec une notification de signalement, ni supprimée
  /// par la purge des notifications de signalement orphelines.
  Future<void> showActionNotification({
    required int slot,
    required String title,
    required String body,
    double? latitude,
    double? longitude,
  }) =>
      _showHighPriorityNotification(
        notifId: _kActionNotifBaseId + (slot.abs() % _kAlertNotifSlots),
        title: title,
        body: body,
        latitude: latitude,
        longitude: longitude,
        logLabel: 'action',
      );

  /// Affichage commun d'une notification prioritaire (canal alertes).
  Future<void> _showHighPriorityNotification({
    required int notifId,
    required String title,
    required String body,
    required String logLabel,
    double? latitude,
    double? longitude,
  }) async {
    if (!_initialized) await init();
    if (!_isMobileSupported) return;

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    await _show(
      id: notifId,
      title: title,
      body: body,
      // Triangle d'alerte : signalement de danger à proximité.
      icon: kIconAlert,
      detailsFor: (icon) => NotificationDetails(
        android: AndroidNotificationDetails(
          _kAlertChannelId,
          'Alertes StreetPhare',
          channelDescription: 'Alertes critiques de danger à proximité.',
          icon: icon,
          importance: Importance.high,
          priority: Priority.high,
          color: const Color(0xFFE53935),
          autoCancel: true,
        ),
        iOS: iosDetails,
      ),
      payload: buildAlertPayload(latitude: latitude, longitude: longitude),
    );
    if (kDebugMode) debugPrint('[NotificationService] $logLabel: $title');
  }

  // --------------------------------------------------------------------------
  // Nettoyage des notifications dont la source a disparu
  // --------------------------------------------------------------------------

  /// Identifiant de notification associé au signalement [alertId].
  ///
  /// Même calcul que `showAlertNotification(id: alertId.hashCode)` : permet
  /// d'annuler la notification exacte du signalement lorsque sa source
  /// disparaît (purge TTL, rejet/suppression serveur, tombstone P2P, vote NON,
  /// base vidée…).
  static int alertNotificationIdFor(String alertId) =>
      _kAlertNotifBaseId + (alertId.hashCode.abs() % _kAlertNotifSlots);

  /// Ids de signalements présents dans [previouslyKnown] qui ne sont plus dans
  /// [currentlyPresent] : exactement les notifications à annuler.
  static Set<String> alertIdsToCleanup(
    Set<String> previouslyKnown,
    Iterable<String> currentlyPresent,
  ) =>
      previouslyKnown.difference(currentlyPresent.toSet());

  /// Annule la notification du signalement [alertId] (sa source a disparu).
  Future<void> cancelAlertNotification(String alertId) =>
      _cancelNotificationId(alertNotificationIdFor(alertId));

  /// Annule une notification fonctionnelle (voir [showActionNotification]).
  Future<void> cancelActionNotification({required int slot}) =>
      _cancelNotificationId(
          _kActionNotifBaseId + (slot.abs() % _kAlertNotifSlots));

  Future<void> _cancelNotificationId(int notifId) async {
    if (!_initialized) await init();
    if (!_isMobileSupported) return;
    try {
      await _plugin.cancel(id: notifId);
      if (kDebugMode) {
        debugPrint('[NotificationService] notification annulée (id=$notifId)');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[NotificationService] échec annulation id=$notifId: $e');
      }
    }
  }

  /// Purge les notifications de signalement **orphelines** : encore affichées
  /// alors que plus aucun signalement vivant ne leur correspond (source
  /// disparue pendant que l'application était fermée — purge TTL, rejet ou
  /// suppression côté serveur, tombstone reçu hors ligne…).
  ///
  /// [liveAlertIds] : ids des signalements encore vivants. Retourne le nombre
  /// de notifications supprimées.
  Future<int> purgeOrphanAlertNotifications(Set<String> liveAlertIds) async {
    if (!_initialized) await init();
    if (!_isMobileSupported) return 0;
    try {
      final liveSlots = liveAlertIds
          .map((id) => alertNotificationIdFor(id) - _kAlertNotifBaseId)
          .toSet();
      final active = await _plugin.getActiveNotifications();
      var removed = 0;
      for (final notif in active) {
        final notifId = notif.id;
        if (notifId == null) continue;
        final slot = notifId - _kAlertNotifBaseId;
        if (slot < 0 || slot >= _kAlertNotifSlots) continue;
        if (liveSlots.contains(slot)) continue;
        await _plugin.cancel(id: notifId);
        removed++;
      }
      if (kDebugMode && removed > 0) {
        debugPrint('[NotificationService] $removed notification(s) de '
            'signalement orpheline(s) supprimée(s)');
      }
      return removed;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[NotificationService] purge des orphelines impossible: $e');
      }
      return 0;
    }
  }

  // --------------------------------------------------------------------------
  // Notification de message P2P — Style Conversation Android
  // --------------------------------------------------------------------------

  /// Affiche une notification de style "Messagerie" pour un message Hive P2P.
  ///
  /// Utilise [MessagingStyleInformation] sur Android pour produire un aperçu
  /// conversationnel dans le volet de notifications (similaire à Android
  /// Messages ou Messenger). Sur iOS, affiche un titre/corps standard.
  ///
  /// Le canal Android dédié `messages_channel` est créé avec
  /// [Importance.max] et [Priority.high] pour forcer l'apparition
  /// d'un heads-up (bannière flottante) à chaque nouveau message.
  ///
  /// [message] : le message Hive reçu du réseau P2P.
  /// [summary] : texte de résumé pour le groupe de notifications
  ///   (ex: "3 nouveaux messages"). Si omis, pas de groupe.
  void showMessageNotification(
    HiveMessage message, {
    String? summary,
  }) async {
    if (!_initialized) await init();
    if (kIsWeb || !io.Platform.isAndroid) return;

    final notifId = _kMessageNotifBaseId + (message.id.hashCode % 1000).abs();

    // ── Identifier l'expéditeur ──────────────────────────────────────
    final Person sender = _buildSenderPerson(message);

    // ── Message affiché dans le volet conversationnel ────────────────
    final androidMessage = Message(
      message.content.length > 200
          ? '${message.content.substring(0, 200)}…'
          : message.content,
      message.sentAt.toLocal(),
      sender,
    );

    // ── Style conversationnel Android ─────────────────────────────────
    final messagingStyle = MessagingStyleInformation(
      const Person(
        name: 'StreetPhare Hive',
        key: 'hive_thread',
        bot: false,
      ),
      conversationTitle: 'Messages Hive',
      groupConversation: true,
      messages: <Message>[androidMessage],
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      categoryIdentifier: 'hive_message',
    );

    // ── Titre et corps ───────────────────────────────────────────────
    final title = message.isFromAdmin
        ? '📟 Poste de Contrôle (Admin)'
        : _senderDisplayName(message);

    final body = message.content.length > 200
        ? '${message.content.substring(0, 200)}…'
        : message.content;

    try {
      // ── Détails Android avec le canal dédié ──────────────────────────
      // Note: styleInformation est omis ici car il est déprécié dans v22.
      // Le style est passé via le paramètre dédié ci-dessous.
      await _show(
        id: notifId,
        title: summary ?? title,
        body: summary != null ? title : body,
        // Bulle de dialogue : message Hive P2P.
        icon: kIconMessage,
        detailsFor: (icon) => NotificationDetails(
          android: AndroidNotificationDetails(
            _kMessagesChannelId,
            'Messages',
            channelDescription:
                'Messages P2P reçus via le réseau Hive StreetPhare.',
            icon: icon,
            importance: Importance.max,
            priority: Priority.high,
            color: const Color(0xFFFFB300),
            autoCancel: true,
            category: AndroidNotificationCategory.message,
            styleInformation: messagingStyle,
            groupKey: 'hive_messages',
            setAsGroupSummary: summary != null,
          ),
          iOS: iosDetails,
        ),
        payload: 'message_tap:${message.id}',
      );
      if (kDebugMode) {
        debugPrint(
          '[NotificationService] message affiché: '
          '${message.id} (${message.isFromAdmin ? "admin" : "citoyen"})',
        );
      }
    } catch (e) {
      // Fallback silencieux : si le style conversationnel échoue
      // (ex: version Android trop ancienne), on retente sans style.
      if (kDebugMode) {
        debugPrint('[NotificationService] échec MessagingStyle, '
            'fallback simple: $e');
      }
      await _show(
        id: notifId,
        title: summary ?? title,
        body: body,
        icon: kIconMessage,
        detailsFor: (icon) => NotificationDetails(
          android: AndroidNotificationDetails(
            _kMessagesChannelId,
            'Messages',
            channelDescription:
                'Messages P2P reçus via le réseau Hive StreetPhare.',
            icon: icon,
            importance: Importance.max,
            priority: Priority.high,
            color: const Color(0xFFFFB300),
            autoCancel: true,
            category: AndroidNotificationCategory.message,
          ),
          iOS: iosDetails,
        ),
        payload: 'message_tap:${message.id}',
      );
    }
  }

  /// Construit l'objet [Person] représentant l'expéditeur du message.
  Person _buildSenderPerson(HiveMessage message) {
    if (message.isFromAdmin) {
      return const Person(
        name: 'Poste de Contrôle (Admin)',
        key: 'admin_sender',
        bot: false,
      );
    }

    // Citoyen anonyme : on tronque l'identifiant éphémère.
    final truncatedId = message.senderEphemeralId.length > 8
        ? '${message.senderEphemeralId.substring(0, 8)}…'
        : message.senderEphemeralId;

    return Person(
      name: 'Citoyen $truncatedId',
      key: message.senderEphemeralId,
      bot: false,
    );
  }

  /// Nom lisible pour l'expéditeur (utilisé dans le titre de la notification).
  String _senderDisplayName(HiveMessage message) {
    if (message.isFromAdmin) return '📟 Poste de Contrôle';

    final truncatedId = message.senderEphemeralId.length > 6
        ? message.senderEphemeralId.substring(0, 6)
        : message.senderEphemeralId;
    return '👤 Citoyen $truncatedId';
  }

  // --------------------------------------------------------------------------
  // Taps
  // --------------------------------------------------------------------------

  /// Construit le payload d'une notification d'alerte (signalement).
  ///
  /// Sans position : `alert_tap`. Avec position : `alert_tap:lat,lon`
  /// (6 décimales, précision ≈ 10 cm).
  @visibleForTesting
  static String buildAlertPayload({double? latitude, double? longitude}) {
    if (latitude == null || longitude == null) return _kAlertTapPayload;
    return '$_kAlertTapPayload:'
        '${latitude.toStringAsFixed(6)},${longitude.toStringAsFixed(6)}';
  }

  /// Extrait la position du signalement d'un payload de notification d'alerte.
  ///
  /// Retourne `null` si le payload n'est pas un `alert_tap`, s'il ne contient
  /// pas de position, ou si les coordonnées sont invalides.
  @visibleForTesting
  static LatLng? parseAlertTapPosition(String? payload) {
    if (payload == null) return null;
    if (payload != _kAlertTapPayload &&
        !payload.startsWith('$_kAlertTapPayload:')) {
      return null;
    }
    final separator = payload.indexOf(':');
    if (separator < 0) return null;
    final parts = payload.substring(separator + 1).split(',');
    if (parts.length != 2) return null;
    final latitude = double.tryParse(parts[0].trim());
    final longitude = double.tryParse(parts[1].trim());
    if (latitude == null || longitude == null) return null;
    if (latitude < -90 || latitude > 90) return null;
    if (longitude < -180 || longitude > 180) return null;
    return LatLng(latitude, longitude);
  }

  /// Traite le payload d'une notification touchée par l'utilisateur.
  ///
  /// Pour une notification d'alerte signalement portant une position, demande
  /// le centrage de la carte sur le signalement et ramène l'utilisateur sur
  /// la carte (dépile les écrans/dialogues ouverts au-dessus).
  void _handleTapPayload(String? payload) {
    final position = parseAlertTapPosition(payload);
    if (position == null) return;
    MapFocusService.instance.focusOn(position);
    final nav = navigatorKey.currentState;
    if (nav != null) {
      nav.popUntil((route) => route.isFirst);
    }
    if (kDebugMode) {
      debugPrint('[NotificationService] centrage carte sur le signalement → '
          '${position.latitude}, ${position.longitude}');
    }
  }

  void _onNotificationTap(NotificationResponse response) {
    if (kDebugMode) {
      debugPrint('[NotificationService] tap: payload=${response.payload}, '
          'action=${response.actionId}');
    }
    if (response.actionId == 'action_quit') {
      dismissPersistentNotification();
      return;
    }
    _handleTapPayload(response.payload);
  }

  /// Application lancée par le tap sur une notification (app terminée) :
  /// récupère le payload de lancement pour centrer la carte, le cas échéant.
  Future<void> _handleLaunchNotification() async {
    try {
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch == null || !launch.didNotificationLaunchApp) return;
      final payload = launch.notificationResponse?.payload;
      if (kDebugMode) {
        debugPrint('[NotificationService] lancement via notification : '
            'payload=$payload');
      }
      _handleTapPayload(payload);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[NotificationService] launch details indisponible : $e');
      }
    }
  }

  // --------------------------------------------------------------------------
  // Permissions
  // --------------------------------------------------------------------------

  Future<bool> requestPermissions() async {
    if (!_initialized) await init();

    if (!kIsWeb && io.Platform.isAndroid) {
      final impl = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      final granted = await impl?.requestNotificationsPermission();
      return granted ?? false;
    }

    if (!kIsWeb && io.Platform.isIOS) {
      final impl = _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
      final granted = await impl?.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
      return granted ?? false;
    }

    return true;
  }
}

// ============================================================================
// Types internes
// ============================================================================

/// Message bufferisé pour l'affichage groupé Hive.
class _BufferedMessage {
  const _BufferedMessage({
    required this.line,
    required this.receivedAt,
    required this.messageId,
  });

  /// Texte formaté pour l'affichage : « Expéditeur : contenu ».
  final String line;

  /// Horodatage de réception (UTC).
  final DateTime receivedAt;

  /// ID du message Hive d'origine (pour le payload de tap).
  final String messageId;
}

// ============================================================================
// Dialogue pédagogique d'autorisation arrière-plan
// ============================================================================

Future<void> showBackgroundPermissionDialog(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      backgroundColor: Theme.of(ctx).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          const Icon(Icons.battery_saver, color: Color(0xFFFFB300), size: 28),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              'Autorisation arrière-plan',
              style: TextStyle(
                color: Theme.of(ctx).colorScheme.onSurface,
                fontWeight: FontWeight.bold,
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
            Text(
              'Pour vous alerter même quand StreetPhare n\'est pas à '
              'l\'écran, l\'application a besoin de fonctionner '
              'en arrière-plan.',
              style: TextStyle(
                color: Theme.of(ctx).colorScheme.onSurface,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 16),
            _buildPermStep(
                ctx,
                '1',
                'Autoriser les notifications',
                'Une notification persistante "StreetPhare actif" '
                    'sera affichée. Vous pouvez la réduire.'),
            const SizedBox(height: 10),
            _buildPermStep(
                ctx,
                '2',
                'Désactiver l\'optimisation batterie',
                'Dans Paramètres → Batterie → StreetPhare → '
                    '"Sans restriction" (Android) ou '
                    '"Activité en arrière-plan" (iOS).'),
            const SizedBox(height: 10),
            _buildPermStep(
                ctx,
                '3',
                'Pourquoi c\'est important',
                'Sans cette autorisation, les alertes de danger '
                    'à proximité ne seront pas reçues en veille.'),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(
            'Plus tard',
            style: TextStyle(
              color: Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.6),
            ),
          ),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFFFB300),
            foregroundColor: Colors.black,
          ),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Autoriser'),
        ),
      ],
    ),
  );

  if (confirmed == true && context.mounted) {
    await NotificationService.instance.requestPermissions();
    await NotificationService.instance.showPersistentNotification();
  }
}

Widget _buildPermStep(BuildContext ctx, String num, String title, String desc) {
  final onSurface = Theme.of(ctx).colorScheme.onSurface;
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Container(
        width: 24,
        height: 24,
        decoration: const BoxDecoration(
          color: Color(0xFFFFB300),
          shape: BoxShape.circle,
        ),
        child: Center(
          child: Text(
            num,
            style: const TextStyle(
              color: Colors.black,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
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
              desc,
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.65),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    ],
  );
}
