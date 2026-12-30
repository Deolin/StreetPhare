// lib/network/network_config.dart
//
// Configuration réseau de StreetPhare — Version PRODUCTION HTTPS/WSS.
//
// Centralise TOUTES les URL de serveurs (principal + secours +
// relay) pour pointer exclusivement vers l'infrastructure de
// production sécurisée.
//
//   Serveur Principal : https://streetphare.ddns.net           (port 443 — Caddy)
//   Serveur Backup   : https://streetphare.ddns.net:3001      (port 3001 direct)
//   Relay WebSocket   : wss://streetphare.ddns.net/mesh       (port 443 — Caddy)
//   Admin WebSocket   : wss://streetphare.ddns.net/admin      (port 443 — Caddy)
//   Dashboard Admin   : https://streetphare.ddns.net:4000     (port 4000 — Caddy)
//
// NOTE DE SÉCURITÉ : Les fallbacks locaux (127.0.0.1 / 10.0.2.2)
// utilisent HTTP/WS car ils ne traversent jamais le réseau public.
// Ces adresses de loopback sont isolées à la machine locale et ne
// présentent pas de risque d'interception réseau.
//
// Ce fichier est consommé par :
//   * lib/main.dart            -> valeurs passées à buildNetworkBootstrap
//   * lib/network/bootstrap.dart -> déjà branché en conséquence
//   * potentiellement d'autres clients HTTP de l'app
//
// IMPORTANT : ne JAMAIS hardcoder d'URL ailleurs dans l'app.
// Toujours importer 'network_config.dart' pour rester cohérent.

import 'package:flutter/foundation.dart';

/// Configuration réseau résolue pour l'environnement courant.
class NetworkConfig {
  NetworkConfig._();

  // ---------------------------------------------------------------------------
  // Adresse No-IP de production
  // ---------------------------------------------------------------------------
  /// URL du serveur web d'administration (source unique).
  ///
  /// NOTE : les fallbacks locaux de debug utilisent HTTP (127.0.0.1) pour le
  /// développement (voir les constantes `_localFallbackHost` ci-dessous).
  /// Historiquement dans `constants/app_constants.dart` (classe `AppStrings`,
  /// supprimée : elle collisionnait avec l'ancienne classe d'i18n).
  static const String _adminServerUrl = 'https://streetphare.ddns.net';

  static final String _productionHost = _adminServerUrl
      .replaceAll('https://', '')
      .replaceAll('http://', '')
      .split(':')
      .first;

  // ---------------------------------------------------------------------------
  // Constantes de ports
  // ---------------------------------------------------------------------------
  static const int _primaryPort = 3000;
  static const int _secondaryPort = 3001;
  static const int _adminDashboardPort = 4000;

  /// Host de production (exposé pour le FailoverManager).
  static String get productionHost => _productionHost;

  /// Port principal (exposé pour le FailoverManager).
  static int get primaryPort => _primaryPort;

  /// Port secondaire (exposé pour le FailoverManager).
  static int get secondaryPort => _secondaryPort;

  // ---------------------------------------------------------------------------
  // Adresses RÉSEAU (mode PRODUCTION — HTTPS/WSS, port standard via Caddy)
  //
  // Caddy écoute sur les ports 443 (HTTPS/WSS) et 4000 et termine
  // le TLS. Node.js écoute sur 127.0.0.1:3000 en HTTP. Les URLs
  // de production n'incluent donc PAS le port 3000.
  // ---------------------------------------------------------------------------

  /// URL de base du serveur PRINCIPAL.
  ///
  /// Production : https://streetphare.ddns.net (port 443 implicite)
  static String get baseUrl => 'https://$_productionHost';

  /// URL de l'API REST.
  ///
  /// https://streetphare.ddns.net/api
  static String get apiUrl => 'https://$_productionHost/api';

  /// URL du serveur PRINCIPAL courant (compatibilité ascendante).
  ///
  /// Synonyme de [baseUrl]. Production : https://streetphare.ddns.net
  static String get primaryServer => baseUrl;

