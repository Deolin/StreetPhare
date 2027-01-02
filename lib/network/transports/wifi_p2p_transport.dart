// lib/network/transports/wifi_p2p_transport.dart
//
// Transport **Wi-Fi Direct réel** (Android) — maillage P2P **sans point
// d'accès**, même sans Bluetooth ni réseau mobile.
//
// Contrairement à `wifi_direct_transport.dart` (simple multicast UDP qui
// exige que les deux appareils soient déjà sur le même LAN / la même box),
// ce transport crée un véritable groupe Wi-Fi Direct via `WifiP2pManager`
// (plugin natif `WifiDirectPlugin.kt`) :
//
//   1. Découverte des pairs (discoverPeers / requestPeers) → événement
//      `peers` poussé par le natif.
//   2. Formation du groupe (connect) : Android choisit le **group owner**
//      (celui qui joue le rôle de point d'accès) et les **clients**.
//   3. Plan de données : sockets TCP en étoile sur le port 42424.
//        - group owner : `ServerSocket` → accepte les clients, relaie chaque
//          trame reçue d'un client vers les autres clients (gossip 1 saut) ;
//        - client : `Socket` vers l'IP du group owner (192.168.49.1 en
//          général) et envoie tout au group owner.
//   4. Une trame = `jsonEncode(payload) + '\n'` : le payload étant lui-même
//      une chaîne JSON, `jsonEncode` garantit l'absence de saut de ligne
//      littéral → découpage `LineSplitter` sans ambiguïté.
//
// Règle de « dial » déterministe : seul le nœud dont l'adresse de
// périphérique est lexicographiquement supérieure lance `connect()`. Cela
// évite que les deux appareils négocient en même temps (échec BUSY côté
// Android) lorsqu'ils se découvrent mutuellement.
//
// Le transport est déclaré côté bootstrap avec le nom `wifi_direct`
// (reconnu comme transport **local** par `P2PMeshService`).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

import '../p2p_mesh_service.dart';
import 'wifi_p2p_channel.dart';

/// Port TCP du maillage Wi-Fi Direct (ouvert par le group owner).
const int kStreetPhareWifiP2pPort = 42424;

/// Préfixe des types WPS « téléphone » (`primaryDeviceType` = `10-0050F204-5`).
///
/// La découverte Wi-Fi Direct remonte TOUS les appareils à proximité (TV,
/// imprimantes, box…). La signature principale est le service DNS-SD
/// `_streetphare._tcp` (champ `streetphare: true`) ; ce préfixe sert de repli
/// pour ne jamais tenter d'appairer un appareil non téléphonique.
const String kStreetPhareWifiP2pPhoneDeviceTypePrefix = '10-';

/// Rôle local dans le groupe Wi-Fi Direct.
enum WifiP2pRole {
  /// Aucun groupe formé.
  none,

  /// Group owner : point d'accès du groupe, écoute les clients en TCP.
  groupOwner,

  /// Client : se connecte au group owner.
  client,
}

/// Transport Wi-Fi Direct (Android — `WifiP2pManager` + TCP).
class WifiP2pMeshTransport implements MeshTransport {
  WifiP2pMeshTransport({
    String? peerId,
    WifiP2pChannel? channel,
    this.port = kStreetPhareWifiP2pPort,
    this.connectCooldown = const Duration(seconds: 10),
    this.failureCooldown = const Duration(seconds: 60),
    this.negotiationTimeout = const Duration(seconds: 20),
    this.connectTimeout = const Duration(seconds: 6),
    this.clientRetryDelay = const Duration(seconds: 3),
  })  : _peerId = peerId ?? 'wifi-direct',
        _channelOverride = channel;

  /// Statut `WifiP2pDevice.FAILED` (négociation précédente échouée).
  ///
  /// ⚠️ Android renvoie `UNAVAILABLE` (3) pour la quasi-totalité des pairs
  /// fraîchement découverts (valeur par défaut du champ côté framework) :
  /// filtrer sur `AVAILABLE` (0) élimine TOUS les téléphones. Seul `FAILED`
  /// est donc exclu.
  static const int _deviceStatusFailed = 2;

