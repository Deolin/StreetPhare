// lib/network/transports/ble_transport.dart
//
// Transport BLE (Bluetooth Low Energy) — v3.1 FULL-DUPLEX
//
// === ÉCHANGE DE DONNÉES BIDIRECTIONNEL ===
//
// À partir de la v3.0, le transport BLE est un transport complet :
//
//   1. **Scan passif** : détection des devices StreetPhare via l'UUID
//      de service `kStreetPhareBleServiceUuid` (comptage HIVE).
//
//   2. **Connexion GATT automatique** : pour chaque device détecté
//      portant la signature StreetPhare, une connexion GATT est établie.
//      Les services sont découverts, et la caractéristique de données
//      est souscrite pour recevoir les notifications entrantes.
//
//   3. **broadcast(String payload)** : écrit le payload sur la
//      caractéristique de données de TOUS les devices connectés
//      (write without response pour la latence minimale).
//
//   4. **sendTo(MeshPeer peer, String payload)** : écrit le payload
//      sur la caractéristique de données d'un device ciblé.
//
//   5. **incoming Stream** : les données reçues via notifications
//      GATT sont poussées dans le flux `incoming` pour traitement
//      par le `P2PMeshService`.
//
//   6. **Ping de présence** : émission périodique d'un advertisement
//      BLE contenant le peerId. Auto-comptage HIVE local.
//
// === Gestion des connexions ===
//
//   - Maximum 7 connexions GATT simultanées (limite BLE standard).
//   - Reconnexion automatique avec backoff exponentiel (2s → 60s).
//   - Timeout de connexion : 10 secondes.
//   - Nettoyage périodique des connexions mortes (toutes les 30s).
//
// === Identifiant de pair (UUID de session anonyme) ===
//
// Chaque instance embarque un `peerId` stable (par défaut,
// l'`ephemeralUserId` du `NetworkCoordinator`). Ce peerId est
// inclus dans tous les pings de présence et dans un header de
// chaque message pour le dédoublonnage côté récepteur.
//
// === Correction ANR (v2.0 conservée) ===
//
//   - Throttling 2s des découvertes pour éviter les rafales.
//   - `scheduleMicrotask` pour céder la main à l'event loop.
//   - `Future.microtask` entre les opérations GATT lourdes.
//
// === Correction crash v3.1 ===
//
//   - Plafonnement des tentatives de reconnexion (max 10) pour éviter
//     l'overflow de pow(2, 125) qui produit delayMs=0 → boucle infinie.
//   - Détection de BleAdapterDisabledException : cooldown de 5 secondes
//     quand l'adaptateur Bluetooth est désactivé, au lieu de re-tenter
//     immédiatement en boucle.
//
// === Correction coupure Bluetooth v3.2 ===
//
//   - Écoute de `statusStream` (BleStatus) : quand l'adaptateur passe
//     `poweredOff` (ou unauthorized/unsupported), le scan et les
//     reconnexions sont suspendus et les liens GATT purgés ; au retour
//     `ready`, GATT server + advertising + scan sont relancés
//     automatiquement (sans redémarrer l'app).
//   - Erreur de scan (`Bluetooth disabled (code 1)`) : le flux de scan
//     s'arrête définitivement côté plugin → reprise planifiée avec backoff
//     borné (2s → 10s), logguée une seule fois par coupure.
//   - Reconnexions différées tant que l'adaptateur est indisponible
//     (détection étendue : « Bluetooth disabled », DeadObjectException…).
//   - Erreur de notification GATT → connexion morte retirée au lieu d'être
//     conservée « prête ».

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/network/peer_counter_service.dart';
import '../p2p_mesh_service.dart';

/// UUID du service GATT StreetPhare.
const String kStreetPhareBleServiceUuid =
    '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
const String kStreetPhareBleCharUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';

/// Nombre maximal de connexions GATT simultanées.
const int _maxConnections = 7;

/// Timeout de connexion GATT.
const Duration _connectionTimeout = Duration(seconds: 10);

/// Transport BLE full-duplex pour la propagation P2P.
///
/// Combine scanning d'advertisements (comptage HIVE) et échange de
/// données via connexions GATT (broadcast / sendTo / incoming).
class BleMeshTransport with WidgetsBindingObserver implements MeshTransport {
  BleMeshTransport({
    FlutterReactiveBle? ble,
    String? peerId,
    Duration pingInterval = const Duration(seconds: 8),
    Duration scanRestartBaseDelay = const Duration(seconds: 2),
    Duration scanRestartMaxDelay = const Duration(seconds: 10),
    Duration nativePeripheralStartDelay = const Duration(milliseconds: 500),
    ScanMode foregroundScanMode = ScanMode.balanced,
    ScanMode backgroundScanMode = ScanMode.lowPower,
  })  : _pingInterval = pingInterval,
        _scanRestartBaseDelay = scanRestartBaseDelay,
        _scanRestartMaxDelay = scanRestartMaxDelay,
        _nativePeripheralStartDelay = nativePeripheralStartDelay,
        _foregroundScanMode = foregroundScanMode,
        _backgroundScanMode = backgroundScanMode,
        _scanMode = foregroundScanMode,
        _bleOverride = ble,
        _peerId = peerId ?? _generateRandomPeerId();

  /// Instance BLE injectée pour les tests (sinon `null` → création lazy).
  final FlutterReactiveBle? _bleOverride;

  /// Instance native créée paresseusement.
  ///
  /// Elle n'est JAMAIS créée dans le constructeur : appeler `FlutterReactiveBle()`
  /// déclenche `initialize()` de manière asynchrone et non surveillée
  /// (`_trackStatus()`), ce qui lève `MissingPluginException(initialize)` sur
  /// toute plateforme sans implémentation BLE native (Windows/Linux/Web).
  /// La création est donc différée jusqu'au premier usage réel, c'est-à-dire
  /// APRES le garde `isAvailable` dans [start] — jamais à la simple construction.
  FlutterReactiveBle? _bleInstance;

  FlutterReactiveBle get _ble =>
      _bleInstance ??= _bleOverride ?? FlutterReactiveBle();

  /// Identifiant STABLE de l'appareil émetteur.
  final String _peerId;

  /// Intervalle entre deux pings BLE de présence.
  final Duration _pingInterval;

  /// Mode de scan BLE au premier plan (balanced : bon compromis
  /// découverte ↔ batterie) et en arrière-plan (lowPower : duty cycle réduit,
  /// ~10 % du temps — moins de consommation radio).
  final ScanMode _foregroundScanMode;
  final ScanMode _backgroundScanMode;

  /// Mode de scan courant (appliqué au prochain [_startScan]).
  ScanMode _scanMode;

  /// Vrai si l'observateur du cycle de vie de l'app est enregistré.
  bool _lifecycleObserved = false;

  /// UUIDs du service et de la caractéristique GATT StreetPhare.
  static final Uuid serviceUuid = Uuid.parse(kStreetPhareBleServiceUuid);
  static final Uuid characteristicUuid = Uuid.parse(kStreetPhareBleCharUuid);

  @override
  String get name => 'ble';

  /// Expose le peerId local.
  String get peerId => _peerId;

  final _incomingController = StreamController<String>.broadcast();
  @override
  Stream<String> get incoming => _incomingController.stream;

  /// Abonnement au flux GATT natif (EventChannel). Conservé pour être annulé
  /// dans [stop] — sinon chaque redémarrage du transport empilait un listener
  /// supplémentaire (événements reçus en double).
  StreamSubscription<dynamic>? _gattEventSub;

  /// Pairs connectés à NOTRE serveur GATT natif : ils écrivent chez nous et se
  /// sont abonnés aux notifications (cf. `MainActivity.kt`). Ils sont donc
  /// joignables en sortie via `notifyCharacteristicChanged()` — canal
  /// `streetphare/ble_gatt`, méthode `sendTo`.
  ///
  /// Indispensable quand l'appareil n'a AUCUNE connexion GATT **sortante**
  /// (cas observé : Wi-Fi coupé, BLE seul → les pairs se connectent à nous,
  /// on reçoit leurs writes… mais `broadcast()` n'écrivait que sur
  /// `_connections`, vide → l'appareil n'émettait plus rien).
  final Map<String, DateTime> _gattServerPeers = <String, DateTime>{};

