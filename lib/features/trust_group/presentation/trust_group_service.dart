// lib/features/trust_group/presentation/trust_group_service.dart
//
// Service de « groupe de confiance ».
//
// Permet à un groupe d'amis de se repérer dans la foule :
//   - Chaque membre possède un « ID secondaire fixe » (stable, partagé
//     hors-ligne) distinct de l'ID éphémère rotatif du réseau P2P.
//   - Chaque membre diffuse périodiquement sa position sur le maillage
//     P2P LOCAL (BLE / Wi-Fi Direct), sans passer par un serveur.
//   - La position n'est affichée que si l'ID fixe émetteur figure dans
//     la liste de confiance de l'appareil récepteur.
//
// PANIC : dissout instantanément le groupe (protection, pas punition) :
//   1. Efface localement les IDs fixes des autres → leurs positions
//      disparaissent immédiatement de la carte.
//   2. Diffuse un signal `trust_rotate` : chaque ami fait tourner son
//      propre ID fixe vers un nouveau.
//   3. Fait également tourner l'ID fixe local (anti-pistage).

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../network/network_coordinator.dart';
import '../../../services/notification_service.dart';
import '../../messaging/presentation/hive_messaging_service.dart';
import '../domain/models/follow_request.dart';
import '../domain/models/friend_position.dart';
import '../domain/models/trust_group_member.dart';
import 'trust_group_photo_store.dart';

/// Types de signaux du groupe de confiance diffusés sur le maillage.
class TrustSignalKind {
  static const String position = 'trust_position';
  static const String rotate = 'trust_rotate';
  static const String followRequest = 'trust_follow_request';
  static const String followAccept = 'trust_follow_accept';

  /// Profil partagé d'un membre : pseudo + photo (miniature).
  static const String profile = 'trust_profile';
}

/// Service singleton de groupe de confiance.
class TrustGroupService {
  TrustGroupService._();
  static final TrustGroupService instance = TrustGroupService._();

  static const String _kMyFixedId = 'trust_group_my_fixed_id';
  static const String _kMembers = 'trust_group_members';
  static const String _kMyAlias = 'trust_group_my_alias';
  static const String _kShareChoice = 'trust_group_share_choice';
  static const String _kPendingFollowRequests =
      'trust_group_pending_follow_requests';

  /// Intervalle de diffusion de la position locale.
  static const Duration broadcastInterval = Duration(seconds: 15);

  /// Intervalle du « check ponctuel » : vérifie que l'état réel du partage
  /// correspond au choix de l'utilisateur et répare les incohérences.
  static const Duration sharingCheckInterval = Duration(seconds: 20);

  String _myFixedId = '';
  String _myAlias = 'Ami';
  bool _loaded = false;

  /// Choix EXPLICITE de l'utilisateur pour le partage de position :
  /// `'on'`, `'off'`, ou `null` (jamais exprimé → les démarrages automatiques
  /// liés aux demandes de suivi sont autorisés).
  String? _shareChoice;

  /// Liste de confiance (alias + ID fixe de chaque ami).
  final ValueNotifier<List<TrustGroupMember>> members =
      ValueNotifier<List<TrustGroupMember>>(const []);

  /// Positions reçues des amis de confiance (fixedId → position).
  final ValueNotifier<Map<String, FriendPosition>> positions =
      ValueNotifier<Map<String, FriendPosition>>({});

  /// Notifieur du partage effectif (utilisé par l'UI pour refléter l'état
  /// réel de diffusion).
  final ValueNotifier<bool> sharingNotifier = ValueNotifier<bool>(false);

  /// `true` si le partage de position est réellement actif (diffusion en
  /// cours).
  bool get sharingEnabled => sharingNotifier.value;

  /// Notifieur du pseudo local (pseudo partagé avec la photo).
  final ValueNotifier<String> myPseudoNotifier = ValueNotifier<String>('Ami');

  Timer? _broadcastTimer;

  /// Timer du « check ponctuel » de cohérence du partage.
  Timer? _sharingCheckTimer;

  /// Dernière diffusion effective de la position (pour l'indicateur UI).
  DateTime? _lastBroadcastAt;
  DateTime? get lastBroadcastAt => _lastBroadcastAt;

