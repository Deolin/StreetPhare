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
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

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

    final androidDetails = AndroidNotificationDetails(
      _kMessagesChannelId,
      'Messages',
      channelDescription: 'Messages P2P reçus via le réseau Hive StreetPhare.',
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
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      categoryIdentifier: 'hive_message',
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    try {
      await _plugin.show(
        id: _kHiveGroupNotifId,
        title: title,
        body: summaryLine,
        notificationDetails: details,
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
      await _plugin.show(
        id: _kHiveGroupNotifId,
        title: title,
        body: lines.join('\n'),
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            _kMessagesChannelId,
            'Messages',
            channelDescription:
                'Messages P2P reçus via le réseau Hive StreetPhare.',
            importance: Importance.max,
            priority: Priority.high,
            color: Color(0xFFFFB300),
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

  Future<void> init() async {
    if (_initialized) return;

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
    const androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');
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
  // Notification persistante "StreetPhare actif"
  // --------------------------------------------------------------------------

  Future<void> showPersistentNotification() async {
    if (!_initialized) await init();
    if (kIsWeb ||
        !(io.Platform.isAndroid || io.Platform.isIOS || io.Platform.isMacOS)) {
      return;
    }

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

    const androidDetails = AndroidNotificationDetails(
      _kPersistentChannelId,
      'StreetPhare Actif',
      channelDescription:
          'Indique que StreetPhare surveille activement votre zone.',
      importance: Importance.low,
      priority: Priority.low,
      ongoing: true,
      autoCancel: false,
      showWhen: false,
      color: Color(0xFFFFB300),
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction(
          'action_quit',
          'Quitter',
          cancelNotification: true,
          showsUserInterface: false,
        ),
      ],
    );

    const iosDetails = DarwinNotificationDetails(
      categoryIdentifier: 'streetphare_persistent',
      presentAlert: false,
      presentBadge: false,
      presentSound: false,
    );

    const details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _plugin.show(
      id: _kPersistentNotifId,
      title: '🔦 StreetPhare est actif',
      body: 'Surveillance de votre zone en cours. Appuyez pour ouvrir.',
      notificationDetails: details,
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
  Future<void> showBackgroundStopWarning() async {
    if (!_initialized) await init();
    if (kIsWeb || !(io.Platform.isAndroid || io.Platform.isIOS)) return;

    const androidDetails = AndroidNotificationDetails(
      _kBackgroundStopChannelId,
      'Surveillance interrompue',
      channelDescription:
          "Avertit que la surveillance s'arrête quand StreetPhare passe en "
          'arrière-plan sans service de surveillance actif.',
      importance: Importance.high,
      priority: Priority.high,
      color: Color(0xFFFFB300),
      autoCancel: true,
      category: AndroidNotificationCategory.status,
    );
    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: false,
      presentSound: true,
    );
    const details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _plugin.show(
      id: _kBackgroundStopNotifId,
      title: '⚠️ Surveillance interrompue',
      body: 'StreetPhare est en arrière-plan sans surveillance active : vous '
          'ne recevrez plus d\'alertes. Activez la surveillance en '
          'arrière-plan dans les réglages pour rester prévenu(e).',
      notificationDetails: details,
      payload: 'background_stop_warning',
    );

    if (kDebugMode) {
      debugPrint(
          '[NotificationService] avertissement surveillance interrompue');
    }
  }

  /// Retire l'avertissement « surveillance interrompue » (retour au premier
  /// plan ou nouvel avertissement à venir).
  Future<void> dismissBackgroundStopWarning() async {
    if (!_initialized) await init();
    await _plugin.cancel(id: _kBackgroundStopNotifId);
  }

  // --------------------------------------------------------------------------
  // Notification persistante d'isolement réseau
  // --------------------------------------------------------------------------

  /// Affiche une notification persistante (ongoing) tant que l'appareil est
  /// isolé (aucun pair Hive ET aucun serveur joignable).
  Future<void> showIsolationNotification() async {
    if (!_initialized) await init();
    if (kIsWeb || !(io.Platform.isAndroid || io.Platform.isIOS)) return;

    const androidDetails = AndroidNotificationDetails(
      _kIsolationChannelId,
      'Isolement réseau',
      channelDescription:
          "Vous avertit quand vous n'êtes plus connecté au réseau StreetPhare "
          '(Hive ou serveur).',
      importance: Importance.high,
      priority: Priority.high,
      ongoing: true,
      autoCancel: false,
      showWhen: false,
      color: Color(0xFFF85149),
    );
    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );
    const details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _plugin.show(
      id: _kIsolationNotifId,
      title: 'Attention, vous êtes isolé',
      body: "Vous n'êtes plus connecté aux autres.",
      notificationDetails: details,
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
  }) async {
    if (!_initialized) await init();
    if (kIsWeb || !(io.Platform.isAndroid || io.Platform.isIOS)) return;

    final notifId = _kAlertNotifBaseId + (id % 100);

    const androidDetails = AndroidNotificationDetails(
      _kAlertChannelId,
      'Alertes StreetPhare',
      channelDescription: 'Alertes critiques de danger à proximité.',
      importance: Importance.high,
      priority: Priority.high,
      color: Color(0xFFE53935),
      autoCancel: true,
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    const details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _plugin.show(
      id: notifId,
      title: title,
      body: body,
      notificationDetails: details,
      payload: buildAlertPayload(latitude: latitude, longitude: longitude),
    );
    if (kDebugMode) debugPrint('[NotificationService] alerte: $title');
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

    // ── Détails Android avec le canal dédié ──────────────────────────
    // Note: styleInformation est omis ici car il est déprécié dans v22.
    // Le style est passé via le paramètre dédié ci-dessous.
    final androidDetails = AndroidNotificationDetails(
      _kMessagesChannelId,
      'Messages',
      channelDescription: 'Messages P2P reçus via le réseau Hive StreetPhare.',
      importance: Importance.max,
      priority: Priority.high,
      color: const Color(0xFFFFB300),
      autoCancel: true,
      category: AndroidNotificationCategory.message,
      styleInformation: messagingStyle,
      groupKey: 'hive_messages',
      setAsGroupSummary: summary != null,
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      categoryIdentifier: 'hive_message',
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    // ── Titre et corps ───────────────────────────────────────────────
    final title = message.isFromAdmin
        ? '📟 Poste de Contrôle (Admin)'
        : _senderDisplayName(message);

    final body = message.content.length > 200
        ? '${message.content.substring(0, 200)}…'
        : message.content;

    try {
      await _plugin.show(
        id: notifId,
        title: summary ?? title,
        body: summary != null ? title : body,
        notificationDetails: details,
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
      await _plugin.show(
        id: notifId,
        title: summary ?? title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            _kMessagesChannelId,
            'Messages',
            channelDescription:
                'Messages P2P reçus via le réseau Hive StreetPhare.',
            importance: Importance.max,
            priority: Priority.high,
            color: Color(0xFFFFB300),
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