  /// Durée de validité d'un pair serveur (dernier message reçu de lui).
  static const Duration _gattServerPeerTtl = Duration(seconds: 90);

  // ── MTU & fragmentation BLE ───────────────────────────────────────
  /// MTU par défaut d'une connexion BLE (attribut ATT : 23 octets, dont
  /// 3 d'en-tête → 20 octets utiles).
  static const int _defaultBleMtu = 23;

  /// En-tête de fragment `#<id>,<index>,<total>#` (≤ 16 octets) : n'est utilisé
  /// que si le frame dépasse la capacité d'une écriture/notification (MTU-3).
  ///
  /// Les messages Hive P2P font 645–874 octets : sans fragmentation, ils
  /// dépassaient la limite GATT (512 o pour `notifyCharacteristicChanged`,
  /// `MTU-3` pour une écriture) → exceptions et messages perdus.
  static const int _fragmentHeaderMaxLength = 16;

  /// Taille maximale d'un message réassemblé (garde-fou mémoire).
  static const int _maxReassembledLength = 64 * 1024;

  /// MTU négocié par connexion GATT sortante (client).
  final Map<String, int> _mtuByDevice = <String, int>{};

  /// MTU courant des pairs connectés à notre serveur GATT natif
  /// (`onMtuChanged` côté Kotlin, transmis avec chaque événement).
  final Map<String, int> _serverMtuByPeer = <String, int>{};

  /// Tampons de réassemblage des fragments (`deviceId|id`).
  final Map<String, _FragmentBuffer> _fragments = <String, _FragmentBuffer>{};

  // ── Scan ──────────────────────────────────────────────────────────
  StreamSubscription<DiscoveredDevice>? _scanSub;
  bool _started = false;

  /// Anti-saturation : cache des devices déjà signalés récemment.
  final Map<String, DateTime> _lastDeviceSeen = {};
  static const Duration _deviceThrottleWindow = Duration(seconds: 2);

  /// Nettoie périodiquement le cache des devices vus.
  Timer? _throttleCleanupTimer;

  // ── Connexions GATT ───────────────────────────────────────────────
  /// Devices actuellement connectés (deviceId → état).
  final Map<String, _BleConnection> _connections = {};

  /// Queue des devices prêts à être connectés.
  final Set<String> _pendingConnections = {};

  /// Subscriptions de connexion en cours.
  final Map<String, StreamSubscription<ConnectionStateUpdate>> _connectSubs =
      {};

  // ── Ping ──────────────────────────────────────────────────────────
  Timer? _pingTimer;

  // ── Reconnexion ───────────────────────────────────────────────────
  final Map<String, int> _reconnectAttempts = {};
  final Map<String, Timer> _reconnectTimers = {};
  static const Duration _reconnectBaseDelay = Duration(seconds: 2);
  static const Duration _reconnectMaxDelay = Duration(seconds: 60);

  /// Plafond absolu des tentatives de reconnexion pour éviter l'overflow
  /// du backoff exponentiel : pow(2, 125) overflow en int → delayMs = 0
  /// → boucle infinie de reconnexion immédiate → FATAL EXCEPTION.
  static const int _reconnectMaxAttempts = 10;

  /// Cooldown quand l'adaptateur Bluetooth est désactivé. Évite les
  /// rafales de tentatives quand l'utilisateur a coupé le BT manuellement.
  static const Duration _adapterDisabledCooldown = Duration(seconds: 5);

  /// Timestamp de la dernière détection d'adaptateur désactivé.
  DateTime? _lastAdapterDisabledTime;

  /// Paramètres de reprise du scan et du démarrage peripheral natif
  /// (surchargeables pour les tests).
  final Duration _scanRestartBaseDelay;
  final Duration _scanRestartMaxDelay;
  final Duration _nativePeripheralStartDelay;

  // ── État de l'adaptateur Bluetooth (statusStream) ──────────────────
  /// `false` quand l'adaptateur est connu comme indisponible (Bluetooth
  /// coupé, non autorisé…). Tant qu'il est `false`, aucune reconnexion n'est
  /// planifiée et le scan reste arrêté ; tout est relancé à son retour.
  bool _adapterAvailable = true;

  /// Abonnement au flux d'état de l'adaptateur BLE.
  StreamSubscription<BleStatus>? _adapterStatusSub;

  /// Timer de reprise automatique du scan après une erreur (ex : Bluetooth
  /// coupé en pleine session → `Bluetooth disabled (code 1)`).
  Timer? _scanRestartTimer;
  int _scanRestartAttempt = 0;

  /// Anti-spam de logs : vrai une fois l'erreur « Bluetooth désactivé »
  /// journalisée pour la coupure en cours.
  bool _loggedScanDisabled = false;

  // ── Nettoyage ─────────────────────────────────────────────────────
  Timer? _deadConnectionCleanupTimer;

  // ── BLE Advertising natif (MethodChannel) ─────────────────────────
  /// Canal platform pour le BLE advertising (mode peripheral GATT server).
  /// Ce canal n'est disponible QUE sur Android (natif via MainActivity.kt).
  static const _advertiserChannel = MethodChannel('streetphare/ble_advertiser');

  // ── GATT Server natif (MethodChannel + EventChannel) ──────────────
  /// Canal method pour piloter le serveur GATT natif.
  static const _gattChannel = MethodChannel('streetphare/ble_gatt');

  /// Canal event pour recevoir les données entrantes du serveur GATT.
  static const _gattEventChannel = EventChannel('streetphare/ble_gatt_events');

  // ──────────────────────────────────────────────────────────────────
  // isAvailable
  // ──────────────────────────────────────────────────────────────────

  @override
  bool get isAvailable {
    // Le BLE n'est pas disponible sur le Web.
    if (kIsWeb) return false;
    final platform = defaultTargetPlatform;
    return platform == TargetPlatform.android ||
        platform == TargetPlatform.iOS ||
        platform == TargetPlatform.macOS;
  }

  // ──────────────────────────────────────────────────────────────────
  // start()
  // ──────────────────────────────────────────────────────────────────

