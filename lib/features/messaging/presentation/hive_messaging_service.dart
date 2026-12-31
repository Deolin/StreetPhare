// lib/features/messaging/presentation/hive_messaging_service.dart
//
// Service de messagerie décentralisée basé sur l'infrastructure Hive P2P.
//
// [1] Architecture Réseau Hybride Asynchrone :
//     Le réseau local P2P (BLE Mesh / Wi-Fi Local) traite les données
//     en PRIORITÉ ABSOLUE. La propagation vers le serveur distant est
//     reléguée en arrière-plan via une tâche asynchrone non bloquante.
//
// [2] Messagerie filtrée & groupes temporaires :
//     - Blocage par UUID éphémère (filtre local invisible).
//     - Création de fils temporaires (30 min par défaut, configurable).
//     - Ajout de participants à un fil existant.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../network/network_coordinator.dart';
import '../../../services/connectivity_service.dart';
import '../../../services/notification_dedup_store.dart';
import '../../../services/notification_service.dart';
import '../../../services/sound_service.dart';
import '../../settings/data/app_preferences_store.dart';
import '../data/hive_block_service.dart';
import '../domain/models/hive_message.dart';
import '../domain/models/temp_thread.dart';

// ============================================================================
// Constants
// ============================================================================

/// Rayon de proximité pour le filtre "Messages proches uniquement" (mètres).
const double _kNearbyRadiusMeters = 300.0;

/// Durée de vie d'un message (purge automatique après ce délai).
const Duration _kMessageTtl = Duration(hours: 6);

/// Nombre maximum de messages en mémoire.
const int _kMaxMessages = 200;

/// Nombre maximum de messages dans la file d'attente outbox.
const int _kMaxOutboxSize = 50;

/// Clé SharedPreferences pour la file d'attente outbox.
const String _kOutboxKey = 'hive_msg_outbox_v1';

/// Fraîcheur maximale d'un message pour déclencher une notification : les
/// messages rejoués depuis le backlog serveur (`welcome`) au redémarrage sont
/// anciens et ne doivent pas être notifiés « comme s'ils venaient d'arriver ».
const Duration _kNotifyFreshness = Duration(minutes: 2);

// ============================================================================
// Signaux de synchronisation des fils temporaires
// ============================================================================

/// Types de signaux de synchronisation des fils temporaires diffusés sur le
/// maillage (invitation + ajout de participants).
class ThreadSignalKind {
  static const String invite = 'hive_thread_invite';
  static const String participants = 'hive_thread_participants';
}

/// Invitation reçue à rejoindre une discussion temporaire.
class IncomingThreadInvite {
  const IncomingThreadInvite({
    required this.thread,
    required this.fromEphemeralId,
  });

  /// Fil temporaire proposé.
  final TempThread thread;

  /// ID éphémère de l'émetteur de l'invitation.
  final String fromEphemeralId;

  /// Alias court de l'émetteur.
  String get fromAlias => fromEphemeralId.length >= 6
      ? fromEphemeralId.substring(0, 6)
      : fromEphemeralId;
}

// ============================================================================
// HiveMessagingService
// ============================================================================

/// Service singleton de messagerie P2P décentralisée.
///
/// Architecture réseau hybride :
///   PRIORITÉ 1 → Réseau local P2P (BLE Mesh / Wi-Fi Direct) — synchrone.
///   PRIORITÉ 2 → Serveur distant (adminServerUrl:4000) — tâche d'arrière-plan.
class HiveMessagingService extends ValueNotifier<List<HiveMessage>> {
  HiveMessagingService._() : super(const []);

  static final HiveMessagingService instance = HiveMessagingService._();

  /// Identifiant éphémère de cet appareil pour la session en cours.
  final String _localEphemeralId = _generateEphemeralId();

  /// Dernière invitation de discussion reçue (one-shot) — déclenche le
  /// dialogue de consentement quand l'application est au premier plan.
  final ValueNotifier<IncomingThreadInvite?> lastIncomingInvite =
      ValueNotifier<IncomingThreadInvite?>(null);