  /// URL de base du serveur OpenTripPlanner.
  ///
  /// OTP 2 expose l'API GTFS GraphQL sous `<base>/gtfs/v1`. Par défaut, on
  /// pointe vers l'instance auto-hébergée (OTP déployé derrière le même
  /// domaine). Surcharge possible via :
  ///   flutter run --dart-define=STREETPHARE_OTP_URL=https://otp.example.org/otp
  ///
  /// Un suffixe d'ancienne API REST (`/routers/default`) est toléré et retiré
  /// automatiquement (l'API REST OTP a été supprimée en 2025).
  ///
  /// Une valeur vide désactive OTP : le profil TC retombe alors sur un
  /// tracé piéton de rabattement (marche).
  static String get otpBaseUrl {
    const envOverride = String.fromEnvironment('STREETPHARE_OTP_URL');
    final raw =
        envOverride.isNotEmpty ? envOverride : 'https://$_productionHost/otp';
    // Normalise : retire un éventuel suffixe « /routers/<id> » (ancienne URL
    // REST) et les « / » finaux.
    var base = raw.replaceFirst(RegExp(r'/routers/[^/]+/?$'), '');
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return base;
  }

  /// URL de l'API GTFS GraphQL d'OpenTripPlanner 2 (`POST` JSON).
  ///
  /// ⚠️ L'ancienne API REST `/otp/routers/default/plan` a été supprimée
  /// d'OTP en 2025 : le seul endpoint de calcul TC est `/otp/gtfs/v1`.
  static String get otpGraphQlUrl => '$otpBaseUrl/gtfs/v1';

  /// URL du serveur SECONDAIRE (secours).
  ///
  /// https://streetphare.ddns.net:3001
  /// Note : le port 3001 est conservé car le Backup n'est pas
  ///        derrière Caddy pour le moment (accès direct en HTTP entre
  ///        Primary et Backup sur localhost).
  static String get initialSecondaryServer {
    return 'https://$_productionHost:$_secondaryPort';
  }

  /// URL du relay WebSocket (utilisé par `RelayMeshTransport`).
  ///
  /// wss://streetphare.ddns.net/mesh (port 443 implicite)
  static String get relayUrl {
    return 'wss://$_productionHost/mesh';
  }

  /// URL du WebSocket mesh (synonyme de [relayUrl]).
  static String get meshWebSocketUrl => relayUrl;

  /// URL WebSocket du relais d'administration serveur.
  ///
  /// wss://streetphare.ddns.net/admin (port 443 implicite)
  static String get primaryUrl {
    return 'wss://$_productionHost/admin';
  }

  /// URL WebSocket admin (synonyme de [primaryUrl]).
  static String get adminWebSocketUrl => primaryUrl;

  /// URL de l'API panic collective.
  ///
  /// https://streetphare.ddns.net/api/panic/collective
  static String get collectivePanicUrl => '$baseUrl/api/panic/collective';

  /// URL du dashboard d'administration (port 4000, Caddy).
  ///
  /// https://streetphare.ddns.net:4000
  static String get adminDashboardUrl =>
      'https://$_productionHost:$_adminDashboardPort';

  /// URL de l'API kick-status (dashboard admin, port 4000).
  ///
  /// https://streetphare.ddns.net:4000/api/kick-status
  static String get kickStatusBaseUrl =>
      'https://$_productionHost:$_adminDashboardPort';

  /// URL de soumission des rapports de bug.
  ///
  /// https://streetphare.ddns.net/api/bug-report
  static String get bugReportUrl => '$baseUrl/api/bug-report';

