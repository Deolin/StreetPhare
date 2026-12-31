// lib/features/settings/data/app_preferences_store.dart
//
// Store persistant des préférences applicatives générales.
//
// Couvre :
//   - Mode Économe (battery saver) : réduit la fréquence GPS/BLE
//   - Filtre de notifications en arrière-plan
//   - Événement actif sélectionné (index parmi les 3 max)
//   - Type de destination pour la Route Safe
//   - Mode Malvoyant (grand texte + interface adaptée)
//   - Filtre messagerie Hive P2P
//   - Cache cartes (durée max en jours)

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/i18n/app_locale.dart';
import '../../../l10n/app_localizations.dart';

// ============================================================================
// Énumérations des préférences
// ============================================================================

/// Filtre de notifications reçues en arrière-plan.
enum NotificationFilter {
  /// Toutes les alertes du réseau.
  all,

  /// Uniquement les dangers confirmés (≥3 votes) à moins de 100 m.
  nearbyDangersOnly,

  /// Uniquement les changements de points d'événement imminents (<3 min).
  eventChangesOnly,
}

extension NotificationFilterExt on NotificationFilter {
  String get label {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    switch (this) {
      case NotificationFilter.all:
        return s.notificationFilterAllLabel;
      case NotificationFilter.nearbyDangersOnly:
        return s.notificationFilterNearbyLabel;
      case NotificationFilter.eventChangesOnly:
        return s.notificationFilterEventsLabel;
    }
  }

  String get description {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    switch (this) {
      case NotificationFilter.all:
        return s.notificationFilterAllDescription;
      case NotificationFilter.nearbyDangersOnly:
        return s.notificationFilterNearbyDescription;
      case NotificationFilter.eventChangesOnly:
        return s.notificationFilterEventsDescription;
    }
  }
}

/// Type de destination pour l'algorithme "Route Safe".
enum RouteDestinationType {
  eventPoint,

  /// [PRIORITAIRE] Zone Safe OU Centre de soins le plus proche.
  safeZoneOrCareCenter,
  careCenter,
  exitPoint,
  userPoint,
}

extension RouteDestinationTypeExt on RouteDestinationType {
  String get label {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    switch (this) {
      case RouteDestinationType.eventPoint:
        return s.routeDestEventPointLabel;
      case RouteDestinationType.safeZoneOrCareCenter:
        return s.routeDestSafeZoneLabel;
      case RouteDestinationType.careCenter:
        return s.routeDestCareCenterLabel;
      case RouteDestinationType.exitPoint:
        return s.routeDestExitPointLabel;
      case RouteDestinationType.userPoint:
        return s.routeDestUserPointLabel;
    }
  }

  String get description {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    switch (this) {
      case RouteDestinationType.eventPoint:
        return s.routeDestEventPointDescription;
      case RouteDestinationType.safeZoneOrCareCenter:
        return s.routeDestSafeZoneDescription;
      case RouteDestinationType.careCenter:
        return s.routeDestCareCenterDescription;
      case RouteDestinationType.exitPoint:
        return s.routeDestExitPointDescription;
      case RouteDestinationType.userPoint:
        return s.routeDestUserPointDescription;
    }
  }
}

/// Filtre des messages Hive P2P reçus.
enum MessageFilter {
  /// Tous les messages diffusés.
  all,

  /// Uniquement les messages émis depuis moins de 300 m.
  nearbyOnly,

  /// Uniquement les messages des administrateurs d'événement.
  adminOnly,

  /// Uniquement les messages d'alerte (type ALERT).
  alertOnly,
}

extension MessageFilterExt on MessageFilter {
  String get label {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    switch (this) {
      case MessageFilter.all:
        return s.messageFilterAllLabel;
      case MessageFilter.nearbyOnly:
        return s.messageFilterNearbyLabel;
      case MessageFilter.adminOnly:
        return s.messageFilterAdminLabel;
      case MessageFilter.alertOnly:
        return s.messageFilterAlertLabel;
    }
  }

  String get description {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    switch (this) {
      case MessageFilter.all:
        return s.messageFilterAllDescription;
      case MessageFilter.nearbyOnly:
        return s.messageFilterNearbyDescription;
      case MessageFilter.adminOnly:
        return s.messageFilterAdminDescription;
      case MessageFilter.alertOnly:
        return s.messageFilterAlertDescription;
    }
  }
}

// ============================================================================
// Modèle de snapshot des préférences
// ============================================================================