  /// ID secondaire fixe de CET appareil (à partager avec ses amis).
  String get myFixedId => _myFixedId;
  bool get isLoaded => _loaded;

  /// Pseudonyme local partagé aux amis de confiance (avec la photo).
  String get myPseudo => _myAlias;

  /// Ancien nom de [myPseudo] (compatibilité).
  String get myAlias => _myAlias;

  /// Vrai si l'utilisateur a explicitement coupé le partage de position
  /// (les démarrages automatiques sont alors refusés).
  bool get isSharingExplicitlyDisabled => _shareChoice == 'off';

  /// Vrai si l'utilisateur a explicitement activé le partage de position.
  bool get isSharingExplicitlyEnabled => _shareChoice == 'on';

  /// Demandes de suivi reçues, en attente d'acceptation/refus (persistées).
  final ValueNotifier<List<FollowRequest>> pendingFollowRequests =
      ValueNotifier<List<FollowRequest>>(const []);

  /// Dernière demande reçue (one-shot) : déclenche le dialogue de
  /// consentement quand l'application est au premier plan.
  final ValueNotifier<FollowRequest?> lastIncomingRequest =
      ValueNotifier<FollowRequest?>(null);

  /// Révision incrémentée à chaque changement de photo (profil ou ami) pour
  /// que l'UI (écran + marqueurs de la carte) se rafraîchisse immédiatement.
  final ValueNotifier<int> photosRevision = ValueNotifier<int>(0);

  /// Charge l'ID fixe et la liste de confiance depuis SharedPreferences.
  Future<void> init() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      _myFixedId = prefs.getString(_kMyFixedId) ?? '';
      if (_myFixedId.isEmpty) {
        _myFixedId = _generateFixedId();
        await prefs.setString(_kMyFixedId, _myFixedId);
      }
      _myAlias = prefs.getString(_kMyAlias) ?? 'Ami';
      myPseudoNotifier.value = _myAlias;
      _shareChoice = prefs.getString(_kShareChoice);

      final rawMembers = prefs.getString(_kMembers);
      if (rawMembers != null && rawMembers.isNotEmpty) {
        final list = jsonDecode(rawMembers) as List<dynamic>;
        members.value = list
            .whereType<Map<String, dynamic>>()
            .map(TrustGroupMember.fromJson)
            .where((m) => m.fixedId.isNotEmpty)
            .toList();
      }

      final rawPending = prefs.getString(_kPendingFollowRequests);
      if (rawPending != null && rawPending.isNotEmpty) {
        final list = jsonDecode(rawPending) as List<dynamic>;
        pendingFollowRequests.value = list
            .whereType<Map<String, dynamic>>()
            .map(FollowRequest.fromJson)
            .where((r) => r.fromFixedId.isNotEmpty)
            .toList();
      }
      _loaded = true;
      debugPrint('[TrustGroup] chargé — myFixedId=$_myFixedId '
          '(${members.value.length} membres)');