  // ---------------------------------------------------------------------------
  // Fallback local (NAT Hairpinning / Loopback)
  // ---------------------------------------------------------------------------
  //
  // Contexte : De nombreuses box internet bloquent le NAT Hairpinning,
  // empêchant l'application (exécutée sur le même PC que le serveur)
  // de résoudre `streetphare.ddns.net` → IP publique → rebouclage local.
  //
  // Stratégie de fallback local :
  //   - Priorité 1 : Variable d'environnement STREETPHARE_LOCAL_HOST
  //     (permet de pointer vers l'IP LAN du PC hôte, ex: 192.168.1.42)
  //   - Priorité 2 : 127.0.0.1 (compatible avec `adb reverse` sur
  //     device physique ET émulateur)
  //
  // Utilisation avec adb reverse (recommandé pour le débogage) :
  //   adb reverse tcp:3000 tcp:3000
  //   adb reverse tcp:3001 tcp:3001
  //   adb reverse tcp:4000 tcp:4000
  //
  // NOTE DE SÉCURITÉ : Les adresses de loopback (127.0.0.1)
  // utilisent HTTP/WS car le trafic ne quitte JAMAIS la machine locale.
  // Aucun risque d'interception réseau sur ces adresses. Le certificat
  // TLS n'est pas nécessaire pour les communications intra-machine.

  /// Adresse locale de fallback (dépend de la plateforme et de la config).
  ///
  /// Priorités :
  ///   1. Flag compile-time `--dart-define=STREETPHARE_LOCAL_HOST=192.168.x.x`
  ///   2. `127.0.0.1` — fonctionne avec `adb reverse` sur tout Android
  ///
  /// Usage recommandé pour debug device physique :
  ///   flutter run --dart-define=STREETPHARE_LOCAL_HOST=192.168.1.42
  static String get _localFallbackHost {
    // Priorité 1 : flag compile-time (override via --dart-define).
    // Utilise String.fromEnvironment (compile-time) compatible web + natif.
    const envOverride = String.fromEnvironment('STREETPHARE_LOCAL_HOST');
    if (envOverride.isNotEmpty) {
      if (kDebugMode) {
        debugPrint(
            '[NetworkConfig] Fallback local overridé via --dart-define → $envOverride');
      }
      return envOverride;
    }
    // Priorité 2 : 127.0.0.1 fonctionne avec `adb reverse`
    // (device physique ET émulateur, une fois les ports redirigés).
    return '127.0.0.1';
  }

  /// URL locale du serveur PRINCIPAL (fallback loopback — DEBUG UNIQUEMENT).
  ///
  /// http://127.0.0.1:3000 ou http://10.0.2.2:3000 sur Android.
  ///
  /// Cette URL n'utilise PAS HTTPS car le trafic reste confiné à
  /// la machine locale (loopback). Le port 3000 est conservé car
  /// le client se connecte directement à Node.js sans Caddy en debug.
  static String get localhostPrimaryServer {
    return 'http://$_localFallbackHost:$_primaryPort';
  }

  /// URL locale du serveur SECONDAIRE (fallback loopback — DEBUG UNIQUEMENT).
  ///
  /// http://127.0.0.1:3001 ou http://10.0.2.2:3001 sur Android
  static String get localhostSecondaryServer {
    return 'http://$_localFallbackHost:$_secondaryPort';
  }

  /// URL locale du relay WebSocket (fallback loopback — DEBUG UNIQUEMENT).
  ///
  /// ws://127.0.0.1:3000/mesh ou ws://10.0.2.2:3000/mesh
  static String get localhostRelayUrl {
    return 'ws://$_localFallbackHost:$_primaryPort/mesh';
  }

  /// URL locale WebSocket d'administration (fallback loopback — DEBUG UNIQUEMENT).
  ///
  /// ws://127.0.0.1:3000/admin ou ws://10.0.2.2:3000/admin
  static String get localhostPrimaryUrl {
    return 'ws://$_localFallbackHost:$_primaryPort/admin';
  }

  /// Renvoie un résumé lisible de la configuration (à n'utiliser
  /// QUE dans des `debugPrint`). Ne jamais logger les secrets.
  static String describe() {
    return 'NetworkConfig{'
        'host=$_productionHost '
        'primary=$primaryServer '
        'secondary=$initialSecondaryServer '
        'relay=$relayUrl '
        'localhost_primary=$localhostPrimaryServer '
        'localhost_secondary=$localhostSecondaryServer'
        '}';
  }
}