class AppPreferences {
  factory AppPreferences.fromJson(Map<String, dynamic> json) {
    final rawChannels = json['androidChannels'];
    final Map<String, bool> channels = rawChannels is Map
        ? Map<String, bool>.from(rawChannels
            .map((k, v) => MapEntry(k.toString(), v as bool? ?? true)))
        : const {};
    // Migration (v2) : avant l'option « mode par défaut » des paramètres,
    // `defaultTransportMode` ne servait qu'à pré-remplir la popup (dernier
    // mode choisi). On le conserve donc comme `lastTransportMode` et on
    // repart sur « demander à chaque fois » (defaultTransportMode = null).
    final v2Settings = json['transportDefaultV2'] == true;
    final rawDefault = json['defaultTransportMode'] as String?;
    final rawLast = json['lastTransportMode'] as String?;
    return AppPreferences(
      batterySaverEnabled: (json['batterySaver'] as bool?) ?? false,
      notificationFilter: NotificationFilter.values.firstWhere(
        (e) => e.name == json['notifFilter'],
        orElse: () => NotificationFilter.nearbyDangersOnly,
      ),
      routeDestinationType: RouteDestinationType.values.firstWhere(
        (e) => e.name == json['routeDest'],
        orElse: () => RouteDestinationType.eventPoint,
      ),
      activeEventIndex: (json['activeEvent'] as int?) ?? 0,
      userPointLatitude: (json['userLat'] as num?)?.toDouble(),
      userPointLongitude: (json['userLng'] as num?)?.toDouble(),
      androidChannelSettings: channels,
      lowVisionMode: (json['lowVisionMode'] as bool?) ?? false,
      textScaleFactor: (json['textScaleFactor'] as num?)?.toDouble() ?? 1.0,
      messageFilter: MessageFilter.values.firstWhere(
        (e) => e.name == json['messageFilter'],
        orElse: () => MessageFilter.all,
      ),
      mapCacheMaxAgeDays: (json['mapCacheMaxAgeDays'] as int?) ?? 7,
      defaultTransportMode: v2Settings ? rawDefault : null,
      lastTransportMode: rawLast ?? rawDefault,
      transitAlightSoundEnabled: (json['transitAlightSound'] as bool?) ?? true,
      soundEffectsEnabled: (json['soundEffects'] as bool?) ?? true,
      receiveValidationRequests:
          (json['receiveValidationRequests'] as bool?) ?? true,
    );
  }
  const AppPreferences({
    this.batterySaverEnabled = false,
    this.notificationFilter = NotificationFilter.nearbyDangersOnly,
    this.routeDestinationType = RouteDestinationType.eventPoint,
    this.activeEventIndex = 0,
    this.userPointLatitude,
    this.userPointLongitude,
    this.lowVisionMode = false,
    this.textScaleFactor = 1.0,
    this.messageFilter = MessageFilter.all,
    this.mapCacheMaxAgeDays = 7,
    this.androidChannelSettings = const {},
    this.defaultTransportMode,
    this.lastTransportMode,
    this.transitAlightSoundEnabled = true,
    this.receiveValidationRequests = true,
    this.soundEffectsEnabled = true,
  });

  final bool batterySaverEnabled;
  final NotificationFilter notificationFilter;
  final RouteDestinationType routeDestinationType;
  final int activeEventIndex;
  final double? userPointLatitude;
  final double? userPointLongitude;

  /// Mode Malvoyant : grand texte, interface adaptée, signalement 2 colonnes.
  final bool lowVisionMode;

  /// Facteur d'échelle du texte (1.0 = normal, 2.0 = max).
  /// Persiste indépendamment du mode malvoyant pour une
  /// accessibilité fine.
  final double textScaleFactor;

  /// Filtre des messages Hive P2P.
  final MessageFilter messageFilter;

  /// Durée de rétention du cache des tuiles (en jours). Défaut : 7 jours.
  final int mapCacheMaxAgeDays;

  /// [4] Canaux de notifications Android — état activé/désactivé par canal.
  /// Clés : 'alerts', 'events', 'panic', 'messages'
  final Map<String, bool> androidChannelSettings;

  /// Mode de transport par défaut (Réglages → Carte & itinéraires).
  ///
  /// Valeurs : `'pedestrian'`, `'car'`, `'transit'`. `null` = « demander à
  /// chaque fois » (popup de choix à chaque calcul d'itinéraire). Quand un
  /// mode est défini, la navigation démarre directement avec ce mode, sans
  /// popup — pratique pour enchaîner plusieurs trajets.
  final String? defaultTransportMode;

  /// Dernier mode de transport utilisé (pré-remplit la popup de choix quand
  /// aucun mode par défaut n'est défini).
  final String? lastTransportMode;