  /// Port TCP d'écoute du group owner.
  final int port;

  /// Délai minimal entre deux tentatives de `connect()` vers un même pair.
  final Duration connectCooldown;

  /// Délai de mise à l'écart d'un pair dont la négociation a échoué.
  final Duration failureCooldown;

  /// Délai maximal laissé à Android pour former le groupe après `connect()`.
  final Duration negotiationTimeout;

  /// Timeout de connexion TCP au group owner.
  final Duration connectTimeout;

  /// Délai entre deux tentatives de connexion TCP au group owner.
  final Duration clientRetryDelay;

  final String _peerId;
  final WifiP2pChannel? _channelOverride;

  final StreamController<String> _incomingController =
      StreamController<String>.broadcast();

  WifiP2pChannel? _channelInstance;
  StreamSubscription<Map<String, dynamic>>? _eventSub;

  Timer? _ownerRetryTimer;
  Timer? _clientRetryTimer;
  Timer? _negotiationTimer;

  ServerSocket? _ownerServer;
  final Set<Socket> _ownerClients = <Socket>{};
  Socket? _clientSocket;

  final Map<Socket, StreamSubscription<String>> _socketSubs =
      <Socket, StreamSubscription<String>>{};

  final Map<String, DateTime> _lastDialled = <String, DateTime>{};
  final Map<String, DateTime> _failedDialled = <String, DateTime>{};

  /// Échecs consécutifs de connexion TCP vers le group owner courant.
  int _clientConnectFailures = 0;

  /// Signature de la dernière liste de pairs journalisée (anti-spam logs).
  String _lastPeersSignature = '';

  /// Groupes déclarés morts (group owner injoignable) → date de l'abandon.
  final Map<String, DateTime> _abandonedGroups = <String, DateTime>{};

  /// Nombre d'échecs TCP consécutifs au-delà duquel le groupe est considéré
  /// comme mort et quitté (voir [_abandonGroup]).
  static const int _kMaxClientConnectFailures = 3;

  /// Durée pendant laquelle on refuse de retourner dans un groupe abandonné.
  static const Duration _kAbandonedGroupCooldown = Duration(seconds: 30);

  /// Sert au tirage aléatoire des candidats (l'adresse MAC locale est masquée
  /// par Android depuis l'API 29 : impossible de départager les deux côtés
  /// par adresse de périphérique).
  final Random _random = Random();

  String? _thisDeviceAddress;
  String? _thisDeviceName;
  String? _groupOwnerAddress;
  bool _wifiP2pEnabled = false;
  bool _started = false;
  bool _disposed = false;
  bool _connecting = false;
  WifiP2pRole _role = WifiP2pRole.none;

  // ── Contrat MeshTransport ────────────────────────────────────────────────

  @override
  String get name => 'wifi_direct';

  /// Wi-Fi Direct n'existe que sur Android (le plugin natif est Android).
  @override
  bool get isAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Vrai dès qu'un lien TCP est établi avec au moins un pair du groupe.
  @override
  bool get hasActivePeers => _role == WifiP2pRole.groupOwner
      ? _ownerClients.isNotEmpty
      : _clientSocket != null;

  @override
  Stream<String> get incoming => _incomingController.stream;

  /// Rôle courant dans le groupe Wi-Fi Direct.
  WifiP2pRole get role => _role;

  /// `true` si le Wi-Fi Direct système est activé (broadcast natif).
  bool get wifiP2pEnabled => _wifiP2pEnabled;

  /// Nom Wi-Fi Direct courant du périphérique (ex. `moto g06` puis `SP-…`).
  String? get deviceName => _thisDeviceName;

  /// Port réellement écouté par le group owner (`null` s'il ne l'est pas).
  @visibleForTesting
  int? get boundPort => _ownerServer?.port;

