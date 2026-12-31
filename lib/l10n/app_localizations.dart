import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:intl/intl.dart' as intl;

import 'app_localizations_de.dart';
import 'app_localizations_en.dart';
import 'app_localizations_fr.dart';
import 'app_localizations_nl.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
      : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
    delegate,
    ...GlobalMaterialLocalizations.delegates,
  ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('de'),
    Locale('en'),
    Locale('fr'),
    Locale('nl')
  ];

  /// No description provided for @appTitle.
  ///
  /// In fr, this message translates to:
  /// **'StreetPhare'**
  String get appTitle;

  /// No description provided for @settingsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Paramètres'**
  String get settingsTitle;

  /// No description provided for @mapTitle.
  ///
  /// In fr, this message translates to:
  /// **'Carte'**
  String get mapTitle;

  /// No description provided for @eventsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Événements'**
  String get eventsTitle;

  /// No description provided for @messagingTitle.
  ///
  /// In fr, this message translates to:
  /// **'Messagerie'**
  String get messagingTitle;

  /// No description provided for @startScreenWelcome.
  ///
  /// In fr, this message translates to:
  /// **'Bienvenue sur StreetPhare'**
  String get startScreenWelcome;

  /// No description provided for @startScreenSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Cartographie citoyenne collaborative et décentralisée'**
  String get startScreenSubtitle;

  /// No description provided for @startScreenSelectLanguage.
  ///
  /// In fr, this message translates to:
  /// **'Choisissez votre langue'**
  String get startScreenSelectLanguage;

  /// No description provided for @startScreenButton.
  ///
  /// In fr, this message translates to:
  /// **'Commencer'**
  String get startScreenButton;

  /// No description provided for @languageLabel.
  ///
  /// In fr, this message translates to:
  /// **'Français'**
  String get languageLabel;

  /// No description provided for @languageSectionTitle.
  ///
  /// In fr, this message translates to:
  /// **'Choix de la langue'**
  String get languageSectionTitle;

  /// No description provided for @languageSectionDescription.
  ///
  /// In fr, this message translates to:
  /// **'Modifiez la langue de l\'application en temps réel.'**
  String get languageSectionDescription;

  /// No description provided for @themeSectionTitle.
  ///
  /// In fr, this message translates to:
  /// **'Thème de l\'application'**
  String get themeSectionTitle;

  /// No description provided for @themeDescription.
  ///
  /// In fr, this message translates to:
  /// **'Le mode sombre est optimisé pour les écrans OLED et reste discret la nuit.'**
  String get themeDescription;

  /// No description provided for @themeSystem.
  ///
  /// In fr, this message translates to:
  /// **'Système'**
  String get themeSystem;

  /// No description provided for @themeSystemSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Suit le réglage du système'**
  String get themeSystemSubtitle;

  /// No description provided for @themeLight.
  ///
  /// In fr, this message translates to:
  /// **'Clair'**
  String get themeLight;

  /// No description provided for @themeLightSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Fond clair, lecture diurne'**
  String get themeLightSubtitle;

  /// No description provided for @themeDark.
  ///
  /// In fr, this message translates to:
  /// **'Sombre'**
  String get themeDark;

  /// No description provided for @themeDarkSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Vrai noir OLED, économie de batterie'**
  String get themeDarkSubtitle;

  /// No description provided for @batterySaverTitle.
  ///
  /// In fr, this message translates to:
  /// **'Mode Économe'**
  String get batterySaverTitle;

  /// No description provided for @batterySaverDescription.
  ///
  /// In fr, this message translates to:
  /// **'Réduit la fréquence des scans GPS/BLE et prolonge l\'autonomie.'**
  String get batterySaverDescription;

  /// No description provided for @batterySaverSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Réduit la fréquence GPS et BLE pour économiser la batterie'**
  String get batterySaverSubtitle;

  /// No description provided for @batterySaverEnabledLabel.
  ///
  /// In fr, this message translates to:
  /// **'Mode Économe activé'**
  String get batterySaverEnabledLabel;

  /// No description provided for @batterySaverDisabledLabel.
  ///
  /// In fr, this message translates to:
  /// **'Mode Économe désactivé'**
  String get batterySaverDisabledLabel;

  /// No description provided for @batterySaverStatusEnabled.
  ///
  /// In fr, this message translates to:
  /// **'Scans réduits, carte suspendue'**
  String get batterySaverStatusEnabled;

  /// No description provided for @batterySaverStatusDisabled.
  ///
  /// In fr, this message translates to:
  /// **'Fonctionnement normal'**
  String get batterySaverStatusDisabled;

  /// No description provided for @backgroundAlertsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Alertes en arrière-plan'**
  String get backgroundAlertsTitle;

  /// No description provided for @notificationFilterTitle.
  ///
  /// In fr, this message translates to:
  /// **'Filtre de notifications'**
  String get notificationFilterTitle;

  /// No description provided for @notificationFilterAllLabel.
  ///
  /// In fr, this message translates to:
  /// **'Toutes les alertes'**
  String get notificationFilterAllLabel;

  /// No description provided for @notificationFilterAllDescription.
  ///
  /// In fr, this message translates to:
  /// **'Notifie chaque micro-événement du réseau'**
  String get notificationFilterAllDescription;

  /// No description provided for @notificationFilterNearbyLabel.
  ///
  /// In fr, this message translates to:
  /// **'Dangers proches confirmés uniquement'**
  String get notificationFilterNearbyLabel;

  /// No description provided for @notificationFilterNearbyDescription.
  ///
  /// In fr, this message translates to:
  /// **'Filtre : danger ≥3 votes détecté à moins de 100 m'**
  String get notificationFilterNearbyDescription;

  /// No description provided for @notificationFilterEventsLabel.
  ///
  /// In fr, this message translates to:
  /// **'Changements de points imminents'**
  String get notificationFilterEventsLabel;

  /// No description provided for @notificationFilterEventsDescription.
  ///
  /// In fr, this message translates to:
  /// **'Notifie si le prochain point est révélé dans <3 min'**
  String get notificationFilterEventsDescription;

  /// No description provided for @lowVisionTitle.
  ///
  /// In fr, this message translates to:
  /// **'Mode Malvoyant'**
  String get lowVisionTitle;

  /// No description provided for @lowVisionSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Grand texte et interface adaptée pour une meilleure lisibilité'**
  String get lowVisionSubtitle;

  /// No description provided for @lowVisionDescription.
  ///
  /// In fr, this message translates to:
  /// **'Active de très grands caractères, supprime le titre StreetPhare sur la carte et réorganise le menu de signalement en 2 colonnes (grands boutons tactiles). Activé automatiquement si TalkBack/VoiceOver est détecté.'**
  String get lowVisionDescription;

  /// No description provided for @lowVisionEnabled.
  ///
  /// In fr, this message translates to:
  /// **'Mode Malvoyant activé'**
  String get lowVisionEnabled;

  /// No description provided for @lowVisionDisabled.
  ///
  /// In fr, this message translates to:
  /// **'Mode Malvoyant désactivé'**
  String get lowVisionDisabled;

  /// No description provided for @lowVisionStatusEnabled.
  ///
  /// In fr, this message translates to:
  /// **'Grands caractères, 2 colonnes signalement'**
  String get lowVisionStatusEnabled;

  /// No description provided for @lowVisionStatusDisabled.
  ///
  /// In fr, this message translates to:
  /// **'Interface standard'**
  String get lowVisionStatusDisabled;

  /// No description provided for @messageFilterTitle.
  ///
  /// In fr, this message translates to:
  /// **'Filtre des messages'**
  String get messageFilterTitle;

  /// No description provided for @messageFilterDescription.
  ///
  /// In fr, this message translates to:
  /// **'Filtrez les messages reçus sur le réseau décentralisé.'**
  String get messageFilterDescription;

  /// No description provided for @messageFilterAllLabel.
  ///
  /// In fr, this message translates to:
  /// **'Tous les messages'**
  String get messageFilterAllLabel;

  /// No description provided for @messageFilterAllDescription.
  ///
  /// In fr, this message translates to:
  /// **'Reçoit tous les messages'**
  String get messageFilterAllDescription;

  /// No description provided for @messageFilterNearbyLabel.
  ///
  /// In fr, this message translates to:
  /// **'Messages proches uniquement'**
  String get messageFilterNearbyLabel;

  /// No description provided for @messageFilterNearbyDescription.
  ///
  /// In fr, this message translates to:
  /// **'Messages émis dans un rayon de 300 m'**
  String get messageFilterNearbyDescription;

  /// No description provided for @messageFilterAdminLabel.
  ///
  /// In fr, this message translates to:
  /// **'Administrateurs de l\'événement'**
  String get messageFilterAdminLabel;

  /// No description provided for @messageFilterAdminDescription.
  ///
  /// In fr, this message translates to:
  /// **'Messages signés par un administrateur de l\'événement'**
  String get messageFilterAdminDescription;

  /// No description provided for @messageFilterAlertLabel.
  ///
  /// In fr, this message translates to:
  /// **'Messages d\'alerte uniquement'**
  String get messageFilterAlertLabel;

  /// No description provided for @messageFilterAlertDescription.
  ///
  /// In fr, this message translates to:
  /// **'Uniquement les alertes critiques (type ALERT)'**
  String get messageFilterAlertDescription;

  /// No description provided for @avoidanceFiltersTitle.
  ///
  /// In fr, this message translates to:
  /// **'Filtres d\'évitement (Route Safe)'**
  String get avoidanceFiltersTitle;

  /// No description provided for @avoidanceFiltersDescription.
  ///
  /// In fr, this message translates to:
  /// **'Cochez les types de dangers à éviter absolument. Le moteur de routage contournera ces zones.'**
  String get avoidanceFiltersDescription;

  /// No description provided for @avoidBarragesTitle.
  ///
  /// In fr, this message translates to:
  /// **'Éviter les barrages'**
  String get avoidBarragesTitle;

  /// No description provided for @avoidBarragesSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Barrages filtrants ou durs'**
  String get avoidBarragesSubtitle;

  /// No description provided for @avoidNassesTitle.
  ///
  /// In fr, this message translates to:
  /// **'Éviter les nasses'**
  String get avoidNassesTitle;

  /// No description provided for @avoidNassesSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Pièges, zones encerclées'**
  String get avoidNassesSubtitle;

  /// No description provided for @avoidControlesTitle.
  ///
  /// In fr, this message translates to:
  /// **'Éviter les contrôles de police'**
  String get avoidControlesTitle;

  /// No description provided for @avoidControlesSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Filtrages, contrôles d\'identité'**
  String get avoidControlesSubtitle;

  /// No description provided for @avoidAccidentsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Éviter les accidents / autopompes'**
  String get avoidAccidentsTitle;

  /// No description provided for @avoidAccidentsSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Camions de pompiers, zones accidentées'**
  String get avoidAccidentsSubtitle;

  /// No description provided for @avoidRassemblementsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Éviter les rassemblements à risque'**
  String get avoidRassemblementsTitle;

  /// No description provided for @avoidRassemblementsSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Zones de rassemblement public à risque'**
  String get avoidRassemblementsSubtitle;

  /// No description provided for @avoidAutresTitle.
  ///
  /// In fr, this message translates to:
  /// **'Éviter les dangers « autres »'**
  String get avoidAutresTitle;

  /// No description provided for @avoidAutresSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Tout autre signalement non catégorisé'**
  String get avoidAutresSubtitle;

  /// No description provided for @routeDestinationSection.
  ///
  /// In fr, this message translates to:
  /// **'Type de destination'**
  String get routeDestinationSection;

  /// No description provided for @routeDestEventPointLabel.
  ///
  /// In fr, this message translates to:
  /// **'Suivre le point d\'événement actuel'**
  String get routeDestEventPointLabel;

  /// No description provided for @routeDestEventPointDescription.
  ///
  /// In fr, this message translates to:
  /// **'Destination par défaut de l\'événement actif'**
  String get routeDestEventPointDescription;

  /// No description provided for @routeDestSafeZoneLabel.
  ///
  /// In fr, this message translates to:
  /// **'Vers la Zone Safe / Centre de soins le plus proche'**
  String get routeDestSafeZoneLabel;

  /// No description provided for @routeDestSafeZoneDescription.
  ///
  /// In fr, this message translates to:
  /// **'⭐ Priorité absolue : zone de sécurité ou médecin de rue le plus proche'**
  String get routeDestSafeZoneDescription;

  /// No description provided for @routeDestCareCenterLabel.
  ///
  /// In fr, this message translates to:
  /// **'Centre de soins le plus proche'**
  String get routeDestCareCenterLabel;

  /// No description provided for @routeDestCareCenterDescription.
  ///
  /// In fr, this message translates to:
  /// **'Street-medics ou secours de rue les plus proches'**
  String get routeDestCareCenterDescription;

  /// No description provided for @routeDestExitPointLabel.
  ///
  /// In fr, this message translates to:
  /// **'Point de sortie le plus proche'**
  String get routeDestExitPointLabel;

  /// No description provided for @routeDestExitPointDescription.
  ///
  /// In fr, this message translates to:
  /// **'Zone d\'évacuation définie dans le JSON de l\'événement'**
  String get routeDestExitPointDescription;

  /// No description provided for @routeDestUserPointLabel.
  ///
  /// In fr, this message translates to:
  /// **'Point utilisateur'**
  String get routeDestUserPointLabel;

  /// No description provided for @routeDestUserPointDescription.
  ///
  /// In fr, this message translates to:
  /// **'Point personnalisé placé manuellement (appui long 3s)'**
  String get routeDestUserPointDescription;

  /// No description provided for @mapCacheTitle.
  ///
  /// In fr, this message translates to:
  /// **'Cache des tuiles cartographiques'**
  String get mapCacheTitle;

  /// No description provided for @mapCacheSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Durée maximale de rétention du cache local'**
  String get mapCacheSubtitle;

  /// No description provided for @mapCacheDescription.
  ///
  /// In fr, this message translates to:
  /// **'Les tuiles de la carte sont conservées localement pour économiser les données mobiles.'**
  String get mapCacheDescription;

  /// No description provided for @mapCacheRetentionLabel.
  ///
  /// In fr, this message translates to:
  /// **'Durée de rétention : '**
  String get mapCacheRetentionLabel;

  /// No description provided for @mapCacheForceUpdate.
  ///
  /// In fr, this message translates to:
  /// **'Forcer la mise à jour des cartes'**
  String get mapCacheForceUpdate;

  /// No description provided for @mapCacheCleaned.
  ///
  /// In fr, this message translates to:
  /// **'Cache des cartes effacé. Les tuiles seront rechargées au prochain affichage.'**
  String get mapCacheCleaned;

  /// No description provided for @mapCacheDays.
  ///
  /// In fr, this message translates to:
  /// **'jours'**
  String get mapCacheDays;

  /// No description provided for @backgroundServiceTitle.
  ///
  /// In fr, this message translates to:
  /// **'Service arrière-plan'**
  String get backgroundServiceTitle;

  /// No description provided for @backgroundServiceSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Notification persistante « StreetPhare actif »'**
  String get backgroundServiceSubtitle;

  /// No description provided for @backgroundServiceDescription.
  ///
  /// In fr, this message translates to:
  /// **'Permet à StreetPhare d\'envoyer des alertes même quand l\'application est en tâche de fond ou en veille.'**
  String get backgroundServiceDescription;

  /// No description provided for @backgroundServiceEnable.
  ///
  /// In fr, this message translates to:
  /// **'Activer la surveillance'**
  String get backgroundServiceEnable;

  /// No description provided for @panicContactsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Contacts d\'urgence (Panic)'**
  String get panicContactsTitle;

  /// No description provided for @panicContactsDescription.
  ///
  /// In fr, this message translates to:
  /// **'Ces contacts recevront un SMS d\'alerte avec votre position GPS quand vous appuierez sur PANIC.'**
  String get panicContactsDescription;

  /// No description provided for @panicContactsAdd.
  ///
  /// In fr, this message translates to:
  /// **'Ajouter un contact'**
  String get panicContactsAdd;

  /// No description provided for @panicContactsEmpty.
  ///
  /// In fr, this message translates to:
  /// **'Aucun contact d\'urgence enregistré'**
  String get panicContactsEmpty;

  /// No description provided for @panicContactsConfigError.
  ///
  /// In fr, this message translates to:
  /// **'Aucun contact configuré.\nAjoutez au moins un contact pour le bouton PANIC.'**
  String get panicContactsConfigError;

  /// No description provided for @panicContactsDeleteTitle.
  ///
  /// In fr, this message translates to:
  /// **'Supprimer ce contact ?'**
  String get panicContactsDeleteTitle;

  /// No description provided for @panicContactsDeleteMessage.
  ///
  /// In fr, this message translates to:
  /// **'Sera retiré de la liste.'**
  String get panicContactsDeleteMessage;

  /// No description provided for @panicContactsEditTitle.
  ///
  /// In fr, this message translates to:
  /// **'Modifier le contact'**
  String get panicContactsEditTitle;

  /// No description provided for @panicContactsNewTitle.
  ///
  /// In fr, this message translates to:
  /// **'Nouveau contact'**
  String get panicContactsNewTitle;

  /// No description provided for @panicContactsFieldName.
  ///
  /// In fr, this message translates to:
  /// **'Nom'**
  String get panicContactsFieldName;

  /// No description provided for @panicContactsFieldPhone.
  ///
  /// In fr, this message translates to:
  /// **'Téléphone'**
  String get panicContactsFieldPhone;

  /// No description provided for @panicContactsNameHint.
  ///
  /// In fr, this message translates to:
  /// **'Ex. Maman, Samu 112'**
  String get panicContactsNameHint;

  /// No description provided for @panicContactsPhoneHint.
  ///
  /// In fr, this message translates to:
  /// **'+32 4 XX XX XX XX'**
  String get panicContactsPhoneHint;

  /// No description provided for @panicContactsNameRequired.
  ///
  /// In fr, this message translates to:
  /// **'Nom requis'**
  String get panicContactsNameRequired;

  /// No description provided for @panicContactsPhoneRequired.
  ///
  /// In fr, this message translates to:
  /// **'Numéro requis'**
  String get panicContactsPhoneRequired;

  /// No description provided for @panicContactsPhoneTooShort.
  ///
  /// In fr, this message translates to:
  /// **'Numéro trop court'**
  String get panicContactsPhoneTooShort;

  /// No description provided for @tutorialTitle.
  ///
  /// In fr, this message translates to:
  /// **'Guide de l\'application'**
  String get tutorialTitle;

  /// No description provided for @tutorialButton.
  ///
  /// In fr, this message translates to:
  /// **'Voir le tutoriel'**
  String get tutorialButton;

  /// No description provided for @tutorialDescription.
  ///
  /// In fr, this message translates to:
  /// **'Manuel d\'utilisation : à quoi sert chaque fonction, comment s\'en servir et ce qu\'il faut éviter.'**
  String get tutorialDescription;

  /// No description provided for @aboutTitle.
  ///
  /// In fr, this message translates to:
  /// **'À propos'**
  String get aboutTitle;

  /// No description provided for @aboutApp.
  ///
  /// In fr, this message translates to:
  /// **'À propos de StreetPhare'**
  String get aboutApp;

  /// No description provided for @aboutVersion.
  ///
  /// In fr, this message translates to:
  /// **'Version'**
  String get aboutVersion;

  /// No description provided for @aboutPlatform.
  ///
  /// In fr, this message translates to:
  /// **'Plateforme'**
  String get aboutPlatform;

  /// No description provided for @aboutLicense.
  ///
  /// In fr, this message translates to:
  /// **'Licence'**
  String get aboutLicense;

  /// No description provided for @aboutEncryption.
  ///
  /// In fr, this message translates to:
  /// **'Chiffrement'**
  String get aboutEncryption;

  /// No description provided for @aboutOpenSource.
  ///
  /// In fr, this message translates to:
  /// **'Projet open-source citoyen'**
  String get aboutOpenSource;

  /// No description provided for @aboutDescription.
  ///
  /// In fr, this message translates to:
  /// **'StreetPhare est une application de cartographie collaborative décentralisée conçue pour renforcer la sécurité collective lors de rassemblements citoyens. Aucune donnée personnelle n\'est collectée ni transmise à des tiers. Toutes les données restent locales ou transitent via des relais pair-à-pair chiffrés.'**
  String get aboutDescription;

  /// No description provided for @bugReportTitle.
  ///
  /// In fr, this message translates to:
  /// **'Signalement de bugs'**
  String get bugReportTitle;

  /// No description provided for @bugReportButton.
  ///
  /// In fr, this message translates to:
  /// **'Signaler un bug'**
  String get bugReportButton;

  /// No description provided for @bugReportSuggest.
  ///
  /// In fr, this message translates to:
  /// **'Suggérer'**
  String get bugReportSuggest;

  /// No description provided for @bugReportDescription.
  ///
  /// In fr, this message translates to:
  /// **'💡 Ce formulaire envoie un rapport technique au serveur d\'administration de StreetPhare. Les rapports aident les développeurs à identifier et corriger les problèmes rapidement.'**
  String get bugReportDescription;

  /// No description provided for @bugReportPrivacy.
  ///
  /// In fr, this message translates to:
  /// **'🔒 Aucune donnée personnelle n\'est transmise. Seuls le titre, la description, la catégorie et la version de l\'application sont envoyés.'**
  String get bugReportPrivacy;

  /// No description provided for @bugReportSectionTitle.
  ///
  /// In fr, this message translates to:
  /// **'Signalement de bugs & Suggestions'**
  String get bugReportSectionTitle;

  /// No description provided for @bugReportSectionDescription.
  ///
  /// In fr, this message translates to:
  /// **'Bouton Bug (en bas à gauche de la carte) : signalez un bug ou une suggestion directement depuis l\'interface principale sans quitter la carte.'**
  String get bugReportSectionDescription;

  /// No description provided for @eventsJoin.
  ///
  /// In fr, this message translates to:
  /// **'Rejoindre un événement'**
  String get eventsJoin;

  /// No description provided for @eventsNoEvent.
  ///
  /// In fr, this message translates to:
  /// **'Aucun événement actif pour le moment'**
  String get eventsNoEvent;

  /// No description provided for @eventsQrScan.
  ///
  /// In fr, this message translates to:
  /// **'Scanner un QR Code'**
  String get eventsQrScan;

  /// No description provided for @qrScanTitle.
  ///
  /// In fr, this message translates to:
  /// **'Scanner un QR Code'**
  String get qrScanTitle;

  /// No description provided for @eventsMyEvents.
  ///
  /// In fr, this message translates to:
  /// **'Mes événements'**
  String get eventsMyEvents;

  /// No description provided for @eventsEmptyTitle.
  ///
  /// In fr, this message translates to:
  /// **'Aucun événement chargé'**
  String get eventsEmptyTitle;

  /// No description provided for @eventsEmptySubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Saisissez un code d\'invitation ou scannez un QR Code pour rejoindre jusqu\'à 3 événements simultanément.'**
  String get eventsEmptySubtitle;

  /// No description provided for @eventsJoinTitle.
  ///
  /// In fr, this message translates to:
  /// **'Rejoindre un événement'**
  String get eventsJoinTitle;

  /// No description provided for @eventsJoinSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Saisissez le code d\'invitation (ex. MANIF-123) ou scannez un QR Code.'**
  String get eventsJoinSubtitle;

  /// No description provided for @eventsSecurityTitle.
  ///
  /// In fr, this message translates to:
  /// **'Sécurité juste-à-temps'**
  String get eventsSecurityTitle;

  /// No description provided for @eventsSecurityDescription.
  ///
  /// In fr, this message translates to:
  /// **'Pour éviter que le tracé d\'un événement ne soit détourné en amont, StreetPhare ne révèle le trajet qu à l\'heure paramétrée par les organisateurs.\n\nDe plus, chaque étape (point de rassemblement) disparaît automatiquement de la carte dès que son heure est dépassée de 5 minutes, ou que vous vous trouvez à moins de 30 m de ce point.'**
  String get eventsSecurityDescription;

  /// No description provided for @eventsEnterCodeError.
  ///
  /// In fr, this message translates to:
  /// **'Veuillez saisir un code d\'invitation.'**
  String get eventsEnterCodeError;

  /// No description provided for @eventsMaxReachedError.
  ///
  /// In fr, this message translates to:
  /// **'Maximum 3 événements simultanés. Supprimez-en un avant d\'en ajouter un nouveau.'**
  String get eventsMaxReachedError;

  /// No description provided for @eventsUnknownCodeError.
  ///
  /// In fr, this message translates to:
  /// **'Code inconnu ou événement introuvable.'**
  String get eventsUnknownCodeError;

  /// No description provided for @eventsFleurusCodes.
  ///
  /// In fr, this message translates to:
  /// **'Codes Fleurus : FLEURUS-TOUR, FLEURUS-ECOLES, FLEURUS-CORTEGE.'**
  String get eventsFleurusCodes;

  /// No description provided for @eventsQrMaxReached.
  ///
  /// In fr, this message translates to:
  /// **'Maximum 3 événements simultanés. Supprimez-en un d\'abord.'**
  String get eventsQrMaxReached;

  /// No description provided for @eventsQrAddError.
  ///
  /// In fr, this message translates to:
  /// **'Impossible d\'ajouter l\'événement (déjà présent ou limite de 3 événements atteinte).'**
  String get eventsQrAddError;

  /// No description provided for @eventsQrAddSuccess.
  ///
  /// In fr, this message translates to:
  /// **'Événement ajouté depuis le QR Code !'**
  String get eventsQrAddSuccess;

  /// No description provided for @eventsRemoved.
  ///
  /// In fr, this message translates to:
  /// **'Événement retiré.'**
  String get eventsRemoved;

  /// No description provided for @eventsLoadButton.
  ///
  /// In fr, this message translates to:
  /// **'Charger'**
  String get eventsLoadButton;

  /// No description provided for @eventsRemoveTooltip.
  ///
  /// In fr, this message translates to:
  /// **'Retirer l\'événement'**
  String get eventsRemoveTooltip;

  /// No description provided for @eventsCodeLabel.
  ///
  /// In fr, this message translates to:
  /// **'Code'**
  String get eventsCodeLabel;

  /// No description provided for @eventsStartLabel.
  ///
  /// In fr, this message translates to:
  /// **'Début'**
  String get eventsStartLabel;

  /// No description provided for @eventsRouteHidden.
  ///
  /// In fr, this message translates to:
  /// **'Trajet masqué — révélation dans :'**
  String get eventsRouteHidden;

  /// Indique l'étape courante sur le total des étapes d'un événement
  ///
  /// In fr, this message translates to:
  /// **'Étape {index}/{total} active :'**
  String eventsStepActive(int index, int total);

  /// No description provided for @eventsStepTime.
  ///
  /// In fr, this message translates to:
  /// **'Heure prévue :'**
  String get eventsStepTime;

  /// No description provided for @eventsRouteVisible.
  ///
  /// In fr, this message translates to:
  /// **'Trajet visible — toutes les étapes complétées ou événement sans étapes.'**
  String get eventsRouteVisible;

  /// No description provided for @mapRecenterTooltip.
  ///
  /// In fr, this message translates to:
  /// **'Recentrer la carte'**
  String get mapRecenterTooltip;

  /// No description provided for @mapLoadingTiles.
  ///
  /// In fr, this message translates to:
  /// **'Chargement de la carte en cours…'**
  String get mapLoadingTiles;

  /// No description provided for @mapGpsOff.
  ///
  /// In fr, this message translates to:
  /// **'Service GPS désactivé'**
  String get mapGpsOff;

  /// No description provided for @mapGpsDenied.
  ///
  /// In fr, this message translates to:
  /// **'Autorisation GPS refusée'**
  String get mapGpsDenied;

  /// No description provided for @mapGpsDeniedForever.
  ///
  /// In fr, this message translates to:
  /// **'Autorisation GPS refusée définitivement'**
  String get mapGpsDeniedForever;

  /// No description provided for @mapGpsError.
  ///
  /// In fr, this message translates to:
  /// **'Erreur GPS :'**
  String get mapGpsError;

  /// No description provided for @mapUserPointDefined.
  ///
  /// In fr, this message translates to:
  /// **'Point utilisateur défini — Route Safe lancée…'**
  String get mapUserPointDefined;

  /// No description provided for @mapDestinationEvent.
  ///
  /// In fr, this message translates to:
  /// **'Point d\'événement'**
  String get mapDestinationEvent;

  /// No description provided for @mapDestinationSafeZone.
  ///
  /// In fr, this message translates to:
  /// **'Zone Safe'**
  String get mapDestinationSafeZone;

  /// No description provided for @mapDestinationCareCenter.
  ///
  /// In fr, this message translates to:
  /// **'Centre de soins'**
  String get mapDestinationCareCenter;

  /// No description provided for @mapDestinationExit.
  ///
  /// In fr, this message translates to:
  /// **'Sortie'**
  String get mapDestinationExit;

  /// No description provided for @mapDestinationUserPoint.
  ///
  /// In fr, this message translates to:
  /// **'Point utilisateur'**
  String get mapDestinationUserPoint;

  /// Message affiché pendant le calcul d'un itinéraire sécurisé vers une destination
  ///
  /// In fr, this message translates to:
  /// **'Calcul de la Route Safe vers {label}…'**
  String mapRouteSafeCalculating(String label);

  /// Message affiché lors du repli automatique vers une destination de secours
  ///
  /// In fr, this message translates to:
  /// **'Repli vers {label}…'**
  String mapRouteSafeFailover(String label);

  /// No description provided for @mapNoDestinationError.
  ///
  /// In fr, this message translates to:
  /// **'Aucune destination disponible. Rejoignez un événement ou placez un point manuellement (appui long 3 s sur la carte).'**
  String get mapNoDestinationError;

  /// No description provided for @mapAddEventButton.
  ///
  /// In fr, this message translates to:
  /// **'Ajouter un événement'**
  String get mapAddEventButton;

  /// No description provided for @mapAddEventWarning.
  ///
  /// In fr, this message translates to:
  /// **'Veuillez ajouter un événement avant de lancer le suivi.'**
  String get mapAddEventWarning;

  /// No description provided for @mapCollectivePanicTitle.
  ///
  /// In fr, this message translates to:
  /// **'Alerte Panic Collective'**
  String get mapCollectivePanicTitle;

  /// Alerte affichée lors d'un déclenchement Panic Collectif multi-appareils
  ///
  /// In fr, this message translates to:
  /// **'⚠️ {count} appareils proches ont déclenché une alerte Panic simultanément.\n\nUn point \"Tension importante\" a été créé automatiquement au centre géographique de ces signaux.\n\nRestez vigilant et consultez la carte.'**
  String mapCollectivePanicMessage(int count);

  /// No description provided for @mapViewOnMap.
  ///
  /// In fr, this message translates to:
  /// **'Voir sur la carte'**
  String get mapViewOnMap;

  /// No description provided for @mapIgnore.
  ///
  /// In fr, this message translates to:
  /// **'Ignorer'**
  String get mapIgnore;

  /// No description provided for @mapNoPanicContactTitle.
  ///
  /// In fr, this message translates to:
  /// **'Aucun contact d\'urgence'**
  String get mapNoPanicContactTitle;

  /// No description provided for @mapNoPanicContactMessage.
  ///
  /// In fr, this message translates to:
  /// **'Vous devez d\'abord configurer au moins un contact dans les Paramètres pour pouvoir utiliser le bouton PANIC.'**
  String get mapNoPanicContactMessage;

  /// No description provided for @mapOpenSettings.
  ///
  /// In fr, this message translates to:
  /// **'Ouvrir les Paramètres'**
  String get mapOpenSettings;

  /// No description provided for @mapPanicModeTitle.
  ///
  /// In fr, this message translates to:
  /// **'Mode Panique'**
  String get mapPanicModeTitle;

  /// Confirmation avant activation du mode panique, liste les contacts qui seront notifiés
  ///
  /// In fr, this message translates to:
  /// **'Activer le mode panique enverra un SMS d\'alerte avec votre position GPS à {count} contact(s) :\n\n{list}\n\nContinuer ?'**
  String mapPanicModeMessage(int count, String list);

  /// No description provided for @mapPanicModeActivate.
  ///
  /// In fr, this message translates to:
  /// **'ACTIVER'**
  String get mapPanicModeActivate;

  /// No description provided for @mapPanicSmsPreparedTitle.
  ///
  /// In fr, this message translates to:
  /// **'SMS préparé'**
  String get mapPanicSmsPreparedTitle;

  /// Message affiché quand le SMS d'alerte a été copié dans le presse-papier
  ///
  /// In fr, this message translates to:
  /// **'Impossible d\'ouvrir l\'app SMS automatiquement.\nLe message a été copié dans le presse-papier :\n\n{message}'**
  String mapPanicSmsPreparedMessage(String message);

  /// No description provided for @mapPanicAlertReadyTitle.
  ///
  /// In fr, this message translates to:
  /// **'Alerte prête'**
  String get mapPanicAlertReadyTitle;

  /// Confirmation que le SMS d'alerte va être envoyé aux contacts d'urgence
  ///
  /// In fr, this message translates to:
  /// **'Un SMS d\'urgence va être envoyé à {count} contact(s) avec votre position GPS.'**
  String mapPanicAlertReadyMessage(int count);

  /// Corps du SMS d'alerte envoyé aux contacts d'urgence
  ///
  /// In fr, this message translates to:
  /// **'[STREETPHARE] Alerte d\'urgence envoyée le {stamp} UTC.\nPosition : {coords}\nMerci de me contacter ou de prévenir les secours.'**
  String mapPanicMessageBody(String stamp, String coords);

  /// No description provided for @mapPanicNoGps.
  ///
  /// In fr, this message translates to:
  /// **'position GPS indisponible'**
  String get mapPanicNoGps;

  /// No description provided for @mapDestinationObjective.
  ///
  /// In fr, this message translates to:
  /// **'Objectif de la Route Safe'**
  String get mapDestinationObjective;

  /// No description provided for @mapDestinationLongPressHint.
  ///
  /// In fr, this message translates to:
  /// **'Appui long 3 s sur la carte → \"Point utilisateur\"'**
  String get mapDestinationLongPressHint;

  /// No description provided for @mapActiveEvent.
  ///
  /// In fr, this message translates to:
  /// **'Événement actif'**
  String get mapActiveEvent;

  /// No description provided for @mapPeersNearby.
  ///
  /// In fr, this message translates to:
  /// **'Appareils proches'**
  String get mapPeersNearby;

  /// No description provided for @mapIsolatedTitle.
  ///
  /// In fr, this message translates to:
  /// **'Réseau StreetPhare indisponible'**
  String get mapIsolatedTitle;

  /// No description provided for @mapIsolatedMessage.
  ///
  /// In fr, this message translates to:
  /// **'L\'application ne peut pas fonctionner pour le moment faute de connexion serveur ou de pairs (Hive) à proximité.'**
  String get mapIsolatedMessage;

  /// No description provided for @searchTitle.
  ///
  /// In fr, this message translates to:
  /// **'Rechercher'**
  String get searchTitle;

  /// No description provided for @searchHint.
  ///
  /// In fr, this message translates to:
  /// **'Rechercher un lieu, un événement…'**
  String get searchHint;

  /// No description provided for @searchNoResult.
  ///
  /// In fr, this message translates to:
  /// **'Aucun résultat trouvé'**
  String get searchNoResult;

  /// No description provided for @routeTitle.
  ///
  /// In fr, this message translates to:
  /// **'Itinéraire'**
  String get routeTitle;

  /// No description provided for @routeCalculate.
  ///
  /// In fr, this message translates to:
  /// **'Calculer l\'itinéraire'**
  String get routeCalculate;

  /// No description provided for @routeDestination.
  ///
  /// In fr, this message translates to:
  /// **'Destination'**
  String get routeDestination;

  /// No description provided for @routeAvoidLiked.
  ///
  /// In fr, this message translates to:
  /// **'Éviter les zones signalées dangereuses'**
  String get routeAvoidLiked;

  /// No description provided for @routeAvoidPolice.
  ///
  /// In fr, this message translates to:
  /// **'Éviter les zones de contrôle'**
  String get routeAvoidPolice;

  /// No description provided for @routeAvoidCamera.
  ///
  /// In fr, this message translates to:
  /// **'Éviter les zones sous surveillance'**
  String get routeAvoidCamera;

  /// No description provided for @splashInitializing.
  ///
  /// In fr, this message translates to:
  /// **'Initialisation…'**
  String get splashInitializing;

  /// No description provided for @splashCheckingVersion.
  ///
  /// In fr, this message translates to:
  /// **'Vérification de la version…'**
  String get splashCheckingVersion;

  /// No description provided for @splashCheckingCache.
  ///
  /// In fr, this message translates to:
  /// **'Vérification du cache local…'**
  String get splashCheckingCache;

  /// No description provided for @splashPurgingCache.
  ///
  /// In fr, this message translates to:
  /// **'Cache expiré, purge en cours…'**
  String get splashPurgingCache;

  /// No description provided for @splashLoadingMap.
  ///
  /// In fr, this message translates to:
  /// **'Chargement de la carte locale…'**
  String get splashLoadingMap;

  /// No description provided for @splashCachingTiles.
  ///
  /// In fr, this message translates to:
  /// **'Mise en cache des tuiles…'**
  String get splashCachingTiles;

  /// No description provided for @splashReady.
  ///
  /// In fr, this message translates to:
  /// **'Prêt !'**
  String get splashReady;

  /// No description provided for @splashError.
  ///
  /// In fr, this message translates to:
  /// **'Erreur :'**
  String get splashError;

  /// No description provided for @splashSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Cartographie citoyenne en temps réel'**
  String get splashSubtitle;

  /// No description provided for @splashCheckingConnectivity.
  ///
  /// In fr, this message translates to:
  /// **'Vérification de la connectivité…'**
  String get splashCheckingConnectivity;

  /// No description provided for @panicButton.
  ///
  /// In fr, this message translates to:
  /// **'PANIC'**
  String get panicButton;

  /// No description provided for @panicAlertSent.
  ///
  /// In fr, this message translates to:
  /// **'Alerte PANIC envoyée'**
  String get panicAlertSent;

  /// No description provided for @onlineStatus.
  ///
  /// In fr, this message translates to:
  /// **'En ligne'**
  String get onlineStatus;

  /// No description provided for @offlineStatus.
  ///
  /// In fr, this message translates to:
  /// **'Hors ligne'**
  String get offlineStatus;

  /// No description provided for @meshStatus.
  ///
  /// In fr, this message translates to:
  /// **'Maillage'**
  String get meshStatus;

  /// No description provided for @relayStatus.
  ///
  /// In fr, this message translates to:
  /// **'Relais'**
  String get relayStatus;

  /// No description provided for @connectedPeers.
  ///
  /// In fr, this message translates to:
  /// **'Pairs connectés'**
  String get connectedPeers;

  /// No description provided for @proximityValidationTitle.
  ///
  /// In fr, this message translates to:
  /// **'Validation de proximité'**
  String get proximityValidationTitle;

  /// No description provided for @proximityValidationCheck.
  ///
  /// In fr, this message translates to:
  /// **'Vérifier la proximité'**
  String get proximityValidationCheck;

  /// No description provided for @proximityValid.
  ///
  /// In fr, this message translates to:
  /// **'Proximité validée'**
  String get proximityValid;

  /// No description provided for @proximityInvalid.
  ///
  /// In fr, this message translates to:
  /// **'Proximité invalide'**
  String get proximityInvalid;

  /// No description provided for @geofenceEntered.
  ///
  /// In fr, this message translates to:
  /// **'Zone d\'événement entrée'**
  String get geofenceEntered;

  /// No description provided for @geofenceExited.
  ///
  /// In fr, this message translates to:
  /// **'Zone d\'événement quittée'**
  String get geofenceExited;

  /// No description provided for @dangerReported.
  ///
  /// In fr, this message translates to:
  /// **'Danger signalé'**
  String get dangerReported;

  /// No description provided for @dangerConfirmed.
  ///
  /// In fr, this message translates to:
  /// **'Danger confirmé (≥3 votes)'**
  String get dangerConfirmed;

  /// No description provided for @ok.
  ///
  /// In fr, this message translates to:
  /// **'OK'**
  String get ok;

  /// No description provided for @cancel.
  ///
  /// In fr, this message translates to:
  /// **'Annuler'**
  String get cancel;

  /// No description provided for @save.
  ///
  /// In fr, this message translates to:
  /// **'Enregistrer'**
  String get save;

  /// No description provided for @delete.
  ///
  /// In fr, this message translates to:
  /// **'Supprimer'**
  String get delete;

  /// No description provided for @confirm.
  ///
  /// In fr, this message translates to:
  /// **'Confirmer'**
  String get confirm;

  /// No description provided for @close.
  ///
  /// In fr, this message translates to:
  /// **'Fermer'**
  String get close;

  /// No description provided for @back.
  ///
  /// In fr, this message translates to:
  /// **'Retour'**
  String get back;

  /// No description provided for @next.
  ///
  /// In fr, this message translates to:
  /// **'Suivant'**
  String get next;

  /// No description provided for @done.
  ///
  /// In fr, this message translates to:
  /// **'Terminé'**
  String get done;

  /// No description provided for @errorGeneric.
  ///
  /// In fr, this message translates to:
  /// **'Une erreur est survenue'**
  String get errorGeneric;

  /// No description provided for @loading.
  ///
  /// In fr, this message translates to:
  /// **'Chargement…'**
  String get loading;

  /// No description provided for @retry.
  ///
  /// In fr, this message translates to:
  /// **'Réessayer'**
  String get retry;

  /// No description provided for @noInternet.
  ///
  /// In fr, this message translates to:
  /// **'Pas de connexion Internet'**
  String get noInternet;

  /// No description provided for @locationAccessTitle.
  ///
  /// In fr, this message translates to:
  /// **'Accès à la position'**
  String get locationAccessTitle;

  /// No description provided for @locationAccessMessage.
  ///
  /// In fr, this message translates to:
  /// **'StreetPhare a besoin d\'accéder à votre position pour afficher la carte et les alertes à proximité.'**
  String get locationAccessMessage;

  /// No description provided for @locationAccessButton.
  ///
  /// In fr, this message translates to:
  /// **'Autoriser'**
  String get locationAccessButton;

  /// No description provided for @notificationPermissionTitle.
  ///
  /// In fr, this message translates to:
  /// **'Notifications'**
  String get notificationPermissionTitle;

  /// No description provided for @notificationPermissionMessage.
  ///
  /// In fr, this message translates to:
  /// **'StreetPhare a besoin d\'envoyer des notifications pour les alertes et les événements.'**
  String get notificationPermissionMessage;

  /// No description provided for @notificationPermissionButton.
  ///
  /// In fr, this message translates to:
  /// **'Autoriser'**
  String get notificationPermissionButton;

  /// No description provided for @androidChannelAlertsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Alertes terrain'**
  String get androidChannelAlertsTitle;

  /// No description provided for @androidChannelAlertsSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Barrages, nasses, zones de tension'**
  String get androidChannelAlertsSubtitle;

  /// No description provided for @androidChannelEventsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Événements & Trajets'**
  String get androidChannelEventsTitle;

  /// No description provided for @androidChannelEventsSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Début de trajet, waypoints, fin de manif'**
  String get androidChannelEventsSubtitle;

  /// No description provided for @androidChannelPanicTitle.
  ///
  /// In fr, this message translates to:
  /// **'Alertes Panic collectives'**
  String get androidChannelPanicTitle;

  /// No description provided for @androidChannelPanicSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Déclenchement panic multi-appareils'**
  String get androidChannelPanicSubtitle;

  /// No description provided for @androidChannelMessagesTitle.
  ///
  /// In fr, this message translates to:
  /// **'Messages Hive P2P'**
  String get androidChannelMessagesTitle;

  /// No description provided for @androidChannelMessagesSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Nouveaux messages sur le réseau local'**
  String get androidChannelMessagesSubtitle;

  /// No description provided for @androidChannelSectionTitle.
  ///
  /// In fr, this message translates to:
  /// **'Notifications Android par canal'**
  String get androidChannelSectionTitle;

  /// No description provided for @androidChannelManageSystem.
  ///
  /// In fr, this message translates to:
  /// **'Gérer dans les Paramètres Android'**
  String get androidChannelManageSystem;

  /// No description provided for @blockedUsersCount.
  ///
  /// In fr, this message translates to:
  /// **'{count} utilisateur(s) bloqué(s)'**
  String blockedUsersCount(String count);

  /// No description provided for @blockedUsersDescription.
  ///
  /// In fr, this message translates to:
  /// **'Gérez les utilisateurs dont vous avez bloqué les messages.'**
  String get blockedUsersDescription;

  /// No description provided for @blockedUsersEmpty.
  ///
  /// In fr, this message translates to:
  /// **'Aucun utilisateur bloqué.'**
  String get blockedUsersEmpty;

  /// No description provided for @blockedUsersTitle.
  ///
  /// In fr, this message translates to:
  /// **'Utilisateurs bloqués'**
  String get blockedUsersTitle;

  /// No description provided for @blockedUsersUnblock.
  ///
  /// In fr, this message translates to:
  /// **'Débloquer'**
  String get blockedUsersUnblock;

  /// No description provided for @emergencyWipeButton.
  ///
  /// In fr, this message translates to:
  /// **'EFFACER MAINTENANT'**
  String get emergencyWipeButton;

  /// No description provided for @emergencyWipeConfirmMessage.
  ///
  /// In fr, this message translates to:
  /// **'Seront supprimés définitivement : contacts d\'urgence (noms et numéros), amis de confiance et leurs positions, messages, photos, alertes locales et journal de debug. Le réseau est coupé et l\'application repartira avec une nouvelle identité au prochain lancement.'**
  String get emergencyWipeConfirmMessage;

  /// No description provided for @emergencyWipeConfirmTitle.
  ///
  /// In fr, this message translates to:
  /// **'Tout effacer ?'**
  String get emergencyWipeConfirmTitle;

  /// No description provided for @emergencyWipeDescription.
  ///
  /// In fr, this message translates to:
  /// **'En cas d\'arrestation ou de saisie de l\'appareil : efface vos contacts d\'urgence, le groupe de confiance (amis, positions, photos), les messages, les alertes et le journal local. Action irréversible.'**
  String get emergencyWipeDescription;

  /// No description provided for @emergencyWipeDoneMessage.
  ///
  /// In fr, this message translates to:
  /// **'Vos informations personnelles et celles de vos amis ont été supprimées de l\'appareil. Fermez puis relancez l\'application pour repartir avec une nouvelle identité.'**
  String get emergencyWipeDoneMessage;

  /// No description provided for @emergencyWipeDoneTitle.
  ///
  /// In fr, this message translates to:
  /// **'Données effacées'**
  String get emergencyWipeDoneTitle;

  /// No description provided for @emergencyWipeTitle.
  ///
  /// In fr, this message translates to:
  /// **'Effacement d\'urgence'**
  String get emergencyWipeTitle;

  /// No description provided for @mapGpsUnreliableAccuracy.
  ///
  /// In fr, this message translates to:
  /// **'Précision ± {accuracy} m — l\'itinéraire et les alertes peuvent être erronés.'**
  String mapGpsUnreliableAccuracy(String accuracy);

  /// No description provided for @mapGpsUnreliableBadge.
  ///
  /// In fr, this message translates to:
  /// **'GPS imprécis (± {accuracy} m) — risque d\'erreur'**
  String mapGpsUnreliableBadge(String accuracy);

  /// No description provided for @mapGpsUnreliableBadgeUnknown.
  ///
  /// In fr, this message translates to:
  /// **'GPS imprécis — risque d\'erreur'**
  String get mapGpsUnreliableBadgeUnknown;

  /// No description provided for @mapGpsUnreliableTitle.
  ///
  /// In fr, this message translates to:
  /// **'Position GPS imprécise'**
  String get mapGpsUnreliableTitle;

  /// No description provided for @mapGpsUnreliableUnknown.
  ///
  /// In fr, this message translates to:
  /// **'Précision GPS inconnue — l\'itinéraire et les alertes peuvent être erronés.'**
  String get mapGpsUnreliableUnknown;

  /// No description provided for @routeAccept.
  ///
  /// In fr, this message translates to:
  /// **'Accepter'**
  String get routeAccept;

  /// No description provided for @routeAlternativesError.
  ///
  /// In fr, this message translates to:
  /// **'Impossible de calculer les alternatives.'**
  String get routeAlternativesError;

  /// No description provided for @routeCalculatingAlternatives.
  ///
  /// In fr, this message translates to:
  /// **'Calcul des alternatives en cours…'**
  String get routeCalculatingAlternatives;

  /// No description provided for @routeItinerary.
  ///
  /// In fr, this message translates to:
  /// **'Itinéraire'**
  String get routeItinerary;

  /// No description provided for @routeNoAlternatives.
  ///
  /// In fr, this message translates to:
  /// **'Aucun itinéraire alternatif disponible.'**
  String get routeNoAlternatives;

  /// No description provided for @routeNotFound.
  ///
  /// In fr, this message translates to:
  /// **'Aucun itinéraire trouvé.\nLes blocages actifs empêchent tout passage, ou la position est trop proche de la destination.'**
  String get routeNotFound;

  /// No description provided for @routeRecalculated.
  ///
  /// In fr, this message translates to:
  /// **'Itinéraire recalculé : {distance} • {duration}'**
  String routeRecalculated(String distance, String duration);

  /// No description provided for @routeRecommended.
  ///
  /// In fr, this message translates to:
  /// **'Recommandé'**
  String get routeRecommended;

  /// No description provided for @routeRisk.
  ///
  /// In fr, this message translates to:
  /// **'risque'**
  String get routeRisk;

  /// No description provided for @routeShowAlternatives.
  ///
  /// In fr, this message translates to:
  /// **'Voir les routes alternatives'**
  String get routeShowAlternatives;

  /// No description provided for @skinDescription.
  ///
  /// In fr, this message translates to:
  /// **'Choisissez le profil visuel de l\'application.'**
  String get skinDescription;

  /// No description provided for @skinSectionTitle.
  ///
  /// In fr, this message translates to:
  /// **'Skin / Apparence'**
  String get skinSectionTitle;

  /// No description provided for @transitLine.
  ///
  /// In fr, this message translates to:
  /// **'Ligne'**
  String get transitLine;

  /// No description provided for @transitStopsCount.
  ///
  /// In fr, this message translates to:
  /// **'arrêts'**
  String get transitStopsCount;

  /// No description provided for @transitTowards.
  ///
  /// In fr, this message translates to:
  /// **'vers'**
  String get transitTowards;

  /// No description provided for @transitWalkLeg.
  ///
  /// In fr, this message translates to:
  /// **'Marche'**
  String get transitWalkLeg;

  /// No description provided for @transportModeCar.
  ///
  /// In fr, this message translates to:
  /// **'Voiture'**
  String get transportModeCar;

  /// No description provided for @transportModePedestrian.
  ///
  /// In fr, this message translates to:
  /// **'Piéton'**
  String get transportModePedestrian;

  /// No description provided for @transportModeTransit.
  ///
  /// In fr, this message translates to:
  /// **'Transports'**
  String get transportModeTransit;

  /// No description provided for @validationRequestsDescription.
  ///
  /// In fr, this message translates to:
  /// **'Quand un signalement proche a besoin d\'être confirmé, l\'application vous sollicite (carte centrée sur le point + question Oui/Non). Désactivez cette option pour ne plus être sollicité et rester un simple récepteur.'**
  String get validationRequestsDescription;

  /// No description provided for @validationRequestsDisabledLabel.
  ///
  /// In fr, this message translates to:
  /// **'Demandes de confirmation désactivées'**
  String get validationRequestsDisabledLabel;

  /// No description provided for @validationRequestsEnabledLabel.
  ///
  /// In fr, this message translates to:
  /// **'Demandes de confirmation activées'**
  String get validationRequestsEnabledLabel;

  /// No description provided for @validationRequestsStatusDisabled.
  ///
  /// In fr, this message translates to:
  /// **'Aucune sollicitation — participation passive'**
  String get validationRequestsStatusDisabled;

  /// No description provided for @validationRequestsStatusEnabled.
  ///
  /// In fr, this message translates to:
  /// **'Vous pouvez être sollicité pour confirmer un signalement'**
  String get validationRequestsStatusEnabled;

  /// No description provided for @validationRequestsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Demandes de confirmation'**
  String get validationRequestsTitle;

  /// No description provided for @whatsNewClose.
  ///
  /// In fr, this message translates to:
  /// **'C\'est compris'**
  String get whatsNewClose;

  /// No description provided for @whatsNewSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Résumé des mises à jour de StreetPhare'**
  String get whatsNewSubtitle;

  /// No description provided for @whatsNewTitle.
  ///
  /// In fr, this message translates to:
  /// **'Nouveautés'**
  String get whatsNewTitle;

  /// No description provided for @whatsNewVersionLabel.
  ///
  /// In fr, this message translates to:
  /// **'Version {version}'**
  String whatsNewVersionLabel(String version);

  /// No description provided for @skinDefaultLabel.
  ///
  /// In fr, this message translates to:
  /// **'Par défaut'**
  String get skinDefaultLabel;

  /// No description provided for @skinDefaultSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Thème StreetPhare classique (ambre / nuit)'**
  String get skinDefaultSubtitle;

  /// No description provided for @skinMarsAttacksLabel.
  ///
  /// In fr, this message translates to:
  /// **'Mars Attacks'**
  String get skinMarsAttacksLabel;

  /// No description provided for @skinMarsAttacksSubtitle.
  ///
  /// In fr, this message translates to:
  /// **'Rétro-futuriste pulp : vert sombre, rouge vif, noir d\'encre'**
  String get skinMarsAttacksSubtitle;

  /// No description provided for @greetingFirstMeeting.
  ///
  /// In fr, this message translates to:
  /// **'Bonjour, ravi de te rencontrer 👋|Enchanté ! Moi c\'est StreetPhare 😊|Salut toi ! Bienvenue dans le quartier 🎉'**
  String get greetingFirstMeeting;

  /// No description provided for @greetingQuickReturn.
  ///
  /// In fr, this message translates to:
  /// **'Hey ! Je te manquais déjà ? 😄|Déjà de retour ? J\'adore ça 🎉|T\'es revenu vite, je suis flatté 😏'**
  String get greetingQuickReturn;

  /// No description provided for @greetingRegular.
  ///
  /// In fr, this message translates to:
  /// **'Salut ! Toujours un plaisir de te revoir 😊|Te revoilà, pile à l\'heure ⏰|Toujours fidèle au poste, merci 💛'**
  String get greetingRegular;

  /// No description provided for @greetingWarm.
  ///
  /// In fr, this message translates to:
  /// **'Content de te revoir ! 😊|Re-bonjour ! ☀️|Salut, la carte est prête pour toi 🗺️'**
  String get greetingWarm;

  /// No description provided for @greetingMissed.
  ///
  /// In fr, this message translates to:
  /// **'Chouette, tu m\'avais manqué 🥹|Oh, te voilà enfin ! Tu m\'as manqué 💛|Trois jours sans toi, c\'était long 😔'**
  String get greetingMissed;

  /// No description provided for @greetingLongAbsence.
  ///
  /// In fr, this message translates to:
  /// **'Je me sentais perdu sans toi… 🥲|Enfin ! J\'ai cru que tu m\'avais oublié 😢|Une éternité ! Tu m\'avais laissé tout seul 🫥'**
  String get greetingLongAbsence;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['de', 'en', 'fr', 'nl'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'de':
      return AppLocalizationsDe();
    case 'en':
      return AppLocalizationsEn();
    case 'fr':
      return AppLocalizationsFr();
    case 'nl':
      return AppLocalizationsNl();
  }

  throw FlutterError(
      'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
      'an issue with the localizations generation tool. Please file an issue '
      'on GitHub with a reproducible sample app and the gen-l10n configuration '
      'that was used.');
}