  /// Audio paramétrable : émet un son (système) en plus de la vibration
  /// lors des alertes de descente en navigation transports en commun
  /// (avant-dernier arrêt, arrivée −20 s / −5 s). Activé par défaut.
  final bool transitAlightSoundEnabled;

  /// Sons de l'application (effets sonores générés depuis
  /// `assets/audio/sourceaudio.js`) : démarrage de la carte, nouvelle alerte,
  /// nouveau message, alerte panic collective. Activés par défaut ; les
  /// notifications système et les vibrations ne sont pas concernées.
  final bool soundEffectsEnabled;

  /// Participation active aux demandes de confirmation de signalements.
  ///
  /// `true` (défaut) : l'utilisateur peut être sollicité (carte centrée +
  /// question Oui/Non) quand un signalement proche doit être confirmé
  /// (`proximityEntry`, `staleNoVote5Min`, `contradictoryReport`) ou quand le
  /// serveur diffuse `validation_requested`.
  /// `false` : aucune sollicitation (ni feuille de confirmation, ni
  /// notification de demande) — l'utilisateur reste un simple récepteur des
  /// signalements, sans participation active.
  final bool receiveValidationRequests;

  /// Retourne si un canal Android est activé (actif par défaut).
  bool isAndroidChannelEnabled(String channelId) =>
      androidChannelSettings[channelId] ?? true;

  AppPreferences copyWith({
    bool? batterySaverEnabled,
    NotificationFilter? notificationFilter,
    RouteDestinationType? routeDestinationType,
    int? activeEventIndex,
    double? userPointLatitude,
    double? userPointLongitude,
    // Efface le point utilisateur mémorisé (effacement d'urgence PANIC) :
    // sans ce drapeau, `copyWith` ne peut pas remettre les coordonnées à null.
    bool clearUserPoint = false,
    bool? lowVisionMode,
    double? textScaleFactor,
    MessageFilter? messageFilter,
    int? mapCacheMaxAgeDays,
    Map<String, bool>? androidChannelSettings,
    String? defaultTransportMode,
    bool clearDefaultTransportMode = false,
    String? lastTransportMode,
    bool? transitAlightSoundEnabled,
    bool? receiveValidationRequests,
    bool? soundEffectsEnabled,
  }) {
    return AppPreferences(
      batterySaverEnabled: batterySaverEnabled ?? this.batterySaverEnabled,
      notificationFilter: notificationFilter ?? this.notificationFilter,
      routeDestinationType: routeDestinationType ?? this.routeDestinationType,
      activeEventIndex: activeEventIndex ?? this.activeEventIndex,
      userPointLatitude:
          clearUserPoint ? null : (userPointLatitude ?? this.userPointLatitude),
      userPointLongitude: clearUserPoint
          ? null
          : (userPointLongitude ?? this.userPointLongitude),
      lowVisionMode: lowVisionMode ?? this.lowVisionMode,
      textScaleFactor: textScaleFactor ?? this.textScaleFactor,
      messageFilter: messageFilter ?? this.messageFilter,
      mapCacheMaxAgeDays: mapCacheMaxAgeDays ?? this.mapCacheMaxAgeDays,
      androidChannelSettings:
          androidChannelSettings ?? this.androidChannelSettings,
      defaultTransportMode: clearDefaultTransportMode
          ? null
          : (defaultTransportMode ?? this.defaultTransportMode),
      lastTransportMode: lastTransportMode ?? this.lastTransportMode,
      transitAlightSoundEnabled:
          transitAlightSoundEnabled ?? this.transitAlightSoundEnabled,
      receiveValidationRequests:
          receiveValidationRequests ?? this.receiveValidationRequests,
      soundEffectsEnabled: soundEffectsEnabled ?? this.soundEffectsEnabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'batterySaver': batterySaverEnabled,
        'notifFilter': notificationFilter.name,
        'routeDest': routeDestinationType.name,
        'activeEvent': activeEventIndex,
        'userLat': userPointLatitude,
        'userLng': userPointLongitude,
        'lowVisionMode': lowVisionMode,
        'textScaleFactor': textScaleFactor,
        'messageFilter': messageFilter.name,
        'mapCacheMaxAgeDays': mapCacheMaxAgeDays,
        'androidChannels': androidChannelSettings,
        'defaultTransportMode': defaultTransportMode,
        'lastTransportMode': lastTransportMode,
        'transportDefaultV2': true,
        'transitAlightSound': transitAlightSoundEnabled,
        'receiveValidationRequests': receiveValidationRequests,
        'soundEffects': soundEffectsEnabled,
      };
}

// ============================================================================
// Store singleton
// ============================================================================

/// Store singleton des préférences applicatives générales.
/// Écoutable via `ValueListenableBuilder<AppPreferences>`.
class AppPreferencesStore extends ValueNotifier<AppPreferences> {
  AppPreferencesStore._() : super(const AppPreferences());
  static final AppPreferencesStore instance = AppPreferencesStore._();