  WifiP2pChannel get _channel =>
      _channelOverride ?? (_channelInstance ??= MethodChannelWifiP2pChannel());

  // ── Démarrage / arrêt ────────────────────────────────────────────────────

  @override
  Future<void> start() async {
    if (_started || _disposed) return;
    if (!isAvailable) return;
    _started = true;

    final channel = _channel;
    try {
      final supported = await channel.isSupported();
      if (!supported) {
        _started = false;
        _log('Wi-Fi Direct non supporté par cet appareil');
        return;
      }
    } catch (e) {
      _started = false;
      _log('isSupported: $e');
      return;
    }

    await _requestPermissions();

    _eventSub = channel.events.listen(
      _onNativeEvent,
      onError: (Object e) => _log('flux d\'événements: $e'),
    );

    try {
      await channel.startDiscovery();
      _log('démarrage — découverte Wi-Fi Direct lancée (peerId=$_peerId)');
    } catch (e) {
      _log('startDiscovery: $e');
    }
  }

  /// Permissions runtime exigées par `WifiP2pManager` :
  ///   - Android 13+ : `NEARBY_WIFI_DEVICES`
  ///   - toutes versions : `ACCESS_FINE_LOCATION` — sur Android 13, l'app-op
  ///     `fine_location` conditionne aussi la **réception des broadcasts**
  ///     `WIFI_P2P_*` (constaté : « Appop Denial … excludes appop
  ///     android:fine_location » sur le PEERS_CHANGED).
  Future<void> _requestPermissions() async {
    try {
      if (!Platform.isAndroid) return;
      await Permission.location.request();
      await Permission.nearbyWifiDevices.request();
    } catch (e) {
      _log('permissions: $e');
    }
  }

  // ── Événements du plugin natif ───────────────────────────────────────────

  void _onNativeEvent(Map<String, dynamic> event) {
    final type = event['type'];
    if (type == 'state') {
      _applyState(event);
      return;
    }
    if (type == 'peers') {
      _onPeers(event['peers']);
      return;
    }
    if (type == 'error') {
      _log('erreur native ${event['code']} : ${event['message']}');
    }
  }

  void _applyState(Map<String, dynamic> state) {
    _wifiP2pEnabled = state['enabled'] == true;

    final deviceAddress = state['thisDeviceAddress'] as String?;
    if (deviceAddress != null && deviceAddress.isNotEmpty) {
      _thisDeviceAddress = deviceAddress;
    }

    // Nom courant (informatif : le nom Wi-Fi Direct d'un appareil est celui du
    // constructeur, non modifiable sans permission système).
    final deviceName = state['thisDeviceName'] as String?;
    if (deviceName != null && deviceName.isNotEmpty) {
      _thisDeviceName = deviceName;
    }

    final formed = state['groupFormed'] == true;
    final isOwner = state['isGroupOwner'] == true;
    final ownerAddress = state['groupOwnerAddress'] as String?;
    _log('état natif : formed=$formed owner=$isOwner '
        'ownerAddr=$ownerAddress me=${_thisDeviceAddress ?? '?'}');

    // ── Groupe perdu / pas encore formé ──────────────────────────────────
    // La boucle de découverte native tourne en continu : inutile de la
    // relancer ici (chaque `startDiscovery` relançait `discoverPeers` et
    // saturait le service P2P en BUSY).
    if (!formed) {
      final hadSession = _role != WifiP2pRole.none ||
          _ownerServer != null ||
          _clientSocket != null ||
          _ownerClients.isNotEmpty;
      _role = WifiP2pRole.none;
      _groupOwnerAddress = null;
      if (hadSession) {
        _log('groupe Wi-Fi Direct fermé — retour en découverte');
        unawaited(_closeDataPlane());
      }
      return;
    }

    _groupOwnerAddress = ownerAddress;
    _ownerRetryTimer?.cancel();
    _ownerRetryTimer = null;
    _negotiationTimer?.cancel();
    _negotiationTimer = null;
    _failedDialled.clear();

    if (isOwner) {
      final wasClient = _role == WifiP2pRole.client;
      _role = WifiP2pRole.groupOwner;
      _clientRetryTimer?.cancel();
      _clientRetryTimer = null;
      if (wasClient) unawaited(_closeDataPlane());
      unawaited(_ensureOwnerServer());
      return;
    }

    // ── Groupe déjà déclaré mort (group owner injoignable) ───────────────
    // Android garde le groupe « formé » tant que personne ne demande la
    // déconnexion : sans ce refus explicite, chaque événement d'état nous
    // replaçait en client et relançait une salve de connexions TCP vers un
    // hôte disparu (socket toutes les 3 s, indéfiniment).
    final abandonedAt =
        ownerAddress == null ? null : _abandonedGroups[ownerAddress];
    if (abandonedAt != null &&
        DateTime.now().difference(abandonedAt) < _kAbandonedGroupCooldown) {
      _role = WifiP2pRole.none;
      _groupOwnerAddress = null;
      _log('groupe $ownerAddress abandonné — sortie du groupe');
      unawaited(_disconnectGroup());
      return;
    }
    if (ownerAddress != null) _abandonedGroups.remove(ownerAddress);

    _role = WifiP2pRole.client;
    if (ownerAddress != null && ownerAddress.isNotEmpty) {
      unawaited(_ensureClientConnection(ownerAddress));
    } else {
      _log('group owner sans adresse IP — connexion différée');
    }
  }