  /// Tous les messages reçus (avant filtrage), par ID.
  final Map<String, HiveMessage> _allMessages = {};

  /// Dernière liste filtrée en attente de publication : utilisée lorsque la
  /// notification doit être différée (le framework était en train de
  /// construire/mettre en page le frame courant).
  List<HiveMessage>? _pendingFiltered;

  /// `true` si une publication différée après frame est déjà programmée.
  bool _publishScheduled = false;

  /// Timer de purge automatique des messages expirés.
  Timer? _purgeTimer;

  /// File d'attente des messages dont l'envoi a échoué (outbox).
  /// Chaque entrée est une `Map<String, dynamic>` (sérialisation du message).
  final List<Map<String, dynamic>> _outbox = [];

  /// Timer de flush automatique de l'outbox.
  Timer? _outboxFlushTimer;

  /// Callback d'écoute de la connectivité (ChangeNotifier).
  VoidCallback? _onConnectivityChanged;

  bool _started = false;
  SharedPreferences? _prefs;

  // --------------------------------------------------------------------------
  // Démarrage / Arrêt
  // --------------------------------------------------------------------------

  /// Déclenché par le NetworkCoordinator lors du retour au premier plan.
  /// Flush l'outbox et force une synchronisation des messages admin.
  void syncOnForeground() {
    if (!_started) return;
    if (_outbox.isNotEmpty) {
      unawaited(_flushOutbox());
    }
    // Force une purge des messages expirés.
    _purgeExpired();
    if (kDebugMode) {
      debugPrint('[HiveMessaging] syncOnForeground: outbox flush + purge');
    }
  }