  static const String _prefsKey = 'streetphare_app_preferences_v2';
  SharedPreferences? _prefs;

  /// Charge depuis SharedPreferences. À appeler au démarrage.
  Future<void> load() async {
    _prefs ??= await SharedPreferences.getInstance();
    final raw = _prefs!.getString(_prefsKey);
    if (raw == null) {
      value = const AppPreferences();
      return;
    }
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      value = AppPreferences.fromJson(json);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AppPreferencesStore] erreur parsing: $e');
      }
      value = const AppPreferences();
    }
  }

  /// Met à jour les préférences et persiste.
  Future<void> update(AppPreferences prefs) async {
    value = prefs;
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setString(_prefsKey, jsonEncode(prefs.toJson()));
  }

  Future<void> setBatterySaver(bool enabled) =>
      update(value.copyWith(batterySaverEnabled: enabled));

  Future<void> setNotificationFilter(NotificationFilter filter) =>
      update(value.copyWith(notificationFilter: filter));

  Future<void> setRouteDestination(RouteDestinationType type) =>
      update(value.copyWith(routeDestinationType: type));

  Future<void> setActiveEventIndex(int index) =>
      update(value.copyWith(activeEventIndex: index.clamp(0, 2)));

  Future<void> setUserPoint(double lat, double lng) => update(
        value.copyWith(
          routeDestinationType: RouteDestinationType.userPoint,
          userPointLatitude: lat,
          userPointLongitude: lng,
        ),
      );

  /// Efface le point utilisateur mémorisé (latitude/longitude persistées).
  ///
  /// Utilisé par l'effacement d'urgence (PANIC) : le dernier lieu choisi par
  /// l'utilisateur ne doit pas rester sur l'appareil.
  Future<void> clearUserPoint() => update(value.copyWith(clearUserPoint: true));

  /// Active/désactive le Mode Malvoyant.
  Future<void> setLowVisionMode(bool enabled) =>
      update(value.copyWith(lowVisionMode: enabled));

  /// Règle le facteur d'échelle du texte (1.0 → 2.0).
  Future<void> setTextScaleFactor(double factor) =>
      update(value.copyWith(textScaleFactor: factor.clamp(1.0, 2.0)));

  /// Modifie le filtre messagerie Hive P2P.
  Future<void> setMessageFilter(MessageFilter filter) =>
      update(value.copyWith(messageFilter: filter));

  /// Modifie la durée de cache des tuiles (en jours).
  /// Minimum verrouillé à 7 jours pour garantir la disponibilité hors-ligne.
  Future<void> setMapCacheMaxAgeDays(int days) =>
      update(value.copyWith(mapCacheMaxAgeDays: days.clamp(7, 30)));

  /// [4] Active/désactive un canal de notifications Android système.
  Future<void> setAndroidChannelEnabled(String channelId, bool enabled) {
    final updated = Map<String, bool>.from(value.androidChannelSettings)
      ..[channelId] = enabled;
    return update(value.copyWith(androidChannelSettings: updated));
  }

  /// Définit le mode de transport par défaut (Réglages → Carte &
  /// itinéraires). `null` = « demander à chaque fois » (popup).
  Future<void> setDefaultTransportMode(String? mode) => update(
        value.copyWith(
          defaultTransportMode: mode,
          clearDefaultTransportMode: mode == null,
        ),
      );

  /// Mémorise le dernier mode choisi dans la popup (pré-remplissage).
  Future<void> setLastTransportMode(String mode) =>
      update(value.copyWith(lastTransportMode: mode));

  /// Active/désactive le son des alertes de descente en navigation TC
  /// (la vibration et le message visuel restent toujours actifs).
  Future<void> setTransitAlightSound(bool enabled) =>
      update(value.copyWith(transitAlightSoundEnabled: enabled));

  /// Active/désactive les sons de l'application (démarrage de la carte,
  /// nouvelle alerte, nouveau message, alerte panic collective).
  Future<void> setSoundEffectsEnabled(bool enabled) =>
      update(value.copyWith(soundEffectsEnabled: enabled));

  /// Active/désactive la participation active aux demandes de confirmation de
  /// signalements (feuille de validation + notification de demande).
  Future<void> setReceiveValidationRequests(bool enabled) =>
      update(value.copyWith(receiveValidationRequests: enabled));
}