  @override
  Future<void> start() async {
    if (_started) return;

    // Double sécurité : ne jamais initialiser le BLE natif sur une
    // plateforme non supportée. Le coordinateur vérifie déjà `isAvailable`
    // avant d'appeler start(), mais on se protège aussi ici pour qu'un
    // appel direct ne déclenche jamais `MissingPluginException` en créant
    // l'instance native (`FlutterReactiveBle()`) en dehors d'un contexte
    // où le plugin est réellement disponible.
    if (!isAvailable) {
      if (kDebugMode) {
        debugPrint(
            '[BLE] start() ignoré : BLE indisponible sur cette plateforme');
      }
      return;
    }

    _started = true;
    _adapterAvailable = true;
    _loggedScanDisabled = false;

    final permissionsOk = await _requestBlePermissions();
    if (!permissionsOk) {
      if (kDebugMode) {
        debugPrint('[BLE] Permissions refusées, scan désactivé');
      }
      _started = false;
      return;
    }

    // Enregistre l'identifiant local pour exclusion du compteur HIVE.
    PeerCounterService.instance.setLocalPeerId(_peerId);

    // Suit le cycle de vie de l'app pour adapter le mode de scan
    // (balanced au premier plan ↔ lowPower en arrière-plan).
    _observeLifecycle();

    // ── Surveillance de l'adaptateur Bluetooth ────────────────────────
    // Permet de suspendre proprement le scan et les reconnexions quand
    // l'utilisateur coupe le Bluetooth (ou quand le service Bluetooth
    // redémarre : onBluetoothServiceDown / DeadObjectException), puis de
    // relancer automatiquement scan + advertising à son retour.
    _subscribeAdapterStatus();

    // ── BLE Advertising natif + GATT Server ─────────────────────────
    await _startNativePeripheral();

    // ── Écoute des données entrantes du GATT server natif ──
    // Le serveur GATT natif reçoit les writes des clients distants
    // et les transmet à Dart via cet EventChannel.
    try {
      _gattEventSub =
          _gattEventChannel.receiveBroadcastStream().listen((event) {
        if (event is Map) {
          final deviceId = event['deviceId'] as String? ?? '';
          final data = event['data'] as String?;
          if (event['connected'] == false && deviceId.isNotEmpty) {
            // Déconnexion côté serveur GATT natif : le pair n'est plus
            // joignable. Sans cette purge, on continuait à « notifier » un
            // fantôme (file d'attente native qui rejouait de vieilles
            // trames à la reconnexion).
            _gattServerPeers.remove(deviceId);
            _serverMtuByPeer.remove(deviceId);
            return;
          }
          if (deviceId.isNotEmpty) {
            // Ce pair est joignable en sortie : il est connecté à notre
            // serveur GATT natif (et abonné aux notifications).
            _gattServerPeers[deviceId] = DateTime.now();
            final mtu = event['mtu'];
            if (mtu is int && mtu > 0) {
              _serverMtuByPeer[deviceId] = mtu;
            }
          }
          if (data != null) {
            // Un write distant peut être un fragment (`#id,i,n#…`) d'un frame
            // trop gros pour une seule écriture ATT (MTU-3 octets).
            final frame = _reassemble(deviceId, data);
            if (frame == null) {
              if (kDebugMode) {
                debugPrint('[BLE] fragment GATT serveur incomplet de $deviceId '
                    '(${data.length} octets) — en attente de la suite');
              }
            } else {
              _handleIncomingFrame(deviceId, frame);
              if (kDebugMode) {
                debugPrint(
                    '[BLE] ← GATT natif reçu de $deviceId (${frame.length} octets)');
              }
            }
          }
        }
      }, onError: (Object e) {
        if (kDebugMode) debugPrint('[BLE] erreur EventChannel GATT: $e');
      });
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] EventChannel GATT indisponible: $e');
      }
    }

    // ── Scan passif avec connexion GATT automatique ──
    _startScan();

    // ── Ping de présence périodique ──
    _pingTimer = Timer.periodic(_pingInterval, (_) {
      scheduleMicrotask(_sendPresencePing);
    });
    scheduleMicrotask(_sendPresencePing);

    // ── Nettoyage périodique ──
    _throttleCleanupTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _cleanupThrottleCache(),
    );
    _deadConnectionCleanupTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _cleanupDeadConnections(),
    );

    if (kDebugMode) {
      debugPrint('[BLE] v3.1 full-duplex démarré — peerId=$_peerId');
    }
  }

  // ──────────────────────────────────────────────────────────────────
  // stop()
  // ──────────────────────────────────────────────────────────────────

  @override
  Future<void> stop() async {
    _unobserveLifecycle();
    // ── Arrêt de la publicité BLE native et du GATT server ─────────
    _stopNativeAdvertising();
    _stopNativeGattServer();

    // Annule l'écoute du flux GATT natif : sans cela, chaque redémarrage du
    // transport (retour au premier plan) empilait un listener de plus et les
    // événements GATT étaient délivrés en double.
    await _gattEventSub?.cancel();
    _gattEventSub = null;

    _pingTimer?.cancel();
    _pingTimer = null;
    _throttleCleanupTimer?.cancel();
    _throttleCleanupTimer = null;
    _deadConnectionCleanupTimer?.cancel();
    _deadConnectionCleanupTimer = null;

    // Coupe la surveillance de l'adaptateur et les reprises de scan.
    await _adapterStatusSub?.cancel();
    _adapterStatusSub = null;
    _scanRestartTimer?.cancel();
    _scanRestartTimer = null;
    _scanRestartAttempt = 0;
    _loggedScanDisabled = false;
    _adapterAvailable = true;

    _cancelScan();

    // Déconnecte tous les devices GATT.
    await _disconnectAll();

    _lastDeviceSeen.clear();
    _reconnectAttempts.clear();
    _gattServerPeers.clear();
    _mtuByDevice.clear();
    _serverMtuByPeer.clear();
    _fragments.clear();
    for (final t in _reconnectTimers.values) {
      t.cancel();
    }
    _reconnectTimers.clear();
    _pendingConnections.clear();
    _lastAdapterDisabledTime = null;
    _started = false;
  }

  // ──────────────────────────────────────────────────────────────────
  // Adaptateur Bluetooth (statusStream) : suspension / reprise
  // ──────────────────────────────────────────────────────────────────

  /// S'abonne au flux d'état de l'adaptateur BLE (`statusStream`).
  void _subscribeAdapterStatus() {
    try {
      unawaited(_adapterStatusSub?.cancel());
      _adapterStatusSub = _ble.statusStream.listen(
        _onAdapterStatus,
        onError: (Object e) {
          if (kDebugMode) debugPrint('[BLE] statusStream erreur: $e');
        },
      );
    } catch (e) {
      if (kDebugMode) debugPrint('[BLE] statusStream indisponible: $e');
    }
  }

  /// Réagit aux changements d'état de l'adaptateur Bluetooth.
  ///
  /// `ready` = tout est opérationnel ; `unknown` = pas encore déterminé
  /// (on ne coupe rien). Tout autre état (`poweredOff`, `unauthorized`,
  /// `unsupported`, `locationServicesDisabled`) suspend scan et reconnexions.
  void _onAdapterStatus(BleStatus status) {
    if (kDebugMode) debugPrint('[BLE] adaptateur → $status');

    final available = status == BleStatus.ready || status == BleStatus.unknown;

    if (!available) {
      final alreadyDown = !_adapterAvailable;
      _adapterAvailable = false;
      _lastAdapterDisabledTime = DateTime.now();
      if (!alreadyDown) _onAdapterUnavailable(status);
      return;
    }

    if (status == BleStatus.ready && !_adapterAvailable) {
      // Retour de l'adaptateur après une coupure : on relance tout.
      _adapterAvailable = true;
      _lastAdapterDisabledTime = null;
      _loggedScanDisabled = false;
      _onAdapterAvailable();
      return;
    }

    _adapterAvailable = true;
  }

  /// Adaptateur devenu indisponible (Bluetooth coupé, service redémarré…) :
  /// on arrête proprement le scan et on purge les liens GATT, sans tenter
  /// d'opérations natives (elles échoueraient avec DeadObjectException).
  void _onAdapterUnavailable(BleStatus status) {
    if (kDebugMode) {
      debugPrint('[BLE] adaptateur indisponible ($status) — scan et '
          'reconnexions suspendus');
    }
    _cancelScan();
    _scanRestartTimer?.cancel();
    _scanRestartTimer = null;
    _scanRestartAttempt = 0;

    for (final t in _reconnectTimers.values) {
      t.cancel();
    }
    _reconnectTimers.clear();
    _reconnectAttempts.clear();
    _pendingConnections.clear();

    for (final sub in _connectSubs.values) {
      unawaited(sub.cancel());
    }
    _connectSubs.clear();

    for (final conn in _connections.values) {
      unawaited(conn.notificationSub.cancel());
    }
    _connections.clear();
  }

  /// Adaptateur revenu `ready` : redémarre GATT server + advertising natifs
  /// (tués avec l'adaptateur) puis relance le scan.
  void _onAdapterAvailable() {
    if (kDebugMode) {
      debugPrint('[BLE] adaptateur disponible — reprise du scan et de '
          'l\'advertising');
    }
    unawaited(_startNativePeripheral().then((_) {
      if (_started && _adapterAvailable) _startScan();
    }));
  }

  // ──────────────────────────────────────────────────────────────────
  // Peripheral natif (GATT server + advertising)
  // ──────────────────────────────────────────────────────────────────

  /// Démarre le GATT server natif PUIS l'advertising.
  ///
  /// ORDRE CRITIQUE : le GATT server DOIT être prêt AVANT l'advertising.
  /// Si on lance l'advertising en premier, un client distant peut se
  /// connecter et faire discoverServices() avant que addService() ait
  /// terminé → « service introuvable ».
  ///
  /// PROTECTION ANTI-CRASH : certains téléphones (ex: 2201116SG) refusent
  /// GattService.registerServer même après `_requestBlePermissions()`.
  /// On wrappe dans un try/catch pour dégrader en mode scan-only.
  Future<void> _startNativePeripheral() async {
    try {
      await _startNativeGattServer();
      // Petit délai pour laisser addService() + onServiceAdded()
      // se propager jusqu'au Bluetooth stack.
      await Future<void>.delayed(_nativePeripheralStartDelay);
      _startNativeAdvertising();
    } on MissingPluginException catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] Plugin natif GATT/advertising manquant : $e');
      }
    } on PlatformException catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] PlatformException GATT/advertising : $e');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] Erreur GATT server/advertising : $e');
      }
    }
  }

  // ──────────────────────────────────────────────────────────────────
  // Scan : démarrage, arrêt, reprise après erreur
  // ──────────────────────────────────────────────────────────────────

  /// Démarre (ou redémarre) le scan BLE. Idempotent : ne fait rien si un
  /// scan est déjà actif ou si l'adaptateur est indisponible.
  void _startScan() {
    if (!_started || !_adapterAvailable || _scanSub != null) return;

    _scanSub = _ble.scanForDevices(
      withServices: [serviceUuid],
      scanMode: _scanMode,
    ).listen(
      _onDeviceDiscovered,
      onError: _onScanError,
    );
    _scanRestartAttempt = 0;
  }

  // ──────────────────────────────────────────────────────────────────
  // Mode de scan adaptatif (batterie) + cycle de vie de l'app
  // ──────────────────────────────────────────────────────────────────

  /// S'abonne au cycle de vie de l'application (une seule fois). Ignoré si
  /// le binding Flutter n'est pas initialisé (tests unitaires purs).
  void _observeLifecycle() {
    if (_lifecycleObserved) return;
    try {
      WidgetsBinding.instance.addObserver(this);
      _lifecycleObserved = true;
    } catch (_) {
      // Binding non initialisé : pas d'observation du cycle de vie.
    }
  }

  void _unobserveLifecycle() {
    if (!_lifecycleObserved) return;
    _lifecycleObserved = false;
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {
      // Rien à faire.
    }
  }

  /// Adapte le mode de scan au cycle de vie de l'app : premier plan →
  /// [foregroundScanMode] (balanced), arrière-plan → [backgroundScanMode]
  /// (lowPower : duty cycle réduit → moins de consommation radio).
  ///
  /// `inactive` (volet de notifications, dialogue système…) est ignoré pour
  /// éviter les basculements intempestifs.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        setScanMode(_backgroundScanMode);
      case AppLifecycleState.resumed:
        setScanMode(_foregroundScanMode);
      case AppLifecycleState.inactive:
        break;
    }
  }

  /// Change le mode de scan BLE courant. Si un scan est actif, il est
  /// redémarré pour appliquer immédiatement le nouveau mode.
  @visibleForTesting
  void setScanMode(ScanMode mode) {
    if (mode == _scanMode) return;
    _scanMode = mode;
    if (_scanSub != null) {
      _cancelScan();
      _startScan();
    }
  }

  /// Annule le scan courant (sans planifier de reprise).
  void _cancelScan() {
    final sub = _scanSub;
    _scanSub = null;
    if (sub != null) unawaited(sub.cancel());
  }

  /// Gère une erreur du flux de scan.
  ///
  /// Cas typique (logcat) : l'utilisateur coupe le Bluetooth →
  /// `GenericFailure<ScanFailure>(message: "Bluetooth disabled (code 1)")`.
  /// Le flux de scan s'arrête alors définitivement si on ne planifie pas de
  /// reprise : le BLE restait mort jusqu'au redémarrage de l'app.
  void _onScanError(Object e) {
    _cancelScan();

    final disabled = isAdapterUnavailableError(e);
    if (disabled) {
      // On ne loggue qu'une fois par coupure (évite la rafale de logs).
      if (!_loggedScanDisabled) {
        _loggedScanDisabled = true;
        if (kDebugMode) {
          debugPrint('[BLE] scan interrompu : Bluetooth désactivé — '
              'reprise automatique à la réactivation');
        }
      }
      _lastAdapterDisabledTime = DateTime.now();
    } else if (kDebugMode) {
      debugPrint('[BLE] scan error (reprise planifiée): $e');
    }

    // Reprise automatique : soit immédiate via statusStream (`ready`), soit
    // par ce timer si l'appareil n'émet pas d'événement de statut.
    _scheduleScanRestart();
  }

  /// Planifie une nouvelle tentative de scan avec un backoff borné
  /// (base, ×2, ×4… plafonné à `_scanRestartMaxDelay`).
  void _scheduleScanRestart() {
    if (!_started) return;
    _scanRestartTimer?.cancel();
    final attempt = _scanRestartAttempt;
    _scanRestartAttempt = (attempt + 1).clamp(0, 8);
    final factor = 1 << attempt.clamp(0, 4);
    final delayMs = (_scanRestartBaseDelay * factor)
        .inMilliseconds
        .clamp(0, _scanRestartMaxDelay.inMilliseconds);
    _scanRestartTimer = Timer(Duration(milliseconds: delayMs), () {
      _scanRestartTimer = null;
      if (_started && _adapterAvailable && _scanSub == null) {
        _startScan();
      }
    });
  }

  /// Vrai si l'erreur indique que l'adaptateur Bluetooth est indisponible
  /// (coupé, service redémarré…). Exposé pour les tests.
  @visibleForTesting
  static bool isAdapterUnavailableError(Object? error) {
    if (error == null) return false;
    final s = error.toString().toLowerCase();
    return s.contains('adapter') ||
        s.contains('bluetooth disabled') ||
        s.contains('bluetooth off') ||
        s.contains('bluetooth is off') ||
        s.contains('poweredoff') ||
        s.contains('deadobject');
  }

  /// Vrai si un scan BLE est actuellement en cours. Exposé pour les tests.
  @visibleForTesting
  bool get debugScanActive => _scanSub != null;

  /// Vrai si l'adaptateur est considéré disponible. Exposé pour les tests.
  @visibleForTesting
  bool get debugAdapterAvailable => _adapterAvailable;

  // ──────────────────────────────────────────────────────────────────
  // broadcast(String payload)
  // ──────────────────────────────────────────────────────────────────

  @override
  Future<void> broadcast(String payload) async {
    if (!_started) return;

    final frame = _buildFrame(payload);
    final disconnected = <String>[];

    for (final entry in _connections.entries) {
      final conn = entry.value;
      if (!conn.isReady) continue;

      try {
        final ok = await _writeFrameToDevice(entry.key, frame);
        if (!ok) {
          // MTU trop faible pour fragmenter : on n'insiste pas, mais le lien
          // reste valide (pas de déconnexion).
          continue;
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[BLE] broadcast erreur vers ${entry.key}: $e');
        }
        disconnected.add(entry.key);
      }
    }

    // Nettoie les connexions mortes.
    for (final id in disconnected) {
      await _disconnectDevice(id);
    }

    if (kDebugMode && _connections.isNotEmpty) {
      debugPrint(
        '[BLE] broadcast → ${_connections.length - disconnected.length}/'
        '${_connections.length} devices (${frame.length} octets)',
      );
    }

    // Émission sur les pairs connectés à NOTRE serveur GATT (connexions
    // entrantes) : sans cela, un appareil sans connexion GATT sortante
    // recevait les messages sans jamais pouvoir en émettre.
    await _broadcastViaNativeGattServer(frame);
  }

  /// Écrit le frame chez les pairs connectés à notre serveur GATT natif
  /// (`notifyCharacteristicChanged()` côté `MainActivity.kt`), en fragmentant
  /// selon le MTU négocié de chaque pair.
  Future<void> _broadcastViaNativeGattServer(List<int> frame) async {
    final peers = _liveGattServerPeers;
    if (peers.isEmpty) return;

    final text = utf8.decode(frame);
    var sent = 0;
    for (final deviceId in peers) {
      final mtu = _serverMtuByPeer[deviceId] ?? _defaultBleMtu;
      final fragments = _fragmentFrame(text, mtu);
      if (fragments.isEmpty) {
        if (kDebugMode) {
          debugPrint('[BLE] notify GATT serveur → $deviceId impossible '
              '(MTU $mtu trop faible pour ${frame.length} o)');
        }
        continue;
      }
      try {
        for (final fragment in fragments) {
          await _gattChannel.invokeMethod<void>('sendTo', <String, dynamic>{
            'deviceId': deviceId,
            'data': Uint8List.fromList(utf8.encode(fragment)),
          });
        }
        sent++;
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[BLE] notify GATT serveur → $deviceId erreur: $e');
        }
      }
    }
    if (kDebugMode && sent > 0) {
      debugPrint(
        '[BLE] broadcast via GATT serveur → $sent/${peers.length} pair(s) '
        '(${frame.length} octets)',
      );
    }
  }

  /// Pairs joignables via notre serveur GATT (clients BLE distants vus
  /// récemment). Purge les entrées expirées.
  List<String> get _liveGattServerPeers {
    final now = DateTime.now();
    _gattServerPeers
        .removeWhere((_, seen) => now.difference(seen) > _gattServerPeerTtl);
    return _gattServerPeers.keys.toList();
  }

  // ──────────────────────────────────────────────────────────────────
  // sendTo(MeshPeer peer, String payload)
  // ──────────────────────────────────────────────────────────────────

  @override
  Future<void> sendTo(MeshPeer peer, String payload) async {
    if (!_started) return;

    final conn = _connections[peer.id];
    if (conn == null || !conn.isReady) {
      if (kDebugMode) {
        debugPrint('[BLE] sendTo impossible: ${peer.id} non connecté');
      }
      return;
    }

    try {
      final frame = _buildFrame(payload);
      await _writeFrameToDevice(peer.id, frame);
      if (kDebugMode) {
        debugPrint('[BLE] sendTo ${peer.id} → ${frame.length} octets');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] sendTo erreur ${peer.id}: $e');
      }
      await _disconnectDevice(peer.id);
    }
  }

  // ──────────────────────────────────────────────────────────────────
  // dispose()
  // ──────────────────────────────────────────────────────────────────

  @override
  void dispose() {
    _incomingController.close();
  }

  // ──────────────────────────────────────────────────────────────────
  // Scan : découverte de devices
  // ──────────────────────────────────────────────────────────────────

  void _onDeviceDiscovered(DiscoveredDevice device) {
    // Throttling anti-saturation.
    final now = DateTime.now();
    final last = _lastDeviceSeen[device.id];
    if (last != null && now.difference(last) < _deviceThrottleWindow) {
      return;
    }
    _lastDeviceSeen[device.id] = now;

    // Comptage HIVE : on ne compte PAS l'adresse MAC (device.id) ici.
    // L'identité canonique d'un pair est son `peerId` stable (sp-<hex>),
    // échangé via les frames GATT (`p`) et le relay. Le comptage unifié se
    // fait dans _onDataReceived / _processIncomingMessage, ce qui garantit
    // l'exclusion de soi et un décompte exact (N-1 pour N appareils).

    if (kDebugMode) {
      debugPrint(
        '[BLE] device découvert: ${device.name} (${device.id}) '
        'RSSI=${device.rssi}',
      );
    }

    // Connexion GATT automatique si on a de la place.
    _maybeConnectToDevice(device.id);
  }

  // ──────────────────────────────────────────────────────────────────
  // Connexion GATT
  // ──────────────────────────────────────────────────────────────────

  void _maybeConnectToDevice(String deviceId) {
    // Déjà connecté ou en cours de connexion.
    if (_connections.containsKey(deviceId) ||
        _pendingConnections.contains(deviceId)) {
      return;
    }

    // Limite de connexions simultanées atteinte.
    if (_connections.length >= _maxConnections) {
      if (kDebugMode) {
        debugPrint('[BLE] max connexions atteint ($_maxConnections), '
            'device $deviceId ignoré');
      }
      return;
    }

    _pendingConnections.add(deviceId);
    _connectToDevice(deviceId);
  }

  Future<void> _connectToDevice(String deviceId) async {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    if (kDebugMode) {
      debugPrint('[$hh:$mm:$ss] [BLE] tentative connexion GATT → $deviceId '
          '(actives: ${_connections.length}, en attente: ${_pendingConnections.length})');
    }

    final sub = _ble
        .connectToDevice(
      id: deviceId,
      servicesWithCharacteristicsToDiscover: {
        serviceUuid: [characteristicUuid],
      },
      connectionTimeout: _connectionTimeout,
    )
        .listen(
      (update) => _onConnectionUpdate(deviceId, update),
      onError: (Object e) {
        final errNow = DateTime.now();
        final ehh = errNow.hour.toString().padLeft(2, '0');
        final emm = errNow.minute.toString().padLeft(2, '0');
        final ess = errNow.second.toString().padLeft(2, '0');
        if (kDebugMode) {
          debugPrint(
              '[$ehh:$emm:$ess] [BLE] échec connexion GATT $deviceId: $e');
        }
        _onConnectionFailed(deviceId, error: e);
      },
      cancelOnError: true,
    );

    _connectSubs[deviceId] = sub;
  }

  void _onConnectionUpdate(String deviceId, ConnectionStateUpdate update) {
    switch (update.connectionState) {
      case DeviceConnectionState.connected:
        if (kDebugMode) {
          debugPrint('[BLE] connecté GATT → $deviceId');
        }
        _pendingConnections.remove(deviceId);
        _reconnectAttempts.remove(deviceId);
        _lastAdapterDisabledTime = null; // Reset au succès
        _discoverServices(deviceId);
        break;

      case DeviceConnectionState.disconnected:
        if (kDebugMode) {
          debugPrint('[BLE] déconnecté GATT → $deviceId');
        }
        // Transmet l'éventuel `failure` (ex: « Bluetooth disabled » quand
        // l'adaptateur s'éteint) pour ne pas planifier de reconnexion vaine.
        _onConnectionFailed(deviceId, error: update.failure);
        break;

      case DeviceConnectionState.connecting:
        // En cours — rien à faire.
        break;

      case DeviceConnectionState.disconnecting:
        // Déconnexion en cours — on attend la déconnexion complète.
        break;
    }
  }

  void _onConnectionFailed(String deviceId, {Object? error}) {
    _pendingConnections.remove(deviceId);
    unawaited(_connectSubs[deviceId]?.cancel());
    _connectSubs.remove(deviceId);
    _connections.remove(deviceId);

    // Détection d'adaptateur Bluetooth désactivé : soit l'état connu via
    // statusStream indique l'adaptateur indisponible, soit l'erreur provient
    // du service Bluetooth (BleAdapterDisabledException, « Bluetooth disabled
    // (code 1) », DeadObjectException lors d'un redémarrage du service…).
    if (!_adapterAvailable || isAdapterUnavailableError(error)) {
      _lastAdapterDisabledTime = DateTime.now();
      if (kDebugMode) {
        debugPrint('[BLE] adaptateur BT indisponible — reconnexion différée');
      }
      // Pas de reconnexion tant que l'adaptateur est absent : la reprise se
      // fait automatiquement au retour de `ready` (statusStream) ou via la
      // redécouverte par le scan relancé.
      _reconnectAttempts.remove(deviceId);
      _reconnectTimers[deviceId]?.cancel();
      _reconnectTimers.remove(deviceId);
      return;
    }

    _scheduleReconnect(deviceId);
  }

  // ──────────────────────────────────────────────────────────────────
  // Découverte de services GATT
  // ──────────────────────────────────────────────────────────────────

  Future<void> _discoverServices(String deviceId) async {
    try {
      // ── Négociation MTU ───────────────────────────────────────
      // Le MTU BLE par défaut est 23 octets → writeWithoutResponse
      // limité à 20 octets. On négocie 512 pour permettre les
      // payloads JSON de ~400 octets sans fragmentation.
      try {
        final mtu = await _ble.requestMtu(
          deviceId: deviceId,
          mtu: 512,
        );
        _mtuByDevice[deviceId] = mtu > 0 ? mtu : _defaultBleMtu;
        if (kDebugMode) {
          debugPrint('[BLE] MTU négocié → $mtu octets avec $deviceId');
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[BLE] échec négociation MTU $deviceId: $e');
        }
      }

      await _ble.discoverAllServices(deviceId);
      final services = await _ble.getDiscoveredServices(deviceId);

      QualifiedCharacteristic? dataChar;
      for (final service in services) {
        if (service.id == serviceUuid) {
          for (final char in service.characteristics) {
            if (char.id == characteristicUuid) {
              dataChar = QualifiedCharacteristic(
                serviceId: service.id,
                characteristicId: char.id,
                deviceId: deviceId,
              );
              break;
            }
          }
        }
      }

      if (dataChar == null) {
        if (kDebugMode) {
          debugPrint('[BLE] service StreetPhare introuvable sur $deviceId');
        }
        await _ble.clearGattCache(deviceId);
        return;
      }

      // Souscrit aux notifications pour recevoir les données.
      final notificationSub =
          _ble.subscribeToCharacteristic(dataChar).listen((data) {
        _onDataReceived(deviceId, data);
      }, onError: (Object e) {
        if (kDebugMode) {
          debugPrint('[BLE] erreur notification $deviceId: $e');
        }
        // Lien GATT rompu (service Bluetooth redémarré : DeadObjectException,
        // adaptateur coupé…) : on retire la connexion morte au lieu de la
        // garder « prête » indéfiniment. La reconnexion est tentée plus tard
        // si l'adaptateur est disponible.
        unawaited(_disconnectDevice(deviceId));
        _onConnectionFailed(deviceId, error: e);
      });

      final conn = _BleConnection(
        deviceId: deviceId,
        dataCharacteristic: dataChar,
        notificationSub: notificationSub,
      );
      _connections[deviceId] = conn;

      if (kDebugMode) {
        debugPrint('[BLE] prêt pour échange de données → $deviceId');
      }

      // Envoie immédiatement un ping de bienvenue.
      unawaited(_sendWelcomeFrame(deviceId));
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] erreur découverte services $deviceId: $e');
      }
      _onConnectionFailed(deviceId, error: e);
    }
  }

  // ──────────────────────────────────────────────────────────────────
  // Réception de données GATT
  // ──────────────────────────────────────────────────────────────────

  void _onDataReceived(String deviceId, List<int> data) {
    try {
      final raw = utf8.decode(data);
      if (kDebugMode) {
        debugPrint('[BLE] ← data reçue de $deviceId (${data.length} octets)');
      }

      // Un message plus gros que le MTU arrive en fragments : on attend la
      // dernière partie avant de traiter le frame.
      final frame = _reassemble(deviceId, raw);
      if (frame == null) {
        if (kDebugMode) {
          debugPrint('[BLE] fragment incomplet de $deviceId — en attente');
        }
        return;
      }
      _handleIncomingFrame(deviceId, frame);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] erreur décodage data $deviceId: $e');
      }
    }
  }

  /// Déballe un frame BLE complet (`{"p":"peerId","t":ts,"d":"payload"}`),
  /// compte le pair émetteur et pousse le payload applicatif dans [incoming].
  void _handleIncomingFrame(String deviceId, String raw) {
    // _buildFrame() empaquette dans {"p":"peerId","t":timestamp,"d":"payload"}.
    // On extrait 'd' pour le passer à P2PMeshService, qui attend
    // soit un objet alerte, soit un gossip, soit un panic, soit un ping.
    String payload;
    try {
      final frame = jsonDecode(raw) as Map<String, dynamic>;
      final p = frame['p'] as String?; // peerId émetteur (sp-<hex>)
      payload = frame['d'] as String? ?? raw;
      // Comptage HIVE : on ne compte QUE l'identifiant canonique `sp-<hex>`
      // (jamais l'adresse MAC `deviceId`), pour garantir une identité unique
      // par appareil et permettre l'exclusion de soi via setLocalPeerId.
      if (p != null && p.isNotEmpty && p != _peerId) {
        PeerCounterService.instance.recordPeer(
          p,
          serviceUuid: serviceUuid.toString(),
          // Connexion DIRECTE (Bluetooth) → déclarée au serveur pour le
          // comptage « Pairs / Mesh » du dashboard admin.
          transport: 'ble',
        );
      }
      // p == _peerId → c'est notre propre frame (écho/boucle) : on ignore.
    } catch (_) {
      // Frame non-JSON → on passe le raw tel quel (émetteur non identifié).
      payload = raw;
    }

    // Pousse le payload applicatif (non le frame) dans incoming.
    _incomingController.add(payload);
  }

  // ──────────────────────────────────────────────────────────────────
  // Fragmentation / réassemblage BLE
  // ──────────────────────────────────────────────────────────────────

  /// Découpe [frame] en fragments tenant dans une écriture/notification de
  /// [mtu] octets (capacité utile = min(MTU − 3, 512) octets ATT).
  ///
  /// ⚠️ La découpe se fait sur les **frontières de caractères** tout en
  /// respectant une limite en **octets** : un message Hive français contient
  /// des caractères UTF-8 sur 2–4 octets (accents, emojis). Découper en
  /// caractères sans compter les octets produisait des fragments > 512 o
  /// → `notifyCharacteristicChanged()` les refusait et les writes GATT
  /// échouaient (`WriteCharacteristicFailure`, lien coupé).
  ///
  /// Retourne `[frame]` si ça tient en un seul paquet, la liste des fragments
  /// sinon, ou une liste vide si le MTU est trop faible pour fragmenter
  /// (mieux vaut ne rien envoyer qu'émettre une exception GATT).
  List<String> _fragmentFrame(String frame, int mtu) {
    final capacity = _bleCapacity(mtu);
    if (utf8.encode(frame).length <= capacity) return <String>[frame];
    final chunkBytes = capacity - _fragmentHeaderMaxLength;
    if (chunkBytes < 8) return const <String>[];

    // 1) Découpe en morceaux ≤ chunkBytes octets, jamais au milieu d'un
    //    caractère UTF-8.
    final dataChunks = <String>[];
    final current = StringBuffer();
    var currentBytes = 0;
    for (final rune in frame.runes) {
      final charBytes = rune < 0x80
          ? 1
          : rune < 0x800
              ? 2
              : rune < 0x10000
                  ? 3
                  : 4;
      if (currentBytes + charBytes > chunkBytes) {
        dataChunks.add(current.toString());
        current.clear();
        currentBytes = 0;
      }
      current.writeCharCode(rune);
      currentBytes += charBytes;
    }
    if (current.isNotEmpty) dataChunks.add(current.toString());

    // 2) En-tête `#<id>,<index>,<total>#` (≤ 16 octets).
    final id = _newFragmentId();
    final total = dataChunks.length;
    return <String>[
      for (var i = 0; i < total; i++) '#$id,$i,$total#${dataChunks[i]}',
    ];
  }

  /// Capacité utile d'un paquet ATT pour un [mtu] donné :
  /// `MTU − 3` octets, plafonnée à 512 (limite `GATT_MAX_ATTR_LEN` de
  /// `notifyCharacteristicChanged`).
  int _bleCapacity(int mtu) {
    final capacity = (mtu <= 0 ? _defaultBleMtu : mtu) - 3;
    if (capacity < 1) return 1;
    return capacity > 512 ? 512 : capacity;
  }

  String _newFragmentId() {
    final rnd = Random();
    const hex = '0123456789abcdef';
    final buf = StringBuffer();
    for (var i = 0; i < 4; i++) {
      buf.write(hex[rnd.nextInt(16)]);
    }
    return buf.toString();
  }

  /// Réassemble les fragments `#<id>,<index>,<total>#<data>`.
  ///
  /// Retourne [raw] tel quel s'il ne s'agit pas d'un fragment, `null` tant que
  /// le message est incomplet.
  String? _reassemble(String deviceId, String raw) {
    if (!raw.startsWith('#')) return raw;
    final headerEnd = raw.indexOf('#', 1);
    if (headerEnd < 0) return null;
    final parts = raw.substring(1, headerEnd).split(',');
    if (parts.length != 3) return raw;
    final id = parts[0];
    final index = int.tryParse(parts[1]);
    final total = int.tryParse(parts[2]);
    if (id.isEmpty ||
        index == null ||
        total == null ||
        total <= 0 ||
        index < 0 ||
        index >= total) {
      return null;
    }
    final data = raw.substring(headerEnd + 1);
    final key = '$deviceId|$id';
    if (!_fragments.containsKey(key)) {
      if (_fragments.length >= 64) _fragments.clear();
      _fragments[key] = _FragmentBuffer(total: total);
    }
    final buffer = _fragments[key]!;
    if (buffer.total != total) {
      _fragments.remove(key);
      return null;
    }
    if (buffer.length + data.length > _maxReassembledLength) {
      _fragments.remove(key);
      return null;
    }
    buffer.add(index, data);
    if (!buffer.isComplete) return null;
    _fragments.remove(key);
    return buffer.assemble();
  }

  /// Écrit [frame] sur la connexion GATT sortante [deviceId], en fragmentant
  /// si nécessaire. Retourne `false` si le lien est absent/incapable.
  Future<bool> _writeFrameToDevice(String deviceId, List<int> frame) async {
    final conn = _connections[deviceId];
    if (conn == null || !conn.isReady) return false;

    final mtu = _mtuByDevice[deviceId] ?? _defaultBleMtu;
    final fragments = _fragmentFrame(utf8.decode(frame), mtu);
    if (fragments.isEmpty) {
      if (kDebugMode) {
        debugPrint('[BLE] frame ${frame.length} o > capacité BLE (MTU $mtu) '
            '→ non envoyé à $deviceId');
      }
      return false;
    }
    for (final fragment in fragments) {
      await _ble.writeCharacteristicWithoutResponse(
        conn.dataCharacteristic,
        value: utf8.encode(fragment),
      );
    }
    return true;
  }

  // ──────────────────────────────────────────────────────────────────
  // Déconnexion
  // ──────────────────────────────────────────────────────────────────

  Future<void> _disconnectDevice(String deviceId) async {
    final conn = _connections.remove(deviceId);
    if (conn != null) {
      await conn.notificationSub.cancel();
    }
    unawaited(_connectSubs[deviceId]?.cancel());
    _connectSubs.remove(deviceId);
    _pendingConnections.remove(deviceId);
    _mtuByDevice.remove(deviceId);

    // Ne pas tenter de reconnexion pour une déconnexion volontaire
    // (ex: trop de connexions). Le scan redécouvrira le device.
  }

  Future<void> _disconnectAll() async {
    final ids = _connections.keys.toList();
    for (final id in ids) {
      await _disconnectDevice(id);
    }
    _connections.clear();
    for (final sub in _connectSubs.values) {
      await sub.cancel();
    }
    _connectSubs.clear();
    _pendingConnections.clear();
  }

  // ──────────────────────────────────────────────────────────────────
  // Reconnexion automatique avec backoff exponentiel
  // ──────────────────────────────────────────────────────────────────

  void _scheduleReconnect(String deviceId) {
    if (!_started) return;

    // Adaptateur indisponible : aucune tentative tant qu'il n'est pas revenu
    // (la reprise est déclenchée par statusStream et/ou le scan relancé).
    if (!_adapterAvailable) {
      _reconnectAttempts.remove(deviceId);
      _reconnectTimers[deviceId]?.cancel();
      _reconnectTimers.remove(deviceId);
      return;
    }

    // Si l'adaptateur Bluetooth a été détecté comme désactivé,
    // on stoppe toute reconnexion pendant le cooldown.
    final lastDisabled = _lastAdapterDisabledTime;
    if (lastDisabled != null &&
        DateTime.now().difference(lastDisabled) < _adapterDisabledCooldown) {
      if (kDebugMode) {
        debugPrint('[BLE] reconnexion $deviceId suspendue '
            '(adaptateur BT désactivé, cooldown actif)');
      }
      _reconnectAttempts.remove(deviceId);
      _reconnectTimers[deviceId]?.cancel();
      _reconnectTimers.remove(deviceId);
      return;
    }

    final attempt = (_reconnectAttempts[deviceId] ?? 0) + 1;

    // Plafonnement ABSOLU : au-delà de _reconnectMaxAttempts, on
    // abandonne la reconnexion pour ce device. Le scan redécouvrira
    // le device plus tard si nécessaire. Cela évite :
    //   - L'overflow de pow(2, 125) → delayMs = 0 → boucle infinie
    //   - La saturation du thread pool RxJava → FATAL EXCEPTION
    if (attempt > _reconnectMaxAttempts) {
      if (kDebugMode) {
        debugPrint('[BLE] reconnexion $deviceId abandonnée '
            '(max $_reconnectMaxAttempts tentatives atteintes)');
      }
      _reconnectAttempts.remove(deviceId);
      _reconnectTimers[deviceId]?.cancel();
      _reconnectTimers.remove(deviceId);
      return;
    }

    _reconnectAttempts[deviceId] = attempt;

    // Backoff exponentiel : 2s, 4s, 8s, 16s, 32s, 60s, 60s, 60s, 60s, 60s.
    // Plafonné à _reconnectMaxDelay (60s) et protégé par
    // _reconnectMaxAttempts (10) contre l'overflow.
    final int exponent = (attempt - 1).clamp(0, 31); // clamp pour sécurité
    int factor;
    try {
      factor = pow(2, exponent).toInt();
    } catch (_) {
      // Défense en profondeur : si pow overflow malgré le clamp,
      // on utilise le délai max directement.
      factor = _reconnectMaxDelay.inMilliseconds;
    }
    final delayMs = (_reconnectBaseDelay * factor)
        .inMilliseconds
        .clamp(0, _reconnectMaxDelay.inMilliseconds);

    if (kDebugMode) {
      debugPrint(
        '[BLE] reconnexion $deviceId dans ${delayMs}ms (tentative $attempt)',
      );
    }

    _reconnectTimers[deviceId]?.cancel();
    _reconnectTimers[deviceId] = Timer(Duration(milliseconds: delayMs), () {
      _reconnectTimers.remove(deviceId);
      if (_started) {
        _maybeConnectToDevice(deviceId);
      }
    });
  }

  // ──────────────────────────────────────────────────────────────────
  // Ping de présence
  // ──────────────────────────────────────────────────────────────────

  void _sendPresencePing() {
    // NE PAS s'auto-enregistrer comme pair — l'exclusion locale est
    // gérée par PeerCounterService._excludeLocal().
    // Seuls les pairs DISTANTS détectés via scan/advertisement sont
    // comptabilisés dans _onDeviceDiscovered().

    if (kDebugMode) {
      final connCount = _connections.values.where((c) => c.isReady).length;
      debugPrint(
        '[BLE] ping présence — peerId=$_peerId '
        '($connCount connexion(s) active(s))',
      );
    }
  }

  /// Envoie un frame de bienvenue après connexion GATT réussie.
  Future<void> _sendWelcomeFrame(String deviceId) async {
    final welcome = _buildFrame(jsonEncode({
      'type': 'ble_welcome',
      'peerId': _peerId,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
    }));
    final conn = _connections[deviceId];
    if (conn == null || !conn.isReady) return;

    try {
      await _ble.writeCharacteristicWithoutResponse(
        conn.dataCharacteristic,
        value: welcome,
      );
    } catch (_) {
      // Silencieux — sera détecté au prochain broadcast.
    }
  }

  // ──────────────────────────────────────────────────────────────────
  // Construction de frame
  // ──────────────────────────────────────────────────────────────────

  /// Construit un frame BLE avec header peerId.
  List<int> _buildFrame(String payload) {
    final frame = jsonEncode({
      'p': _peerId, // peerId émetteur (anti-double-comptage)
      't': DateTime.now().toUtc().millisecondsSinceEpoch, // timestamp
      'd': payload, // données applicatives
    });
    return utf8.encode(frame);
  }

  // ──────────────────────────────────────────────────────────────────
  // Permissions BLE
  // ──────────────────────────────────────────────────────────────────

  Future<bool> _requestBlePermissions() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return true;
    }

    try {
      var scanGranted = await Permission.bluetoothScan.isGranted;
      if (!scanGranted) {
        final result = await Permission.bluetoothScan.request();
        scanGranted = result.isGranted;
      }

      var connectGranted = await Permission.bluetoothConnect.isGranted;
      if (!connectGranted) {
        final result = await Permission.bluetoothConnect.request();
        connectGranted = result.isGranted;
      }

      // BLUETOOTH_ADVERTISE est requis pour le mode peripheral GATT
      // (émission d'advertisements BLE). Sans cette permission,
      // startAdvertising() échoue sur Android 12+.
      var advertiseGranted = await Permission.bluetoothAdvertise.isGranted;
      if (!advertiseGranted) {
        final result = await Permission.bluetoothAdvertise.request();
        advertiseGranted = result.isGranted;
      }
      if (advertiseGranted) {
        if (kDebugMode) debugPrint('[BLE] BLUETOOTH_ADVERTISE accordé');
      }

      if (scanGranted) {
        if (kDebugMode) debugPrint('[BLE] BLUETOOTH_SCAN accordé');
        return true;
      }

      var locationGranted = await Permission.locationWhenInUse.isGranted;
      if (!locationGranted) {
        final result = await Permission.locationWhenInUse.request();
        locationGranted = result.isGranted;
      }
      if (locationGranted) {
        if (kDebugMode) debugPrint('[BLE] Location (fallback) accordée');
        return true;
      }

      if (kDebugMode) {
        debugPrint('[BLE] Aucune permission BLE/Location accordée');
      }
      return false;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] Erreur permission: $e');
      }
      return true; // Laisse le scan tenter sa chance.
    }
  }

  // ──────────────────────────────────────────────────────────────────
  // Nettoyage
  // ──────────────────────────────────────────────────────────────────

  void _cleanupThrottleCache() {
    final cutoff = DateTime.now().subtract(_deviceThrottleWindow * 2);
    _lastDeviceSeen.removeWhere((_, lastSeen) => lastSeen.isBefore(cutoff));
  }

  void _cleanupDeadConnections() {
    final dead = <String>[];
    for (final entry in _connections.entries) {
      if (!entry.value.isReady) {
        dead.add(entry.key);
      }
    }
    for (final id in dead) {
      if (kDebugMode) debugPrint('[BLE] nettoyage connexion morte: $id');
      _disconnectDevice(id);
    }
  }

  // ──────────────────────────────────────────────────────────────────
  // Helpers
  // ──────────────────────────────────────────────────────────────────

  /// Helper de test : injecte un message reçu (tests unitaires).
  void debugInjectIncoming(String payload) {
    _incomingController.add(payload);
  }

  /// Nombre de connexions GATT actives.
  int get activeConnectionCount =>
      _connections.values.where((c) => c.isReady).length;

  @override
  bool get hasActivePeers =>
      activeConnectionCount > 0 || _liveGattServerPeers.isNotEmpty;

  // ── BLE Advertising natif (MethodChannel) ─────────────────────────

  /// Démarre la publicité BLE via le canal platform Android.
  /// Non-bloquant : si le canal n'est pas disponible (iOS, desktop),
  /// l'appel est silencieusement ignoré.
  void _startNativeAdvertising() {
    try {
      _advertiserChannel.invokeMethod<void>(
          'startAdvertising', {'peerId': _peerId}).catchError((Object e) {
        if (kDebugMode) {
          debugPrint('[BLE] advertising natif non disponible: $e');
        }
      });
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] advertising natif non disponible: $e');
      }
    }
  }

  /// Arrête la publicité BLE via le canal platform Android.
  void _stopNativeAdvertising() {
    try {
      _advertiserChannel.invokeMethod<void>('stopAdvertising').catchError(
        (Object e) {
          if (kDebugMode) {
            debugPrint('[BLE] stop advertising natif erreur: $e');
          }
        },
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] stop advertising natif erreur: $e');
      }
    }
  }

  // ── GATT Server natif (MethodChannel + EventChannel) ──────────────

  Future<void> _startNativeGattServer() async {
    try {
      await _gattChannel.invokeMethod('startGattServer');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] GATT server natif non disponible: $e');
      }
    }
  }

  void _stopNativeGattServer() {
    try {
      _gattChannel.invokeMethod<void>('stopGattServer').catchError(
        (Object e) {
          if (kDebugMode) {
            debugPrint('[BLE] arrêt GATT server natif erreur: $e');
          }
        },
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[BLE] arrêt GATT server natif erreur: $e');
      }
    }
  }

  // _sendViaNativeGatt() supprimée — non utilisée. Le broadcast sortant
  // passe par notifyCharacteristicChanged() via le GATT server natif.
  // Les devices flutter_reactive_ble sont gérés dans _connections.

  static String _generateRandomPeerId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(8, (_) => rng.nextInt(256));
    return 'ble-${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  }
}

