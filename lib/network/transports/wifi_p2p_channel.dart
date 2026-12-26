// lib/network/transports/wifi_p2p_channel.dart
//
// Abstraction du canal plateforme « Wi-Fi Direct » (Android — WifiP2pManager).
//
// Le plugin natif est `android/app/src/main/kotlin/.../WifiDirectPlugin.kt`.
// L'abstraction [WifiP2pChannel] permet de tester le transport
// (`wifi_p2p_transport.dart`) sans device Android.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Contrat du canal natif Wi-Fi Direct.
abstract class WifiP2pChannel {
  /// `true` si l'appareil supporte le Wi-Fi Direct (feature matérielle).
  Future<bool> isSupported();

  /// Démarre (ou relance) la découverte des pairs.
  Future<void> startDiscovery();

  /// Arrête la découverte des pairs.
  Future<void> stopDiscovery();

  /// Demande la formation d'un groupe Wi-Fi Direct avec [deviceAddress].
  /// Retourne `true` si Android a accepté la négociation.
  Future<bool> connect(String deviceAddress);

  /// Ferme le groupe Wi-Fi Direct courant.
  Future<void> disconnect();

  /// Flux d'événements du plugin natif :
  ///   - `{type: 'state', supported, enabled, groupFormed, isGroupOwner,
  ///       groupOwnerAddress, localAddress, thisDeviceAddress, clientCount}`
  ///   - `{type: 'peers', peers: [{name, address, status, deviceType,
  ///       streetphare}]}` — `streetphare: true` = le pair annonce le service
  ///       DNS-SD `_streetphare._tcp` ; `deviceType` = type WPS primaire
  ///       (`10-…` = téléphone).
  ///   - `{type: 'error', code, message}`
  Stream<Map<String, dynamic>> get events;

  /// Libère les ressources.
  void dispose();
}

/// Implémentation branchée sur le plugin Android (`MethodChannel` /
/// `EventChannel`). Inoffensive sur les autres plateformes : toutes les
/// erreurs de canal sont converties en valeurs « non supporté ».
class MethodChannelWifiP2pChannel implements WifiP2pChannel {
  MethodChannelWifiP2pChannel({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _method = methodChannel ?? const MethodChannel(_kMethodName),
        _event = eventChannel ?? const EventChannel(_kEventName);

  static const String _kMethodName = 'streetphare/wifi_direct';
  static const String _kEventName = 'streetphare/wifi_direct_events';

  final MethodChannel _method;
  final EventChannel _event;
  Stream<Map<String, dynamic>>? _events;

  @override
  Future<bool> isSupported() async {
    try {
      final supported = await _method.invokeMethod<bool>('isSupported');
      return supported ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      if (kDebugMode) {
        debugPrint('[WiFiP2P] isSupported: ${e.code} ${e.message}');
      }
      return false;
    }
  }

  @override
  Future<void> startDiscovery() async {
    try {
      await _method.invokeMethod<bool>('startDiscovery');
    } on MissingPluginException {
      // Plateforme sans plugin (iOS/desktop/Web) : silencieux.
    } on PlatformException catch (e) {
      if (kDebugMode) {
        debugPrint('[WiFiP2P] startDiscovery: ${e.code} ${e.message}');
      }
    }
  }

  @override
  Future<void> stopDiscovery() async {
    try {
      await _method.invokeMethod<bool>('stopDiscovery');
    } on MissingPluginException {
      // Idem.
    } on PlatformException catch (e) {
      if (kDebugMode) {
        debugPrint('[WiFiP2P] stopDiscovery: ${e.code} ${e.message}');
      }
    }
  }

  @override
  Future<bool> connect(String deviceAddress) async {
    try {
      final ok = await _method.invokeMethod<bool>(
        'connect',
        <String, dynamic>{'deviceAddress': deviceAddress},
      );
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      if (kDebugMode) {
        debugPrint('[WiFiP2P] connect: ${e.code} ${e.message}');
      }
      return false;
    }
  }

  @override
  Future<void> disconnect() async {
    try {
      await _method.invokeMethod<bool>('disconnect');
    } on MissingPluginException {
      // Idem.
    } on PlatformException catch (e) {
      if (kDebugMode) {
        debugPrint('[WiFiP2P] disconnect: ${e.code} ${e.message}');
      }
    }
  }

  @override
  Stream<Map<String, dynamic>> get events {
    // Un seul abonnement au StreamHandler natif : `receiveBroadcastStream()`
    // crée un canal d'événements par appel → on mémorise le flux.
    return _events ??= _event
        .receiveBroadcastStream()
        .where((dynamic e) => e is Map)
        .map((dynamic e) =>
            Map<String, dynamic>.from(e as Map<dynamic, dynamic>));
  }

  @override
  void dispose() {
    _events = null;
  }
}