  /// Démarre le service (idempotent).
  void start() async {
    if (_started) return;
    _started = true;
    _prefs ??= await SharedPreferences.getInstance();
    // Historique persistant des messages déjà notifiés (anti-re-notification
    // du backlog serveur rejoué au redémarrage).
    await NotificationDedupStore.instance.load();
    _purgeTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) => _purgeExpired(),
    );
    // Charge les préférences de blocage.
    unawaited(HiveBlockService.instance.load());
    // Restaure l'outbox persistée.
    await _loadOutbox();
    // Flush immédiat de l'outbox (au cas où on aurait redémarré avec
    // des messages en attente).
    if (_outbox.isNotEmpty) {
      unawaited(_flushOutbox());
    }
    // Timer de flush périodique (toutes les 30 secondes).
    _outboxFlushTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => unawaited(_flushOutbox()),
    );
    // Écoute les changements de connectivité pour flusher l'outbox
    // dès qu'une connexion est rétablie.
    _onConnectivityChanged = () {
      if (!ConnectivityService.instance.isIsolated && _outbox.isNotEmpty) {
        unawaited(_flushOutbox());
      }
    };
    ConnectivityService.instance.addListener(_onConnectivityChanged!);
    debugPrint('[HiveMessaging] service démarré — id=$_localEphemeralId');
  }

  /// Arrête le service et libère les ressources.
  void stop() {
    _purgeTimer?.cancel();
    _purgeTimer = null;
    _outboxFlushTimer?.cancel();
    _outboxFlushTimer = null;
    if (_onConnectivityChanged != null) {
      ConnectivityService.instance.removeListener(_onConnectivityChanged!);
      _onConnectivityChanged = null;
    }
    _started = false;
  }

  // --------------------------------------------------------------------------
  // Outbox — file d'attente offline
  // --------------------------------------------------------------------------

  /// Restaure l'outbox depuis SharedPreferences.
  Future<void> _loadOutbox() async {
    _prefs ??= await SharedPreferences.getInstance();
    final raw = _prefs!.getStringList(_kOutboxKey) ?? [];
    _outbox.clear();
    for (final entry in raw) {
      try {
        final map = jsonDecode(entry) as Map<String, dynamic>;
        _outbox.add(map);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[HiveMessaging] erreur restauration outbox: $e');
        }
      }
    }
    if (kDebugMode && _outbox.isNotEmpty) {
      debugPrint('[HiveMessaging] outbox chargée: ${_outbox.length} messages');
    }
  }

  /// Persiste l'outbox dans SharedPreferences.
  Future<void> _persistOutbox() async {
    _prefs ??= await SharedPreferences.getInstance();
    final raw = _outbox.map((m) => jsonEncode(m)).toList();
    await _prefs!.setStringList(_kOutboxKey, raw);
  }

  /// Ajoute un message à l'outbox et le persiste.
  void _enqueueOutbox(Map<String, dynamic> messageJson) {
    if (_outbox.length >= _kMaxOutboxSize) {
      _outbox.removeAt(0); // FIFO : supprime le plus ancien.
    }
    _outbox.add(messageJson);
    unawaited(_persistOutbox());
    if (kDebugMode) {
      debugPrint(
          '[HiveMessaging] message mis en outbox (${_outbox.length} en attente)');
    }
  }

  /// Retire un message de l'outbox.
  void _dequeueOutbox(Map<String, dynamic> messageJson) {
    _outbox.remove(messageJson);
    unawaited(_persistOutbox());
  }

  /// Vide la file d'attente outbox : retente l'envoi de chaque message
  /// en attente. Appelé périodiquement et lors du retour de connexion.
  Future<void> _flushOutbox() async {
    if (_outbox.isEmpty) return;
    if (kDebugMode) {
      debugPrint('[HiveMessaging] flush outbox: ${_outbox.length} messages');
    }
    // Copie pour éviter la modification concurrente.
    final pending = List<Map<String, dynamic>>.from(_outbox);
    for (final msg in pending) {
      try {
        await NetworkCoordinator.instance.broadcastHiveMessage(
          msg,
          localPriorityOnly: false,
        );
        // Succès → retire de l'outbox.
        _dequeueOutbox(msg);
      } catch (e) {
        // Échec → le message reste dans l'outbox, sera retenté plus tard.
        if (kDebugMode) {
          debugPrint('[HiveMessaging] échec flush outbox: $e');
        }
      }
    }
  }

  /// Nettoie l'outbox des messages expirés (TTL dépassé).
  void _purgeOutboxExpired() {
    final now = DateTime.now().toUtc();
    final before = _outbox.length;
    _outbox.removeWhere((msg) {
      try {
        final ts = DateTime.parse(msg['sent_at'] as String? ?? '');
        return now.difference(ts) > _kMessageTtl;
      } catch (_) {
        return true; // Donnée corrompue → supprimer.
      }
    });
    if (_outbox.length != before) {
      unawaited(_persistOutbox());
    }
  }

  // --------------------------------------------------------------------------
  // Diffusion d'un message — [1] PRIORITÉ LOCALE P2P
  // --------------------------------------------------------------------------

  /// Diffuse un message textuel sur le réseau Hive P2P.
  ///
  /// Ordre de priorité strict :
  ///   1. Affichage local immédiat (UI non bloquante).
  ///   2. Propagation P2P locale (BLE Mesh / Wi-Fi Direct) — synchrone.
  ///   3. Propagation vers le serveur distant — tâche d'arrière-plan.
  void broadcast({
    required String content,
    LatLng? userPosition,
    HiveMessageType type = HiveMessageType.text,
    String? threadId,
  }) {
    if (content.trim().isEmpty) return;
    final trimmed =
        content.trim().substring(0, min(content.trim().length, 500));

    final msg = HiveMessage(
      id: _generateMessageId(),
      senderEphemeralId: _localEphemeralId,
      content: trimmed,
      type: type,
      sentAt: DateTime.now().toUtc(),
      latitude: userPosition?.latitude,
      longitude: userPosition?.longitude,
      isFromAdmin: false,
      threadId: threadId,
    );

    // PRIORITÉ 1 : Affichage local immédiat.
    _allMessages[msg.id] = msg;
    _trimToLimit();
    _emitFiltered(userPosition: userPosition);

    // PRIORITÉ 2 : Diffusion P2P locale + propagation serveur distant
    // dans une tâche d'arrière-plan (unawaited = non bloquant pour l'UI).
    unawaited(_broadcastWithPriority(msg));
    debugPrint('[HiveMessaging] message diffusé localement: ${msg.id}');
  }

  /// Version de broadcast qui accepte un message déjà construit
  /// (utilisé pour retenter l'envoi depuis l'outbox).
  void broadcastExisting(HiveMessage msg) {
    _allMessages[msg.id] = msg;
    _trimToLimit();
    _emitFiltered();
    unawaited(_broadcastWithPriority(msg));
  }

  /// Pipeline de broadcast hiérarchique :
  ///   1. Réseau local P2P (BLE Mesh / Wi-Fi) — prioritaire.
  ///   2. Serveur distant — tâche d'arrière-plan non bloquante.
  Future<void> _broadcastWithPriority(HiveMessage msg) async {
    bool anySuccess = false;
    // Étape 1 : broadcast P2P local via NetworkCoordinator.
    try {
      await NetworkCoordinator.instance.broadcastHiveMessage(
        msg.toJson(),
        localPriorityOnly: true, // Signale au coordinator : réseau local ONLY.
      );
      anySuccess = true;
    } catch (e) {
      debugPrint('[HiveMessaging] échec broadcast P2P local: $e');
    }

    // Étape 2 (arrière-plan) : propagation vers le serveur distant.
    // Complètement détaché de l'UI.
    unawaited(_propagateToRemoteServer(msg, markSuccess: anySuccess));
  }

  /// Propagation asynchrone (background) vers le serveur distant.
  ///
  /// Si [markSuccess] est true, indique que l'étape locale a déjà
  /// réussi. Seule l'étape distante est tentée.
  /// Si l'étape distante échoue alors que l'étape locale a aussi
  /// échoué, le message est placé dans l'outbox pour retry ultérieur.
  Future<void> _propagateToRemoteServer(HiveMessage msg,
      {bool markSuccess = false}) async {
    try {
      await NetworkCoordinator.instance.broadcastHiveMessage(
        msg.toJson(),
        localPriorityOnly: false, // Toutes les destinations.
      );
      // Succès total : on ne fait rien, message déjà diffusé.
    } catch (e) {
      debugPrint('[HiveMessaging] échec propagation serveur distant: $e');
      // Si NEITHER local NOR distant n'a réussi → outbox.
      if (!markSuccess) {
        _enqueueOutbox(msg.toJson());
      }
    }
  }

  // --------------------------------------------------------------------------
  // Fils temporaires (discussions de groupe)
  // --------------------------------------------------------------------------

  /// Démarre une discussion temporaire avec les cibles [ephemeralIds], inclut
  /// automatiquement le device local, puis notifie les cibles sur le maillage.
  TempThread startThreadWith(List<String> ephemeralIds) {
    final participants = <String>{
      _localEphemeralId,
      ...ephemeralIds.where((id) => id.isNotEmpty && id != _localEphemeralId),
    };
    final thread = HiveBlockService.instance.createThread(
      participantIds: participants,
    );
    unawaited(_broadcastThreadSync(ThreadSignalKind.invite, thread));
    return thread;
  }

  /// Ajoute [ephemeralId] à la discussion active et notifie la cible.
  /// Retourne le fil mis à jour, ou null si aucun fil actif.
  TempThread? addParticipantToThread(String ephemeralId) {
    final actives = HiveBlockService.instance.activeThreads;
    if (actives.isEmpty) return null;
    final thread = actives.first;
    final updated = HiveBlockService.instance.addParticipants(
      thread.id,
      {_localEphemeralId, ephemeralId},
    );
    if (updated != null) {
      unawaited(_broadcastThreadSync(
        ThreadSignalKind.participants,
        updated,
      ));
    }
    return updated;
  }

  /// Traite un signal de synchronisation de fil reçu depuis le maillage.
  void handleIncomingThreadSync(Map<String, dynamic> json) {
    final kind = json['kind'] as String?;
    final payload = json['payload'] as Map<String, dynamic>?;
    if (payload == null) return;

    final thread = TempThread.fromMap(payload);
    if (thread.id.isEmpty) return;

    // Ne traite que si ce fil nous concerne.
    final toEph = payload['to'] as String?;
    final isTargeted = (toEph != null && toEph == _localEphemeralId) ||
        thread.participantIds.contains(_localEphemeralId);
    if (!isTargeted) return;

    final existed = HiveBlockService.instance.threadById(thread.id) != null;
    HiveBlockService.instance.upsertThread(thread);

    // Notification de la première invitation uniquement.
    if (kind == ThreadSignalKind.invite && !existed) {
      final fromEph = (json['sender_id'] as String?) ?? '';
      _notifyThreadInvite(thread, fromEph);
    }
  }

  void _notifyThreadInvite(TempThread thread, String fromEphemeralId) {
    if (_isInForeground) {
      // La mutation du notifieur déclenche l'affichage du dialogue
      // d'invitation (`showDialog` → `Navigator.push`) : jamais pendant une
      // phase de build, sinon `setState() or markNeedsBuild() called during
      // build`.
      _runOutsideBuild(() {
        lastIncomingInvite.value = IncomingThreadInvite(
          thread: thread,
          fromEphemeralId: fromEphemeralId,
        );
      });
    } else {
      unawaited(NotificationService.instance.showAlertNotification(
        title: 'Discussion de groupe',
        body: 'Un utilisateur vous invite à rejoindre une discussion.',
        id: 46,
      ));
    }
  }

  Future<void> _broadcastThreadSync(String kind, TempThread thread) async {
    try {
      await NetworkCoordinator.instance.broadcastThreadSignal(
        thread.toMap(),
        kind: kind,
      );
    } catch (e) {
      debugPrint('[HiveMessaging] échec diffusion $kind : $e');
    }
  }

  /// `true` si l'application est au premier plan (état `resumed`).
  bool get _isInForeground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  /// Garantit qu'un fil porté par un message entrant est visible localement :
  /// on inscrit le fil (et son émetteur) si on ne le connaît pas encore.
  void _ensureThreadVisible(String threadId, String senderId) {
    final existing = HiveBlockService.instance.threadById(threadId);
    if (existing != null) {
      if (!existing.participantIds.contains(senderId)) {
        HiveBlockService.instance.addParticipants(
          threadId,
          {senderId, _localEphemeralId},
        );
      }
      return;
    }
    final thread = TempThread(
      id: threadId,
      createdAt: DateTime.now().toUtc(),
      durationMinutes: HiveBlockService.instance.threadDurationMinutes,
      participantIds: {senderId, _localEphemeralId},
      color: HiveBlockService.instance.nextAutoColor,
    );
    HiveBlockService.instance.upsertThread(thread);
  }

  // --------------------------------------------------------------------------
  // Réception d'un message distant
  // --------------------------------------------------------------------------

  /// Appelé par le transport P2P lorsqu'un message est reçu d'un pair.
  void receiveRemote(
    Map<String, dynamic> json, {
    LatLng? localPosition,
  }) {
    try {
      final msg = HiveMessage.fromJson(json);
      if (msg.id.isEmpty) return;

      // Déduplication.
      if (_allMessages.containsKey(msg.id)) {
        debugPrint('[HiveMessaging] message dupliqué ignoré: ${msg.id}');
        return;
      }

      // [2] Filtrage des utilisateurs bloqués.
      if (HiveBlockService.instance.isBlocked(msg.senderEphemeralId)) {
        debugPrint(
            '[HiveMessaging] message filtré (user bloqué): ${msg.senderEphemeralId}');
        return;
      }

      // Auto-joindre les fils inconnus portés par les messages entrants :
      // l'utilisateur doit pouvoir VOIR les messages d'une discussion créée
      // par un autre pair, même s'il n'a pas reçu l'invitation.
      final tid = msg.threadId;
      if (tid != null && tid.isNotEmpty) {
        _ensureThreadVisible(tid, msg.senderEphemeralId);
      }

      _allMessages[msg.id] = msg;
      _trimToLimit();
      _emitFiltered(userPosition: localPosition);

      // ── Notification native groupée ──────────────────────────────
      // Enqueue le message dans le buffer de NotificationService.
      // Les messages sont regroupés (debounce 1.5s) dans une seule
      // notification Inbox avec défilement/historique des derniers
      // messages reçus. Remplace l'ancien showMessageNotification()
      // qui créait une notification distincte par message.
      //
      // Deux garde-fous contre les notifications parasites au redémarrage :
      //   * un message déjà notifié (session précédente incluse, mémoire
      //     persistante [NotificationDedupStore]) ne re-notifie jamais —
      //     le backlog serveur rejoue les mêmes messages à chaque reconnexion ;
      //   * un message ancien (rejoué depuis le backlog) n'est pas notifié
      //     comme s'il venait d'arriver.
      final isNewNotification =
          NotificationDedupStore.instance.markMessageSeen(msg.id);
      final isFresh =
          DateTime.now().toUtc().difference(msg.sentAt) <= _kNotifyFreshness;
      if (isNewNotification && isFresh) {
        NotificationService.instance.enqueueHiveMessage(msg);
        // Son de message (premier plan uniquement).
        unawaited(SoundService.instance.play(AppSound.message));
      }
    } catch (e) {
      debugPrint('[HiveMessaging] erreur réception: $e');
    }
  }

  // --------------------------------------------------------------------------
  // Filtrage
  // --------------------------------------------------------------------------

  /// Applique le filtre de messagerie configuré dans [AppPreferencesStore]
  /// et émet la liste filtrée via le [ValueNotifier].
  void _emitFiltered({LatLng? userPosition}) {
    final filter = AppPreferencesStore.instance.value.messageFilter;
    final now = DateTime.now().toUtc();

    final filtered = _allMessages.values.where((msg) {
      // Filtre : messages expirés.
      if (now.difference(msg.sentAt) > _kMessageTtl) return false;

      // [2] Filtre : utilisateurs bloqués (filtrage en temps réel).
      if (HiveBlockService.instance.isBlocked(msg.senderEphemeralId)) {
        return false;
      }

      // Filtre par type configuré dans les préférences.
      switch (filter) {
        case MessageFilter.all:
          return true;

        case MessageFilter.nearbyOnly:
          if (userPosition == null || msg.position == null) return true;
          final dist = _haversineMeters(userPosition, msg.position!);
          return dist <= _kNearbyRadiusMeters;

        case MessageFilter.adminOnly:
          return msg.isFromAdmin;

        case MessageFilter.alertOnly:
          return msg.type == HiveMessageType.alert;
      }
    }).toList()
      ..sort((a, b) => b.sentAt.compareTo(a.sentAt)); // Plus récent en premier.

    _publishFiltered(filtered);
  }

  /// Rafraîchit la liste filtrée avec la position actuelle.
  void refreshFilter({LatLng? userPosition}) {
    _emitFiltered(userPosition: userPosition);
  }

  // --------------------------------------------------------------------------
  // Publication sûre du ValueNotifier
  // --------------------------------------------------------------------------

  /// Publie [filtered] via le [ValueNotifier] sans jamais notifier pendant une
  /// phase de build/layout du framework.
  ///
  /// Deux garde-fous :
  ///   * aucun événement si la liste est identique à [value] (évite des
  ///     rebuilds inutiles — ex. `refreshFilter()` appelé à l'ouverture d'un
  ///     écran alors que le filtre n'a rien changé) ;
  ///   * si le framework est en train de construire les widgets (ou de les
  ///     mettre en page), la notification est différée après le frame courant.
  ///     Sans cela, l'ouverture d'une route (`_ModalScopeState` construit la
  ///     page dans un `Builder`) dont le `initState` rafraîchit le filtre
  ///     marque comme « dirty » le `ValueListenableBuilder<List<HiveMessage>>`
  ///     d'un écran de messagerie déjà monté dans une autre route → exception
  ///     `setState() or markNeedsBuild() called during build`.
  void _publishFiltered(List<HiveMessage> filtered) {
    // Une publication différée est déjà en file : on mémorise la dernière
    // liste calculée (elle remplace la précédente, plus récente).
    if (_publishScheduled) {
      _pendingFiltered = filtered;
      return;
    }
    if (_sameMessages(value, filtered)) return;

    if (_isInBuildPhase) {
      _pendingFiltered = filtered;
      _publishScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _publishScheduled = false;
        final pending = _pendingFiltered;
        _pendingFiltered = null;
        if (pending != null) _publishFiltered(pending);
      });
      return;
    }

    value = filtered;
  }

  /// Exécute [fn] immédiatement, sauf si le framework est en train de
  /// construire (ou de mettre en page) le frame courant : [fn] est alors
  /// différée après le frame.
  void _runOutsideBuild(VoidCallback fn) {
    if (_isInBuildPhase) {
      SchedulerBinding.instance.addPostFrameCallback((_) => fn());
    } else {
      fn();
    }
  }

  /// `true` lorsque le framework exécute la phase de build/layout/paint du
  /// frame courant (`persistentCallbacks`).
  bool get _isInBuildPhase =>
      SchedulerBinding.instance.schedulerPhase ==
      SchedulerPhase.persistentCallbacks;

  /// `true` si [a] et [b] contiennent exactement les mêmes messages (même
  /// ordre, mêmes instances : les messages en mémoire ne sont jamais mutés).
  static bool _sameMessages(List<HiveMessage> a, List<HiveMessage> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  // --------------------------------------------------------------------------
  // Effacement d'urgence (PANIC) — aucune trace de conversation
  // --------------------------------------------------------------------------

  /// Efface TOUS les messages (mémoire + outbox persistée), les fils temporaires
  /// et la liste des utilisateurs bloqués.
  ///
  /// Appelé par l'effacement d'urgence (`EmergencyWipeService`) : en cas
  /// d'arrestation, aucune conversation ni identifiant de participant ne doit
  /// rester sur l'appareil.
  Future<void> wipeAll() async {
    _allMessages.clear();
    _outbox.clear();
    _pendingFiltered = null;
    lastIncomingInvite.value = null;
    _runOutsideBuild(() => value = const []);
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.remove(_kOutboxKey);
    await HiveBlockService.instance.wipeAll();
    debugPrint('[HiveMessaging] effacement d\'urgence — 0 message conservé');
  }

  // --------------------------------------------------------------------------
  // Purge des messages expirés
  // --------------------------------------------------------------------------

  void _purgeExpired() {
    final now = DateTime.now().toUtc();
    _allMessages.removeWhere(
      (_, msg) => now.difference(msg.sentAt) > _kMessageTtl,
    );
    _purgeOutboxExpired();
    _emitFiltered();
    debugPrint(
        '[HiveMessaging] purge — ${_allMessages.length} messages conservés');
  }

  void _trimToLimit() {
    if (_allMessages.length <= _kMaxMessages) return;
    final sorted = _allMessages.values.toList()
      ..sort((a, b) => a.sentAt.compareTo(b.sentAt));
    final toRemove = sorted.take(_allMessages.length - _kMaxMessages);
    for (final msg in toRemove) {
      _allMessages.remove(msg.id);
    }
  }

  // --------------------------------------------------------------------------
  // Utilitaires
  // --------------------------------------------------------------------------

  static String _generateEphemeralId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(8, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String _generateMessageId() {
    final rng = Random.secure();
    final ts = DateTime.now().millisecondsSinceEpoch.toRadixString(16);
    final rand = List<int>.generate(4, (_) => rng.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '$ts-$rand';
  }

  /// Distance Haversine approchée entre deux points GPS (en mètres).
  static double _haversineMeters(LatLng a, LatLng b) {
    const r = 6371000.0;
    final dLat = (b.latitude - a.latitude) * pi / 180.0;
    final dLng = (b.longitude - a.longitude) * pi / 180.0;
    final sinDLat = sin(dLat / 2);
    final sinDLng = sin(dLng / 2);
    final cosA = cos(a.latitude * pi / 180.0);
    final cosB = cos(b.latitude * pi / 180.0);
    final h = sinDLat * sinDLat + cosA * cosB * sinDLng * sinDLng;
    return 2.0 * r * asin(sqrt(h));
  }

  /// Identifiant éphémère de cet appareil (lecture seule).
  String get localEphemeralId => _localEphemeralId;
}