// ──────────────────────────────────────────────────────────────────
// Helper : état d'une connexion BLE individuelle
// ──────────────────────────────────────────────────────────────────

class _BleConnection {
  _BleConnection({
    required this.deviceId,
    required this.dataCharacteristic,
    required this.notificationSub,
  });

  final String deviceId;
  final QualifiedCharacteristic dataCharacteristic;
  final StreamSubscription<List<int>> notificationSub;

  bool get isReady => true;
}

/// Tampon de réassemblage d'un message BLE fragmenté.
class _FragmentBuffer {
  _FragmentBuffer({required this.total});

  /// Nombre de fragments attendus.
  final int total;

  final List<String?> _parts = <String?>[];
  int _received = 0;
  int _length = 0;

  /// Octets (caractères) déjà reçus.
  int get length => _length;

  void add(int index, String data) {
    while (_parts.length <= index) {
      _parts.add(null);
    }
    // Un fragment déjà reçu (retransmission) ne doit pas être compté deux fois.
    if (_parts[index] == null) {
      _received++;
      _length += data.length;
    } else {
      _length += data.length - (_parts[index]!.length);
    }
    _parts[index] = data;
  }

  bool get isComplete => _received == total && _parts.length >= total;

  String assemble() {
    final buf = StringBuffer();
    for (var i = 0; i < total; i++) {
      buf.write(_parts[i] ?? '');
    }
    return buf.toString();
  }
}

/// Helper JSON pour les paquets d'alerte reçus via BLE.
/// Conservé ici pour regrouper les utilitaires BLE.
String decodeBleFrame(String raw) {
  try {
    jsonDecode(raw);
    return raw;
  } catch (_) {
    return utf8.decode(base64Decode(raw));
  }
}