  // ── Plan de données : group owner (serveur TCP) ──────────────────────────

  Future<void> _ensureOwnerServer() async {
    if (_disposed || !_started) return;
    if (_ownerServer != null) return;
    try {
      final server = await ServerSocket.bind(InternetAddress.anyIPv4, port);
      if (_disposed || _role != WifiP2pRole.groupOwner) {
        await server.close();
        return;
      }
      _ownerServer = server;
      server.listen(
        _onOwnerClientConnected,
        onError: (Object e) => _log('ServerSocket: $e'),
      );
      _log('group owner — écoute TCP sur le port ${server.port}');
    } catch (e) {
      _log('écoute TCP impossible (port $port) : $e');
      _scheduleOwnerRetry();
    }
  }

  void _scheduleOwnerRetry() {
    if (_ownerRetryTimer != null || _disposed) return;
    _ownerRetryTimer = Timer(const Duration(seconds: 5), () {
      _ownerRetryTimer = null;
      if (_role == WifiP2pRole.groupOwner) unawaited(_ensureOwnerServer());
    });
  }

  void _onOwnerClientConnected(Socket socket) {
    if (_disposed || _role != WifiP2pRole.groupOwner) {
      socket.destroy();
      return;
    }
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } catch (e) {
      _log('tcpNoDelay: $e');
    }
    _ownerClients.add(socket);
    _log('client connecté (${_ownerClients.length} client(s))');

