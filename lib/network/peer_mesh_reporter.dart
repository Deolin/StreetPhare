// lib/network/peer_mesh_reporter.dart
//
// Déclaration périodique au serveur de la liste des pairs DIRECTEMENT
// connectés (Bluetooth / Wi-Fi) de l'appareil.
//
// Comptage du dashboard d'administration (fenêtre de confirmation : 1 min) :
//   * chaque LISTE de pairs dédoublonnée confirmée < 1 min = 1 « mesh » ;
//   * chaque appareil unique confirmé < 1 min = 1 « pair » (l'appareil qui
//     déclare ET les ids qu'il déclare, union dédoublonnée).
//
// ⚠️ Le compteur de l'application (`PeerCounterService.value`) reste
// différent : il ne compte que les AUTRES appareils observés, donc un
// appareil isolé y affiche 0 pair — alors que le dashboard le compte comme
// 1 pair (lui-même) et 0 mesh.
//
// L'appareil envoie donc sa liste toutes les [interval] (30 s = la moitié de
// la fenêtre : même avec un envoi perdu, la confirmation reste valide) via
// `POST /api/mesh/peers`.
//
// ⚠️ Seuls les pairs vus par un transport DIRECT (BLE, Wi-Fi) sont déclarés :
// un appareil joint uniquement via le relay Internet n'est pas un « pair »
// du mesh local (voir `PeerCounterService.directPeerIds`).

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/network/peer_counter_service.dart';
import '../core/network/shared_http_client.dart';
import '../debug/debug_log.dart';
import 'failover_manager.dart';

/// Publie la liste des pairs directement connectés (BLE / Wi-Fi) vers le
/// serveur, pour le comptage « Pairs / Mesh » du dashboard admin.
class PeerMeshReporter {
  PeerMeshReporter._();

  static final PeerMeshReporter instance = PeerMeshReporter._();

  /// Période d'envoi : 30 s (la moitié de la fenêtre de confirmation de 1 min).
  static const Duration interval = Duration(seconds: 30);

  /// Délai maximal d'un envoi (best-effort : au-delà, on abandonne).
  static const Duration requestTimeout = Duration(seconds: 10);

  final FailoverManager _failover = FailoverManager.instance;

  Timer? _timer;
  bool _started = false;
  bool _sending = false;

  /// Vrai entre [start] et [stop].
  bool get isStarted => _started;

  /// Démarre le report périodique (idempotent).
  void start() {
    if (_started) return;
    _started = true;
    // Un changement local (apparition / disparition d'un pair direct) est
    // répercuté immédiatement ; le reste du temps, battement régulier.
    PeerCounterService.instance.addListener(_onPeerCountChanged);
    _timer = Timer.periodic(interval, (_) => unawaited(reportNow()));
    unawaited(reportNow());
  }

  /// Arrête le report périodique.
  void stop() {
    if (!_started) return;
    _started = false;
    _timer?.cancel();
    _timer = null;
    PeerCounterService.instance.removeListener(_onPeerCountChanged);
  }

  void _onPeerCountChanged() {
    unawaited(reportNow());
  }

  /// Envoie immédiatement la liste courante au serveur (best-effort).
  ///
  /// Ne fait rien si l'identité locale n'est pas encore connue ou si aucun
  /// serveur n'est joignable. Aucune erreur n'est propagée.
  Future<void> reportNow() async {
    if (_sending) return;

    final peerId = PeerCounterService.instance.localPeerId;
    if (peerId == null || peerId.isEmpty) return;

    final base = _failover.currentAddress;
    if (base.isEmpty) return;

    final peers = PeerCounterService.instance.directPeerIds();

    _sending = true;
    try {
      final response = await sharedHttpClient
          .post(
            Uri.parse('$base/api/mesh/peers'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'peerId': peerId, 'peers': peers}),
          )
          .timeout(requestTimeout);
      if (kDebugMode) {
        debugPrint('[PeerMeshReporter] ${peers.length} pair(s) déclaré(s) '
            '→ HTTP ${response.statusCode}');
      }
    } catch (e) {
      // Best-effort : le prochain battement (30 s) réessaiera.
      debugIgnored('peer_mesh_reporter', e);
    } finally {
      _sending = false;
    }
  }
}