      // Choix utilisateur persisté : reprise du partage s'il l'avait
      // explicitement activé, et démarrage du « check ponctuel » qui garantit
      // que l'état réel de diffusion reste conforme au choix.
      if (_shareChoice == 'on') {
        _beginBroadcast();
      }
      _ensureSharingCheckTimer();
    } catch (e) {
      debugPrint('[TrustGroup] échec chargement : $e');
    }
  }

  /// Génère un ID secondaire fixe lisible (ex: SP-ABCD-EFGH-JKLM-NPQR).
  String _generateFixedId() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // sans I/O/0/1
    final rng = Random.secure();
    final buf = StringBuffer('SP-');
    for (int i = 0; i < 4; i++) {
      for (int j = 0; j < 4; j++) {
        buf.write(chars[rng.nextInt(chars.length)]);
      }
      if (i < 3) buf.write('-');
    }
    return buf.toString();
  }

  /// Normalise un ID fixe saisi (majuscules, sans espaces).
  String _normalizeFixedId(String input) =>
      input.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');

  // --------------------------------------------------------------------------
  // Gestion des membres
  // --------------------------------------------------------------------------

  /// Ajoute (ou met à jour) un ami de confiance.
  ///
  /// [pseudo] : pseudo PARTAGÉ par l'ami (demande de suivi / acceptation).
  /// [alias] : alias LOCAL optionnel choisi par l'utilisateur (surnom).
  Future<void> addMember({
    required String fixedId,
    String? pseudo,
    String? alias,
  }) async {
    final cleaned = _normalizeFixedId(fixedId);
    if (cleaned.isEmpty || cleaned == _myFixedId) return;
    final cleanedPseudo = pseudo?.trim() ?? '';
    final cleanedAlias = alias?.trim() ?? '';
    final idx = members.value.indexWhere((m) => m.fixedId == cleaned);
    final existing = idx >= 0 ? members.value[idx] : null;
    final list = List<TrustGroupMember>.from(members.value)
      ..removeWhere((m) => m.fixedId == cleaned)
      ..add(TrustGroupMember(
        fixedId: cleaned,
        pseudo: cleanedPseudo.isNotEmpty
            ? cleanedPseudo
            : (existing?.pseudo ?? 'Ami'),
        alias: cleanedAlias.isNotEmpty ? cleanedAlias : existing?.alias,
      ));
    members.value = list;
    await _persist();
  }

  /// Définit l'ALIAS LOCAL (surnom) d'un ami ; vide → revient au pseudo
  /// partagé par l'ami.
  Future<void> setMemberAlias(String fixedId, String alias) async {
    final idx = members.value.indexWhere((m) => m.fixedId == fixedId);
    if (idx < 0) return;
    final cleaned = alias.trim();
    final updated = List<TrustGroupMember>.from(members.value)
      ..[idx] = members.value[idx].copyWith(
        alias: cleaned.isEmpty ? null : cleaned,
        clearAlias: cleaned.isEmpty,
      );
    members.value = updated;
    await _persist();
  }

  /// Met à jour le pseudo PARTAGÉ reçu d'un ami (s'il figure dans le groupe).
  void _updateMemberPseudo(String fixedId, String pseudo) {
    final trimmed = pseudo.trim();
    if (fixedId.isEmpty || trimmed.isEmpty) return;
    final idx = members.value.indexWhere((m) => m.fixedId == fixedId);
    if (idx < 0 || members.value[idx].pseudo == trimmed) return;
    final updated = List<TrustGroupMember>.from(members.value)
      ..[idx] = members.value[idx].copyWith(pseudo: trimmed);
    members.value = updated;
    unawaited(_persist());
  }

  /// Retire un ami de confiance.
  Future<void> removeMember(String fixedId) async {
    members.value = members.value.where((m) => m.fixedId != fixedId).toList();
    _removePosition(fixedId);
    await TrustGroupPhotoStore.instance.deleteFriendPhotos(fixedId);
    photosRevision.value++;
    await _persist();
  }

  /// Vide toute la liste de confiance (utilisé par PANIC).
  Future<void> clearMembers() async {
    members.value = const [];
    positions.value = {};
    await TrustGroupPhotoStore.instance.deleteAllFriendPhotos();
    photosRevision.value++;
    await _persist();
  }

  /// Fait tourner l'ID fixe local vers une nouvelle valeur.
  Future<void> rotateMyFixedId() async {
    _myFixedId = _generateFixedId();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kMyFixedId, _myFixedId);
    debugPrint('[TrustGroup] ID fixe roté → $_myFixedId');
  }

  /// Définit le pseudo local (partagé avec la photo aux amis de confiance)
  /// et rediffuse immédiatement le profil pour que les amis le voient.
  Future<void> setAlias(String alias) async {
    _myAlias = alias.trim().isEmpty ? 'Ami' : alias.trim();
    myPseudoNotifier.value = _myAlias;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kMyAlias, _myAlias);
    await broadcastMyProfile();
  }

  /// Change le pseudo partagé (alias explicite de [setAlias]).
  Future<void> setMyPseudo(String pseudo) => setAlias(pseudo);

  /// Diffuse le profil (pseudo + photo) aux amis de confiance.
  ///
  /// Envoyé au changement de pseudo ou de photo ; les amis mettent à jour
  /// leur affichage (pseudo partagé + miniature) à la réception.
  Future<void> broadcastMyProfile() async {
    if (_myFixedId.isEmpty) return;
    await _broadcastSignal(TrustSignalKind.profile, {
      'fid': _myFixedId,
      'pseudo': _myAlias,
      'ts': DateTime.now().toUtc().toIso8601String(),
      'photo': await _profilePhotoBase64(),
    });
  }

  /// Définit la photo de profil locale (miniature partagée avec les amis lors
  /// de l'ajout, sauf si aucune photo n'est définie → avatar par défaut).
  Future<void> setProfilePhoto(Uint8List bytes) async {
    await TrustGroupPhotoStore.instance.saveProfilePhoto(bytes);
    photosRevision.value++;
    debugPrint('[TrustGroup] photo de profil enregistrée '
        '(${bytes.length} octets)');
    unawaited(broadcastMyProfile());
  }

  /// Supprime la photo de profil (retour à l'avatar par défaut de l'app).
  Future<void> removeProfilePhoto() async {
    await TrustGroupPhotoStore.instance.deleteProfilePhoto();
    photosRevision.value++;
    unawaited(broadcastMyProfile());
  }

  /// Définit une photo LOCALE pour un ami (visible uniquement par
  /// l'utilisateur, jamais partagée).
  Future<void> setFriendPhoto(String fixedId, Uint8List bytes) async {
    await TrustGroupPhotoStore.instance.saveLocalFriendPhoto(fixedId, bytes);
    photosRevision.value++;
  }

  /// Retire la photo locale d'un ami (revient à la photo partagée ou au
  /// défaut).
  Future<void> removeFriendPhoto(String fixedId) async {
    final f = await TrustGroupPhotoStore.instance.localFriendPhotoFile(fixedId);
    if (f != null) {
      await f.delete();
      photosRevision.value++;
    }
  }

  /// Encode la photo de profil en base64 si elle existe, sinon `null`.
  Future<String?> _profilePhotoBase64() async {
    try {
      final bytes = await TrustGroupPhotoStore.instance.readProfilePhoto();
      if (bytes == null || bytes.isEmpty) return null;
      return base64Encode(bytes);
    } catch (e) {
      // Stockage indisponible (plateforme non supportée…) : profil sans photo.
      debugPrint('[TrustGroup] photo de profil illisible : $e');
      return null;
    }
  }

  /// Enregistre la photo partagée d'un ami (base64) si fournie.
  Future<void> _storeSharedPhoto(String fixedId, String? photoBase64) async {
    if (photoBase64 == null || photoBase64.isEmpty) return;
    try {
      final bytes = base64Decode(photoBase64);
      await TrustGroupPhotoStore.instance.saveSharedFriendPhoto(fixedId, bytes);
      photosRevision.value++;
    } catch (e) {
      debugPrint('[TrustGroup] photo partagée invalide : $e');
    }
  }

  /// Retire une position reçue (et purge les obsolètes).
  void _removePosition(String fixedId) {
    final map = Map<String, FriendPosition>.from(positions.value)
      ..remove(fixedId);
    positions.value = map;
  }

  /// Persiste la liste de confiance dans SharedPreferences.
  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonEncode(members.value.map((m) => m.toJson()).toList());
      await prefs.setString(_kMembers, raw);
    } catch (e) {
      debugPrint('[TrustGroup] échec persistance : $e');
    }
  }

  // --------------------------------------------------------------------------
  // Partage de position
  // --------------------------------------------------------------------------

  /// Choix EXPLICITE de l'utilisateur (interrupteur de l'écran) : persisté
  /// pour survivre aux redémarrages. `false` empêche tout redémarrage
  /// automatique du partage (demandes de suivi, acceptations…).
  Future<void> setSharingChoice(bool enabled) async {
    _shareChoice = enabled ? 'on' : 'off';
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kShareChoice, _shareChoice!);
    } catch (e) {
      debugPrint('[TrustGroup] échec persistance choix partage : $e');
    }
    if (enabled) {
      _beginBroadcast();
    } else {
      _endBroadcast();
    }
    _ensureSharingCheckTimer();
  }

  /// Démarre la diffusion périodique de la position locale — démarrage
  /// AUTOMATIQUE (demande de suivi, acceptation…). Refusé si l'utilisateur a
  /// explicitement coupé le partage.
  void startSharing() {
    if (isSharingExplicitlyDisabled) {
      debugPrint('[TrustGroup] partage auto ignoré : coupé par l\'utilisateur');
      return;
    }
    _beginBroadcast();
  }

  /// Arrête la diffusion périodique (sans modifier le choix utilisateur).
  void stopSharing() {
    _endBroadcast();
  }

  void _beginBroadcast() {
    if (_myFixedId.isEmpty) return;
    sharingNotifier.value = true;
    if (_broadcastTimer != null) return;
    _broadcastTimer = Timer.periodic(broadcastInterval, (_) {
      unawaited(_broadcastCurrentPosition());
    });
    unawaited(_broadcastCurrentPosition());
  }

  void _endBroadcast() {
    sharingNotifier.value = false;
    _broadcastTimer?.cancel();
    _broadcastTimer = null;
  }

  /// Check ponctuel : vérifie que l'état RÉEL de diffusion correspond au
  /// choix de l'utilisateur et répare les incohérences :
  ///   * partage encore actif alors que l'utilisateur l'a coupé → arrêt ;
  ///   * partage explicitement activé mais diffusion arrêtée → reprise ;
  ///   * partage marqué actif mais timer perdu (veille, service interrompu)
  ///     → recréation du timer.
  ///
  /// Appelé périodiquement ([sharingCheckInterval]), à l'ouverture de l'écran
  /// du groupe de confiance et après chaque changement de choix.
  Future<void> verifySharingState() async {
    if (!_loaded || _myFixedId.isEmpty) return;

    if (isSharingExplicitlyDisabled &&
        (sharingEnabled || _broadcastTimer != null)) {
      debugPrint('[TrustGroup] check ponctuel : partage encore actif alors '
          'que désactivé par l\'utilisateur → arrêt immédiat');
      _endBroadcast();
      return;
    }
    if (isSharingExplicitlyEnabled && !sharingEnabled) {
      debugPrint('[TrustGroup] check ponctuel : partage activé par '
          'l\'utilisateur mais diffusion arrêtée → reprise');
      _beginBroadcast();
      return;
    }
    if (sharingEnabled && _broadcastTimer == null) {
      // Timer perdu (veille, service interrompu…) : on le recrée.
      _beginBroadcast();
    }
  }

  void _ensureSharingCheckTimer() {
    _sharingCheckTimer ??= Timer.periodic(sharingCheckInterval, (_) {
      unawaited(verifySharingState());
    });
  }

  /// Diffuse immédiatement la position courante sur le maillage P2P local.
  Future<void> _broadcastCurrentPosition() async {
    if (!sharingEnabled || isSharingExplicitlyDisabled || _myFixedId.isEmpty) {
      return;
    }
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 8),
        ),
      );
      await broadcastPosition(pos.latitude, pos.longitude);
    } catch (e) {
      debugPrint('[TrustGroup] position indisponible : $e');
    }
  }

  /// Diffuse explicitement une position (lat/lng) au groupe de confiance.
  /// Refusé si l'utilisateur a coupé le partage ou si la diffusion est
  /// inactive. Le pseudo partagé est joint au payload (mis à jour en continu
  /// côté amis).
  Future<void> broadcastPosition(double lat, double lng) async {
    if (_myFixedId.isEmpty) return;
    if (isSharingExplicitlyDisabled || !sharingEnabled) return;
    final payload = <String, dynamic>{
      'fid': _myFixedId,
      'pseudo': _myAlias,
      'alias': _myAlias, // compatibilité anciens clients
      'lat': lat,
      'lng': lng,
      'ts': DateTime.now().toUtc().toIso8601String(),
    };
    await _broadcastSignal(TrustSignalKind.position, payload);
    _lastBroadcastAt = DateTime.now();
  }

  /// Diffuse un signal du groupe de confiance sur le maillage P2P local.
  Future<void> _broadcastSignal(
      String kind, Map<String, dynamic> payload) async {
    try {
      await NetworkCoordinator.instance
          .broadcastTrustSignal(payload, kind: kind);
    } catch (e) {
      debugPrint('[TrustGroup] échec diffusion $kind : $e');
    }
  }

  // --------------------------------------------------------------------------
  // Réception & PANIC
  // --------------------------------------------------------------------------

  /// Traite un signal entrant (`trust_position` ou `trust_rotate`).
  /// Appelé par [NetworkCoordinator] lors de la réception d'un payload.
  void handleIncoming(Map<String, dynamic> json) {
    final kind = json['kind'] as String?;
    final payload = json['payload'] as Map<String, dynamic>?;
    if (payload == null) return;

    if (kind == TrustSignalKind.position) {
      _handlePosition(payload);
    } else if (kind == TrustSignalKind.profile) {
      _handleProfile(payload);
    } else if (kind == TrustSignalKind.rotate) {
      // Un ami a déclenché PANIC → on fait tourner notre propre ID fixe.
      unawaited(rotateMyFixedId());
    } else if (kind == TrustSignalKind.followRequest) {
      _handleFollowRequest(payload);
    } else if (kind == TrustSignalKind.followAccept) {
      _handleFollowAccept(payload);
    }
  }

  // --------------------------------------------------------------------------
  // Demandes de suivi (consentement)
  // --------------------------------------------------------------------------

  /// Envoie une demande de suivi à un utilisateur identifié par son ID
  /// éphémère (celui vu dans le chat P2P).
  Future<void> sendFollowRequest({
    required String toEphemeralId,
    required String fromEphemeralId,
  }) async {
    if (_myFixedId.isEmpty || toEphemeralId.isEmpty) return;
    // Le demandeur commence immédiatement à diffuser sa position : ainsi, si
    // l'autre accepte (et suit en retour), il apparaît sans attendre une
    // activation manuelle du partage ni un redémarrage de l'application.
    startSharing();
    await _broadcastSignal(TrustSignalKind.followRequest, {
      'fid': _myFixedId,
      'pseudo': _myAlias,
      'alias': _myAlias, // compatibilité anciens clients
      'fromEph': fromEphemeralId,
      'toEph': toEphemeralId,
      'photo': await _profilePhotoBase64(),
    });
  }

  /// Répond à une demande de suivi : accepte (et suit éventuellement en
  /// retour), puis envoie son propre ID pour que le demandeur puisse suivre.
  Future<void> acceptFollowRequest(
    FollowRequest request, {
    required bool followBack,
  }) async {
    _removePendingRequest(request.fromFixedId);
    lastIncomingRequest.value = null;

    // Si l'utilisateur suit en retour, on conserve la photo partagée par le
    // demandeur ; sinon on la purge (aucun membre n'est ajouté).
    if (followBack) {
      await addMember(
        fixedId: request.fromFixedId,
        pseudo: request.fromAlias,
      );
    } else {
      await TrustGroupPhotoStore.instance
          .deleteSharedFriendPhoto(request.fromFixedId);
      photosRevision.value++;
    }

    // L'acceptant commence aussi à diffuser sa position : le demandeur doit
    // pouvoir le voir immédiatement après l'acceptation (sans redémarrage).
    startSharing();

    await _broadcastSignal(TrustSignalKind.followAccept, {
      'fid': _myFixedId,
      'pseudo': _myAlias,
      'alias': _myAlias, // compatibilité anciens clients
      'toEph': request.fromEphemeralId,
      'toFid': request.fromFixedId,
      'photo': await _profilePhotoBase64(),
    });
  }

  /// Refuse une demande de suivi (aucune réponse envoyée).
  void declineFollowRequest(FollowRequest request) {
    _removePendingRequest(request.fromFixedId);
    lastIncomingRequest.value = null;
    // Purge la photo partagée par le demandeur : aucun membre n'est ajouté.
    unawaited(TrustGroupPhotoStore.instance
        .deleteSharedFriendPhoto(request.fromFixedId)
        .then((_) => photosRevision.value++));
  }

  /// Traite une demande de suivi reçue : ne la traite que si elle nous est
  /// adressée (via notre ID éphémère), puis l'ajoute à la file d'attente.
  void _handleFollowRequest(Map<String, dynamic> payload) {
    final toEph = (payload['toEph'] as String?) ?? '';
    if (toEph.isEmpty ||
        toEph != HiveMessagingService.instance.localEphemeralId) {
      return; // Pas pour nous.
    }
    final fid = (payload['fid'] as String?) ?? '';
    final alias = (payload['pseudo'] as String?) ??
        (payload['alias'] as String?) ??
        'Ami';
    final fromEph = (payload['fromEph'] as String?) ?? '';
    if (fid.isEmpty) return;

    // Dédoublonne : un utilisateur = une seule demande en attente.
    if (pendingFollowRequests.value.any((r) => r.fromFixedId == fid)) return;

    final request = FollowRequest(
      fromFixedId: fid,
      fromAlias: alias,
      fromEphemeralId: fromEph,
    );
    pendingFollowRequests.value = [...pendingFollowRequests.value, request];
    unawaited(_persistPending());

    // Enregistre la photo de profil partagée par le demandeur (si fournie).
    unawaited(_storeSharedPhoto(fid, payload['photo'] as String?));

    // Premier plan → dialogue de consentement ; arrière-plan → notification.
    if (_isInForeground) {
      lastIncomingRequest.value = request;
    } else {
      unawaited(NotificationService.instance.showActionNotification(
        slot: 45,
        title: 'Groupe de confiance',
        body: '« $alias » souhaite suivre votre position.',
      ));
    }
  }

  /// Retire une demande de la file d'attente et persiste.
  void _removePendingRequest(String fromFixedId) {
    pendingFollowRequests.value = pendingFollowRequests.value
        .where((r) => r.fromFixedId != fromFixedId)
        .toList();
    unawaited(_persistPending());
    // La source de la notification « demande de suivi » a disparu (demande
    // acceptée/refusée) : s'il n'en reste plus aucune en attente, on retire la
    // notification du volet.
    if (pendingFollowRequests.value.isEmpty) {
      unawaited(
          NotificationService.instance.cancelActionNotification(slot: 45));
    }
  }

  /// Persiste la file des demandes en attente.
  Future<void> _persistPending() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonEncode(
          pendingFollowRequests.value.map((r) => r.toJson()).toList());
      await prefs.setString(_kPendingFollowRequests, raw);
    } catch (e) {
      debugPrint('[TrustGroup] échec persistance demandes : $e');
    }
  }

  /// `true` si l'application est au premier plan (état `resumed`).
  bool get _isInForeground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  /// Traite une acceptation : ajoute l'acceptant à la liste de confiance
  /// (on suit alors sa position), si la réponse nous est adressée.
  ///
  /// Le routage se fait par ID éphémère (`toEph`) OU par ID fixe stable
  /// (`toFid`) : l'ID fixe permet un ajout réciproque fiable même si l'ID
  /// éphémère a changé entre l'envoi de la demande et l'acceptation.
  void _handleFollowAccept(Map<String, dynamic> payload) {
    final toEph = (payload['toEph'] as String?) ?? '';
    final toFid = (payload['toFid'] as String?) ?? '';
    final localEph = HiveMessagingService.instance.localEphemeralId;
    final addressedToMe = (toEph.isNotEmpty && toEph == localEph) ||
        (toFid.isNotEmpty && toFid == _myFixedId);
    if (!addressedToMe) {
      return;
    }
    final fid = (payload['fid'] as String?) ?? '';
    final alias = (payload['pseudo'] as String?) ??
        (payload['alias'] as String?) ??
        'Ami';
    if (fid.isEmpty) return;
    // Enregistre la photo de profil partagée par l'acceptant.
    unawaited(_storeSharedPhoto(fid, payload['photo'] as String?));
    unawaited(addMember(fixedId: fid, pseudo: alias));

    // Le demandeur partage aussi sa position s'il ne le faisait pas encore :
    // l'échange devient visible des deux côtés dès l'acceptation.
    startSharing();
  }

  /// `true` si cet ami diffuse actuellement sa position (position récente,
  /// non obsolète). Utilisé pour afficher un indicateur « partage en cours ».
  bool isFriendSharing(String fixedId) {
    final p = positions.value[fixedId];
    return p != null && !p.isStale;
  }

  /// Filtre et enregistre une position reçue (uniquement si l'émetteur
  /// figure dans la liste de confiance).
  void _handlePosition(Map<String, dynamic> payload) {
    final fid = (payload['fid'] as String?) ?? '';
    if (fid.isEmpty) return;
    final lat = (payload['lat'] as num?)?.toDouble();
    final lng = (payload['lng'] as num?)?.toDouble();
    if (lat == null || lng == null) return;

    final isTrusted = members.value.any((m) => m.fixedId == fid);
    if (!isTrusted) return; // Aucune autre carte ne doit afficher la position.

    // Le pseudo partagé voyage avec la position : on met à jour le membre
    // (l'alias local éventuel reste prioritaire pour l'affichage).
    final pseudo =
        (payload['pseudo'] as String?) ?? (payload['alias'] as String?) ?? '';
    if (pseudo.isNotEmpty) _updateMemberPseudo(fid, pseudo);

    final map = Map<String, FriendPosition>.from(positions.value)
      ..[fid] = FriendPosition(
        fixedId: fid,
        lat: lat,
        lng: lng,
        updatedAt: DateTime.now().toUtc(),
      );
    // Purge les positions obsolètes.
    map.removeWhere((_, p) => p.isStale);
    positions.value = map;
  }

  /// Profil partagé (pseudo + photo) d'un ami du groupe : met à jour son
  /// pseudo partagé et sa miniature (ou la retire s'il n'a plus de photo).
  void _handleProfile(Map<String, dynamic> payload) {
    final fid = (payload['fid'] as String?) ?? '';
    if (fid.isEmpty) return;
    if (!members.value.any((m) => m.fixedId == fid)) return;
    final pseudo =
        (payload['pseudo'] as String?) ?? (payload['alias'] as String?) ?? '';
    _updateMemberPseudo(fid, pseudo);
    final photo = payload['photo'] as String?;
    if (photo == null || photo.isEmpty) {
      // L'ami n'a plus de photo → on retire la miniature partagée.
      unawaited(
          TrustGroupPhotoStore.instance.deleteSharedFriendPhoto(fid).then((_) {
        photosRevision.value++;
      }).catchError((Object e) {
        debugPrint('[TrustGroup] suppression photo partagée impossible : $e');
      }));
    } else {
      unawaited(_storeSharedPhoto(fid, photo));
    }
  }

  /// PANIC : dissout le groupe de confiance (protection, pas punition).
  ///
  /// 1. Efface les IDs fixes des autres → leurs positions disparaissent.
  /// 2. Diffuse `trust_rotate` pour que chaque ami fasse tourner son ID.
  /// 3. Fait tourner l'ID fixe local.
  Future<void> panicWipe() async {
    debugPrint('[TrustGroup] PANIC — dissolution du groupe de confiance');
    await clearMembers();
    await _broadcastSignal(TrustSignalKind.rotate, {
      'ts': DateTime.now().toUtc().toIso8601String(),
    });
    await rotateMyFixedId();
  }

  /// Libère les ressources (timers).
  void dispose() {
    _sharingCheckTimer?.cancel();
    _sharingCheckTimer = null;
    stopSharing();
  }

  /// Réinitialise l'état en mémoire (tests unitaires uniquement) : annule les
  /// timers et remet tous les champs à leur valeur initiale.
  @visibleForTesting
  void debugReset() {
    _broadcastTimer?.cancel();
    _broadcastTimer = null;
    _sharingCheckTimer?.cancel();
    _sharingCheckTimer = null;
    sharingNotifier.value = false;
    myPseudoNotifier.value = 'Ami';
    _myFixedId = '';
    _myAlias = 'Ami';
    _shareChoice = null;
    _lastBroadcastAt = null;
    _loaded = false;
    members.value = const [];
    positions.value = {};
    pendingFollowRequests.value = const [];
    lastIncomingRequest.value = null;
  }

  /// Force le choix interne de partage (tests unitaires uniquement) pour
  /// simuler un état incohérent face au « check ponctuel ».
  @visibleForTesting
  void debugSetShareChoice(String? choice) {
    _shareChoice = choice;
  }
}