    _listenSocket(
      socket,
      onFrame: (payload) {
        // Le group owner consomme le message ET le relaie aux autres clients
        // (topologie en étoile → maillage à 1 saut).
        _emitIncoming(payload);
        _relayToOwnerClients(payload, except: socket);
      },
      onClosed: () => unawaited(_onSocketClosed(socket)),
    );
  }

  void _relayToOwnerClients(String payload, {Socket? except}) {
    for (final client in List<Socket>.from(_ownerClients)) {
      if (identical(client, except)) continue;
      _writeTo(client, payload);
    }
  }

  // ── Plan de données : client (socket vers le group owner) ────────────────

  Future<void> _ensureClientConnection(String host) async {
    if (_disposed || !_started || _connecting) return;
    if (_clientSocket != null) return;
    _connecting = true;
    try {
      final socket = await Socket.connect(host, port, timeout: connectTimeout);
      if (_disposed || _role != WifiP2pRole.client) {
        socket.destroy();
        return;
      }
      try {
        socket.setOption(SocketOption.tcpNoDelay, true);
      } catch (e) {
        _log('tcpNoDelay: $e');
      }
      _clientSocket = socket;
      _clientConnectFailures = 0;
      _clientRetryTimer?.cancel();
      _clientRetryTimer = null;
      _log('connecté au group owner $host:$port');
      _listenSocket(
        socket,
        onFrame: _emitIncoming,
        onClosed: () => unawaited(_onSocketClosed(socket)),
      );
    } catch (e) {
      _log('connexion à $host:$port impossible : $e');
      _clientConnectFailures++;
      if (_clientConnectFailures >= _kMaxClientConnectFailures) {
        await _abandonGroup(host);
      } else {
        _scheduleClientRetry(host);
      }
    } finally {
      _connecting = false;
    }
  }

  /// Group owner injoignable : on quitte le groupe Wi-Fi Direct.
  ///
  /// Sans cela, le client retentait un socket vers [host] toutes les 3 s
  /// indéfiniment (Wi-Fi occupé, thread principal réveillé en continu) alors
  /// qu'Android conserve le groupe « formé » tant que la déconnexion n'est pas
  /// demandée — plus aucun groupe sain ne pouvait être formé.
  Future<void> _abandonGroup(String host) async {
    _log('group owner $host injoignable ($_clientConnectFailures essais) — '
        'groupe Wi-Fi Direct abandonné');
    _clientConnectFailures = 0;
    _abandonedGroups[host] = DateTime.now();
    _clientRetryTimer?.cancel();
    _clientRetryTimer = null;
    _role = WifiP2pRole.none;
    _groupOwnerAddress = null;
    await _closeDataPlane();
    await _disconnectGroup();
  }

  /// Demande au natif de quitter le groupe courant (jamais bloquant).
  Future<void> _disconnectGroup() async {
    if (_disposed) return;
    try {
      await _channel.disconnect();
    } catch (e) {
      _log('disconnect: $e');
    }
  }

  void _scheduleClientRetry(String host) {
    if (_clientRetryTimer != null || _disposed) return;
    _clientRetryTimer = Timer(clientRetryDelay, () {
      _clientRetryTimer = null;
      if (_role == WifiP2pRole.client) {
        unawaited(_ensureClientConnection(host));
      }
    });
  }

  // ── Découverte / négociation ─────────────────────────────────────────────

  void _onPeers(Object? raw) {
    if (_disposed || raw is! List) return;

    final peers = raw
        .whereType<Map<dynamic, dynamic>>()
        .map((Map<dynamic, dynamic> p) => <String, dynamic>{
              'name': p['name']?.toString() ?? '',
              'address': p['address']?.toString() ?? '',
              'status': p['status'] is int ? p['status'] as int : -1,
              'deviceType': p['deviceType']?.toString() ?? '',
              'streetphare': p['streetphare'] == true,
            })
        .where((Map<String, dynamic> p) => (p['address'] as String).isNotEmpty)
        .toList();

    // Candidats = appareils StreetPhare identifiés par le service DNS-SD
    // `_streetphare._tcp`. À défaut (DNS-SD pas encore répondu), repli sur
    // les téléphones (type WPS `10-…`) : on ne tente jamais d'appairer une
    // TV / imprimante / box voisine.
    var candidates = peers
        .where((Map<String, dynamic> p) => p['streetphare'] == true)
        .toList();
    var source = 'dns-sd';
    if (candidates.isEmpty) {
      source = 'type-téléphone';
      candidates = peers
          .where((Map<String, dynamic> p) => (p['deviceType'] as String)
              .startsWith(kStreetPhareWifiP2pPhoneDeviceTypePrefix))
          .toList();
    }

    // Journalisé uniquement quand la liste change : la boucle de découverte
    // native rappelle `requestPeers` en continu (~2 s) et le même contenu
    // était réécrit des dizaines de fois par minute (I/O logcat sur le thread
    // principal).
    final signature = peers
        .map((Map<String, dynamic> p) =>
            '${p['address']}|${p['status']}|${p['streetphare']}|'
            '${p['deviceType']}')
        .join(',');
    if (signature != _lastPeersSignature) {
      _lastPeersSignature = signature;
      _log('pairs: ${peers.length}, candidats ($source): ${candidates.length} → '
          '${peers.map((Map<String, dynamic> p) => '${p['name']}@${p['address']}'
              '(st=${p['status']},type=${p['deviceType']},'
              'sp=${p['streetphare']})').join(', ')}');
    }

    // Pair dont la dernière négociation a échoué côté Android : on l'ignore.
    final usable = candidates
        .where((Map<String, dynamic> p) => p['status'] != _deviceStatusFailed)
        .toList();

    final now = DateTime.now();

    // 1) Aucun groupe formé : tirage aléatoire parmi les candidats
    //    joignables. Impossible de départager par adresse : Android masque
    //    l'adresse Wi-Fi Direct de l'appareil local
    //    (`WifiP2pDevice.deviceAddress` = `02:00:00:00:00:00`). Le tirage
    //    aléatoire + backoff (10 s / 60 s) converge en quelques cycles et
    //    évite que les deux appareils dialent indéfiniment en même temps.
    if (_role == WifiP2pRole.none && _clientSocket == null) {
      final dialable = usable
          .where(
              (Map<String, dynamic> p) => _canDial(p['address'] as String, now))
          .toList();
      if (dialable.isEmpty) return;
      final peer = dialable[_random.nextInt(dialable.length)];
      final address = peer['address'] as String;
      _lastDialled[address] = now;
      unawaited(_dial(address));
      return;
    }

    // 2) Group owner : invite les autres pairs StreetPhare à rejoindre le
    //    groupe existant (Android ajoute le client au groupe du GO).
    if (_role == WifiP2pRole.groupOwner) {
      final dialable = usable
          .where(
              (Map<String, dynamic> p) => _canDial(p['address'] as String, now))
          .toList();
      if (dialable.isEmpty) return;
      final address =
          dialable[_random.nextInt(dialable.length)]['address'] as String;
      _lastDialled[address] = now;
      unawaited(_dial(address));
    }
  }

  /// Un pair peut-il être (re)sollicité maintenant ?
  bool _canDial(String address, DateTime now) {
    final failed = _failedDialled[address];
    if (failed != null && now.difference(failed) < failureCooldown) {
      return false;
    }
    final last = _lastDialled[address];
    if (last != null && now.difference(last) < connectCooldown) return false;
    return true;
  }

  Future<void> _dial(String address) async {
    try {
      final accepted = await _channel.connect(address);
      if (!accepted) {
        _failedDialled[address] = DateTime.now();
        _log('négociation refusée avec $address');
        return;
      }
      _log('négociation Wi-Fi Direct lancée avec $address');
      // Android peut accepter la demande puis échouer (timeout, refus côté
      // pair) : sans retour d'état, on met le pair de côté un moment pour
      // laisser la place aux autres candidats.
      _negotiationTimer?.cancel();
      _negotiationTimer = Timer(negotiationTimeout, () {
        _negotiationTimer = null;
        if (_role == WifiP2pRole.none && _started && !_disposed) {
          _failedDialled[address] = DateTime.now();
          _log('négociation sans groupe après ${negotiationTimeout.inSeconds}s '
              'avec $address → pair mis de côté');
        }
      });
    } catch (e) {
      _failedDialled[address] = DateTime.now();
      _log('connect($address): $e');
    }
  }

  // ── Émission ─────────────────────────────────────────────────────────────

  @override
  Future<void> broadcast(String payload) async {
    if (_disposed || !_started) return;
    if (_ownerServer != null) {
      _relayToOwnerClients(payload);
      return;
    }
    final client = _clientSocket;
    if (client == null) return;
    _writeTo(client, payload);
  }

  @override
  Future<void> sendTo(MeshPeer peer, String payload) async {
    // Topologie en étoile : tout message transite par le group owner, qui le
    // relaie aux autres clients — un `broadcast` couvre donc le cas ciblé.
    await broadcast(payload);
  }

  // ── Cadres TCP ───────────────────────────────────────────────────────────

  /// Trame = chaîne JSON encodée + saut de ligne (aucun `\n` littéral possible
  /// dans `jsonEncode`).
  String _encodeFrame(String payload) => '${jsonEncode(payload)}\n';

  String? _decodeFrame(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      return decoded is String && decoded.isNotEmpty ? decoded : null;
    } catch (e) {
      _log('trame invalide ignorée : $e');
      return null;
    }
  }

  void _writeTo(Socket socket, String payload) {
    try {
      socket.add(utf8.encode(_encodeFrame(payload)));
    } catch (e) {
      _log('écriture socket : $e');
    }
  }

  void _listenSocket(
    Socket socket, {
    required void Function(String payload) onFrame,
    required void Function() onClosed,
  }) {
    final sub =
        utf8.decoder.bind(socket).transform(const LineSplitter()).listen(
      (line) {
        final payload = _decodeFrame(line);
        if (payload != null) onFrame(payload);
      },
      onError: (Object e) {
        _log('socket: $e');
        onClosed();
      },
      onDone: onClosed,
      cancelOnError: true,
    );
    _socketSubs[socket] = sub;
  }

  Future<void> _onSocketClosed(Socket socket) async {
    final sub = _socketSubs.remove(socket);
    if (sub != null) await sub.cancel();

    if (_ownerClients.remove(socket)) {
      socket.destroy();
      _log('client déconnecté (${_ownerClients.length} restant(s))');
      return;
    }

    if (identical(_clientSocket, socket)) {
      _clientSocket = null;
      socket.destroy();
      _log('lien vers le group owner perdu');
      final owner = _groupOwnerAddress;
      if (_role == WifiP2pRole.client && owner != null && owner.isNotEmpty) {
        _scheduleClientRetry(owner);
      }
    }
  }

  void _emitIncoming(String payload) {
    if (_disposed || _incomingController.isClosed) return;
    _log('trame reçue (${payload.length} o)');
    _incomingController.add(payload);
  }

  // ── Arrêt / libération ───────────────────────────────────────────────────

  @override
  Future<void> stop() async {
    if (!_started) return;
    _started = false;

    _ownerRetryTimer?.cancel();
    _ownerRetryTimer = null;
    _clientRetryTimer?.cancel();
    _clientRetryTimer = null;
    _negotiationTimer?.cancel();
    _negotiationTimer = null;

    final sub = _eventSub;
    _eventSub = null;
    if (sub != null) await sub.cancel();

    try {
      await _channel.stopDiscovery();
      await _channel.disconnect();
    } catch (e) {
      _log('arrêt natif: $e');
    }

    await _closeDataPlane();
    _role = WifiP2pRole.none;
    _log('arrêté');
  }

  Future<void> _closeDataPlane() async {
    final server = _ownerServer;
    _ownerServer = null;

    final sockets = <Socket>[
      ..._ownerClients,
      if (_clientSocket != null) _clientSocket!,
    ];
    _ownerClients.clear();
    _clientSocket = null;

    for (final socket in sockets) {
      final sub = _socketSubs.remove(socket);
      if (sub != null) await sub.cancel();
      try {
        socket.destroy();
      } catch (e) {
        _log('destroy socket: $e');
      }
    }

    if (server != null) {
      try {
        await server.close();
      } catch (e) {
        _log('close server: $e');
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ownerRetryTimer?.cancel();
    _ownerRetryTimer = null;
    _clientRetryTimer?.cancel();
    _clientRetryTimer = null;
    _negotiationTimer?.cancel();
    _negotiationTimer = null;

    final sub = _eventSub;
    _eventSub = null;
    if (sub != null) unawaited(sub.cancel());

    unawaited(_closeDataPlane());
    if (!_incomingController.isClosed) {
      unawaited(_incomingController.close());
    }
    _channelInstance?.dispose();
  }

  void _log(String message) {
    if (kDebugMode) debugPrint('[WiFiP2P] $message');
  }
}
