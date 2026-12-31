// lib/features/tutorial/domain/tutorial_manual.dart
//
// MANUEL D'UTILISATION STREETPHARE — contenu affiché par `TutorialScreen`.
//
// Ce fichier est le « mode d'emploi » de l'application : chaque entrée dit
// À QUOI SERT une fonction, COMMENT s'en servir (étapes numérotées, dans
// l'ordre) et, quand c'est utile, ce qu'il faut ÉVITER (`warning`).
//
// RÈGLES DE RÉDACTION (à respecter pour toute nouvelle entrée) :
//   1. Public : une personne qui découvre l'application, pas un développeur.
//      Aucun jargon interne (protocole, format de fichier, nom de service).
//   2. Les textes reprennent les LIBELLÉS RÉELS de l'interface entre
//      guillemets français (« … ») pour que l'utilisateur retrouve le bouton.
//   3. Une entrée = une fonction. Le mode opératoire va dans `steps`, la
//      mise en garde dans `warning` — jamais mélangés à la description.
//   4. Les valeurs chiffrées (50 m, 3 votes, 300 m, 3 s, 30 min…) sont celles
//      du code : si une constante change, mettre le manuel à jour.
//
// Les entrées `kStreetMedicTutorialEntries` ne sont affichées qu'aux appareils
// autorisés comme street-medic (voir `StreetMedicService.isAuthorized`).

import 'tutorial_entry.dart';

/// Manuel d'utilisation — liste complète des entrées, organisées par
/// catégorie (voir [TutorialCategory] pour l'ordre d'affichage).
const List<TutorialEntry> kTutorialEntries = [
  // ══════════════════════════════════════════════════════════════════════════
  // PRISE EN MAIN
  // ══════════════════════════════════════════════════════════════════════════

  TutorialEntry(
    category: TutorialCategory.priseEnMain,
    feature: 'Premier lancement',
    description:
        'Au premier démarrage, StreetPhare vous demande votre langue, vérifie '
        'la version de l\'application et prépare la carte. Ce guide s\'affiche '
        'une seule fois, puis reste consultable à tout moment depuis les '
        'Paramètres.',
    steps: [
      'Choisissez votre langue, puis appuyez sur « Commencer ».',
      'Autorisez l\'accès à la position : sans lui, ni la carte ni les '
          'alertes proches ne peuvent fonctionner.',
      'Autorisez les notifications pour recevoir les alertes, les messages et '
          'les appels de secours.',
      'Parcourez ce guide, puis appuyez sur « Commencer l\'application ».',
    ],
    warning:
        'Refuser la position ou les notifications désactive l\'essentiel de '
        'l\'application. Vous pouvez revenir sur ces autorisations dans les '
        'réglages Android.',
  ),
  TutorialEntry(
    category: TutorialCategory.priseEnMain,
    feature: 'L\'écran principal',
    description:
        'Tout se passe sur la carte : votre position, les événements rejoints, '
        'les signalements et l\'itinéraire sécurisé. Le haut de l\'écran '
        'indique l\'événement actif et le nombre d\'appareils proches ; le bas '
        'regroupe les actions de secours.',
    steps: [
      'Vérifiez que votre position s\'affiche (sinon, activez le GPS).',
      'Lisez l\'état du réseau : « En ligne », « Maillage » (échanges directs '
          'avec les appareils proches), « Relais » ou « Hors ligne ».',
      'Utilisez les boutons du bas pour signaler un danger, appeler un '
          'street-medic ou ouvrir la messagerie.',
    ],
    warning: 'Si la bannière « Réseau StreetPhare indisponible » apparaît, '
        'l\'application ne peut plus échanger de données : rapprochez-vous '
        'd\'autres participants ou rétablissez la connexion.',
  ),
  TutorialEntry(
    category: TutorialCategory.priseEnMain,
    feature: 'Rejoindre un événement',
    description:
        'Un événement (manifestation, rassemblement) fournit le tracé du '
        'parcours, les points de rassemblement, les zones de repli et les '
        'centres de soins. Vous pouvez en suivre jusqu\'à 3 en même temps, '
        'chacun avec sa couleur sur la carte.',
    steps: [
      'Ouvrez « Événements » depuis l\'écran principal ou les Paramètres.',
      'Saisissez le code d\'invitation donné par les organisateurs, ou '
          'appuyez sur « Scanner un QR Code ».',
      'Appuyez sur « Charger » : l\'événement s\'ajoute à la carte avec sa '
          'couleur.',
      'Pour le retirer, utilisez l\'icône de suppression de sa carte.',
    ],
    warning:
        'Le tracé n\'est révélé qu\'à l\'heure fixée par les organisateurs '
        '(sécurité juste-à-temps). Avant cette heure, un compte à rebours '
        's\'affiche à la place du trajet.',
  ),

  // ══════════════════════════════════════════════════════════════════════════
  // NAVIGATION
  // ══════════════════════════════════════════════════════════════════════════

  TutorialEntry(
    category: TutorialCategory.navigation,
    feature: 'Carte en temps réel',
    description:
        'La carte se met à jour avec les signalements de votre entourage. Les '
        'zones à risque sont colorisées selon le type de danger et son '
        'intensité signalée ; votre position et celles de votre groupe de '
        'confiance y figurent également.',
    steps: [
      'Déplacez et zoomez librement ; le bouton « Recentrer la carte » ramène '
          'la vue sur votre position.',
      'Touchez un marqueur pour afficher son détail (type, heure, '
          'confirmations).',
      'Faites un appui long de 3 secondes sur la carte pour y placer un '
          '« point utilisateur » et lancer la Route Safe vers ce point.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.navigation,
    feature: 'Route Safe (itinéraire sécurisé)',
    description:
        'La Route Safe calcule un itinéraire qui contourne les zones signalées '
        'dangereuses. Vous choisissez la destination, l\'application évite les '
        'blocages actifs et vous guide jusqu\'à l\'arrivée.',
    steps: [
      'Ouvrez « Itinéraire » et choisissez le type de destination : point '
          'd\'événement, Zone Safe ou centre de soins le plus proche, point de '
          'sortie, ou point utilisateur.',
      'Vérifiez les filtres d\'évitement (types de dangers à contourner '
          'absolument).',
      'Appuyez sur « Calculer l\'itinéraire », contrôlez la distance, la durée '
          'et le niveau de risque, puis acceptez.',
      'Suivez les indications ; en cas d\'écart, l\'application propose de '
          'recalculer.',
    ],
    warning:
        'Si tous les passages sont bloqués, ou si vous êtes déjà à destination, '
        'aucun itinéraire n\'est possible : la Route Safe vous le signale '
        'explicitement au lieu de vous guider.',
  ),
  TutorialEntry(
    category: TutorialCategory.navigation,
    feature: 'Itinéraires alternatifs',
    description:
        'Jusqu\'à 3 variantes sont proposées pour une même destination. '
        'Choisissez celle qui vous convient selon la distance, la durée et le '
        'niveau de risque estimé.',
    steps: [
      'Après le calcul, appuyez sur « Voir les routes alternatives ».',
      'Comparez les propositions : la variante conseillée porte la mention '
          '« Recommandé ».',
      'Appuyez sur « Accepter » pour suivre celle que vous avez choisie.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.navigation,
    feature: 'Modes de déplacement',
    description:
        'StreetPhare propose trois modes : piéton, voiture et transports en '
        'commun. Le mode choisi change le calcul d\'itinéraire et les '
        'informations affichées (arrêts, lignes, correspondances).',
    steps: [
      'Paramètres › Carte & itinéraires › Mode de déplacement.',
      'Sélectionnez Piéton, Voiture ou Transports.',
      'Relancez le calcul de l\'itinéraire pour appliquer le nouveau mode.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.navigation,
    feature: 'Alertes transports en commun',
    description: 'En navigation en transports, l\'application prévient à '
        'l\'avant-dernier arrêt qu\'il faut descendre au suivant, puis à '
        'l\'approche de l\'arrivée.',
    steps: [
      'Activez le mode Transports et lancez un itinéraire en transports.',
      'Gardez l\'application ouverte, ou autorisez les notifications, pendant '
          'le trajet.',
      'Pour couper le son : Paramètres › Alertes & autonomie › Alertes '
          'transports en commun (la vibration et le message restent actifs).',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.navigation,
    feature: 'Cartes hors-ligne et cache',
    description:
        'Les tuiles de la carte sont conservées localement pour économiser les '
        'données mobiles. La durée de rétention est réglable et le cache peut '
        'être vidé à tout moment.',
    steps: [
      'Paramètres › Carte & itinéraires › Cache des tuiles cartographiques.',
      'Réglez la durée de rétention, ou appuyez sur « Forcer la mise à jour '
          'des cartes ».',
      'Pour libérer de l\'espace, effacez le cache : les tuiles seront '
          'rechargées au prochain affichage.',
    ],
  ),

  // ══════════════════════════════════════════════════════════════════════════
  // ALERTES & SIGNALEMENTS
  // ══════════════════════════════════════════════════════════════════════════

  TutorialEntry(
    category: TutorialCategory.alertes,
    feature: 'Signaler un danger',
    description:
        'Vous signalez ce que vous avez sous les yeux : barrages, zones '
        'filtrées, nasses, autopompes, gaz lacrymogènes, policiers, dangers '
        'divers, groupes casseurs ou Zone Safe. Le signalement est partagé avec '
        'les participants proches.',
    steps: [
      'Appuyez sur le bouton de signalement, puis choisissez le type de danger.',
      'Faites glisser l\'icône sur le lieu exact : elle doit rester dans le '
          'cercle de 50 m autour de vous.',
      'Appuyez sur « Confirmer le signalement ».',
    ],
    warning:
        'Un point placé à plus de 50 m de votre position est refusé : cette '
        'limite garantit que vous avez réellement la zone en vue. Ne signalez '
        'jamais un danger que vous n\'avez pas constaté.',
  ),
  TutorialEntry(
    category: TutorialCategory.alertes,
    feature: 'Confirmation collective (3 votes)',
    description:
        'Un signalement devient visible sur la carte de tous dès qu\'il est '
        'confirmé par au moins 3 participants. Ce seuil limite les fausses '
        'alertes et renforce la fiabilité de l\'information.',
    steps: [
      'Quand l\'application vous sollicite, répondez Oui si le danger est '
          'toujours présent, Non sinon (la carte se centre sur le point).',
      'Pour ne plus être sollicité : Paramètres › Alertes & autonomie › '
          'Demandes de confirmation (vous restez alors simple récepteur).',
    ],
    warning:
        'Ne confirmez pas un danger sans l\'avoir constaté : une confirmation '
        'erronée fait apparaître une fausse zone à risque sur la carte de tout '
        'le monde.',
  ),
  TutorialEntry(
    category: TutorialCategory.alertes,
    feature: 'Expiration automatique',
    description:
        'Les alertes ont une durée de vie limitée : une alerte non reconfirmée '
        'disparaît d\'elle-même de la carte pour que l\'information reste '
        'actuelle.',
    steps: [
      'Rien à faire : l\'alerte s\'efface à son expiration.',
      'Si le danger est toujours là, signalez-le à nouveau après expiration.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.alertes,
    feature: 'Filtres d\'évitement (Route Safe)',
    description:
        'Vous décidez quels types de dangers l\'itinéraire doit absolument '
        'contourner. Les autres types restent signalés sur la carte, mais '
        'l\'itinéraire peut les frôler si nécessaire.',
    steps: [
      'Paramètres › Carte & itinéraires › Filtres d\'évitement (Route Safe).',
      'Cochez les catégories à éviter : barrages, nasses, contrôles, '
          'accidents/autopompes, rassemblements, autres.',
      'Recalculez l\'itinéraire pour appliquer les filtres.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.alertes,
    feature: 'Filtre de notifications',
    description:
        'Vous choisissez ce qui déclenche une notification : toutes les '
        'alertes, les dangers proches confirmés (au moins 3 votes et moins de '
        '100 m) ou les changements de point imminents (moins de 3 minutes).',
    steps: [
      'Paramètres › Alertes & autonomie › Filtre de notifications.',
      'Sélectionnez le niveau de détail souhaité.',
    ],
    warning:
        '« Toutes les alertes » notifie chaque micro-événement du réseau : en '
        'grande manifestation, cela peut vider la batterie et saturer l\'écran '
        'de notifications.',
  ),

  // ══════════════════════════════════════════════════════════════════════════
  // SÉCURITÉ
  // ══════════════════════════════════════════════════════════════════════════

  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Contacts d\'urgence (à faire en premier)',
    description:
        'Les contacts d\'urgence sont les personnes qui recevront un SMS '
        'contenant votre position GPS lorsque vous activerez PANIC. Ils se '
        'configurent une fois, avant d\'en avoir besoin.',
    steps: [
      'Paramètres › Urgence & sécurité › Contacts d\'urgence (PANIC).',
      'Appuyez sur « Ajouter un contact » : indiquez un nom (ex. « Maman », '
          '« Samu 112 ») et un numéro de téléphone.',
      'Répétez l\'opération pour chaque personne de confiance, puis vérifiez '
          'la liste.',
    ],
    warning:
        'Sans aucun contact enregistré, le bouton PANIC ne peut envoyer aucun '
        'SMS : l\'application vous renvoie alors vers ce réglage.',
  ),
  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Bouton PANIC',
    description:
        'En situation d\'urgence, le bouton PANIC envoie votre position GPS '
        'par SMS aux contacts d\'urgence configurés, pour qu\'ils sachent où '
        'vous êtes et puissent agir.',
    steps: [
      'Appuyez sur « PANIC », en bas de la carte.',
      'Vérifiez la liste des contacts affichée dans la fenêtre de '
          'confirmation.',
      'Appuyez sur « ACTIVER » : le SMS de position est préparé pour chaque '
          'contact.',
      'Si l\'application de SMS ne s\'ouvre pas toute seule, le message est '
          'copié dans le presse-papiers : collez-le dans un SMS.',
    ],
    warning:
        'Chaque activation envoie réellement un ou plusieurs SMS. N\'utilisez '
        'PANIC qu\'en cas de danger ou de détresse réelle ; en l\'absence de '
        'position GPS, le message indique « position GPS indisponible ».',
  ),
  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Alerte Panic collective',
    description:
        'Quand plusieurs appareils proches déclenchent PANIC en même temps, '
        'StreetPhare crée automatiquement un point « Tension importante » au '
        'centre de ces signaux et prévient les participants.',
    steps: [
      'Rien à paramétrer : l\'alerte est déclenchée automatiquement.',
      'À la réception, choisissez « Voir sur la carte » pour situer le point, '
          'ou « Ignorer ».',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Appeler un street-medic',
    description:
        'Un poste de secours (street-medic) peut être alerté depuis la carte : '
        'il reçoit votre position et peut venir à votre rencontre.',
    steps: [
      'Appuyez sur « Appeler un street-medic », en bas de la carte.',
      'Lisez l\'avertissement, puis confirmez l\'appel.',
      'Gardez votre téléphone à portée ; si l\'aide n\'est plus nécessaire, '
          'appuyez sur « Annuler l\'appel ».',
    ],
    warning:
        'Un appel inutile mobilise un secouriste pour rien et peut retarder une '
        'vraie intervention : annulez dès que vous n\'avez plus besoin d\'aide.',
  ),
  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Zone Safe et centre de soins',
    description:
        'Les zones de repli, les centres de soins et les postes de secours '
        'déclarés pour l\'événement apparaissent sur la carte. La Route Safe '
        'peut vous y conduire, même si vous ne connaissez pas le quartier.',
    steps: [
      'Ouvrez « Itinéraire », puis choisissez « Vers la Zone Safe / centre de '
          'soins le plus proche ».',
      'Ou faites un appui long de 3 secondes sur le marqueur d\'une zone de '
          'repli ou d\'un centre de soins pour lancer l\'itinéraire '
          'directement.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Effacement d\'urgence',
    description:
        'En cas d\'arrestation ou de saisie de l\'appareil, cette action efface '
        'immédiatement vos contacts d\'urgence, votre groupe de confiance '
        '(amis, positions, photos), vos messages, vos alertes et le journal '
        'local.',
    steps: [
      'Paramètres › Urgence & sécurité › Effacement d\'urgence.',
      'Lisez l\'avertissement, appuyez sur « EFFACER MAINTENANT » et confirmez.',
      'Fermez puis relancez l\'application : elle repart avec une nouvelle '
          'identité.',
    ],
    warning:
        'L\'effacement est irréversible : les données supprimées ne peuvent pas '
        'être restaurées. Faites-le seulement si la situation l\'exige.',
  ),
  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Confidentialité et identité',
    description:
        'StreetPhare ne collecte ni ne transmet aucune donnée personnelle : pas '
        'de compte, pas de publicité, pas de traçage. Votre identité sur le '
        'réseau est temporaire et renouvelée régulièrement.',
    steps: [
      'Consultez « Mon identifiant » (Paramètres › Application & aide) pour '
          'voir l\'identifiant de cet appareil.',
      'Ne le communiquez qu\'à des personnes de confiance (il sert à vous '
          'ajouter à un groupe de confiance).',
    ],
  ),

  // ══════════════════════════════════════════════════════════════════════════
  // COORDINATION
  // ══════════════════════════════════════════════════════════════════════════

  TutorialEntry(
    category: TutorialCategory.coordination,
    feature: 'Réseau de proximité',
    description: 'L\'application échange des informations avec les appareils à '
        'proximité, même sans connexion internet. Plus les participants sont '
        'nombreux et proches, plus le réseau est robuste.',
    steps: [
      'Laissez le Wi-Fi et le Bluetooth activés, même sans réseau : ils '
          'servent aux échanges de proximité.',
      'Vérifiez le nombre d\'« Appareils proches » affiché sur la carte.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.coordination,
    feature: 'Fonctionnement hors-ligne',
    description:
        'En cas de coupure réseau ou de saturation mobile, l\'application '
        'continue de fonctionner grâce aux échanges directs entre appareils '
        'proches. Aucune infrastructure centrale n\'est requise.',
    steps: [
      'Continuez à consulter la carte et à signaler normalement.',
      'Les informations circulent de proche en proche : elles vous parviennent '
          'dès qu\'un appareil relais est à portée.',
    ],
    warning: 'Hors ligne, vous ne voyez que ce qui se passe autour de vous : '
        'rapprochez-vous du groupe pour retrouver une vue d\'ensemble.',
  ),
  TutorialEntry(
    category: TutorialCategory.coordination,
    feature: 'Groupe de confiance',
    description:
        'Le groupe de confiance permet de suivre la position de vos amis '
        'proches et de partager la vôtre, avec leur accord. L\'écran affiche '
        'l\'identifiant fixe de votre appareil, à transmettre de vive voix.',
    steps: [
      'Paramètres › Messagerie & confiance › Groupe de confiance.',
      'Activez le partage de position, puis ajoutez un ami avec son '
          'identifiant fixe et un alias (le nom que vous voulez voir).',
      'Chaque demande de suivi doit être acceptée par la personne concernée.',
    ],
    warning:
        'Vous pouvez couper le partage à tout moment : une fois arrêté par '
        'vous, il ne redémarre jamais tout seul.',
  ),
  TutorialEntry(
    category: TutorialCategory.coordination,
    feature: 'Messagerie décentralisée',
    description:
        'La messagerie transporte vos messages par le réseau de proximité, '
        'sans serveur central. Les échanges ont lieu dans un espace public : '
        'les messages ne sont pas chiffrés.',
    steps: [
      'Ouvrez « Messagerie » depuis l\'écran principal.',
      'Choisissez le fil, écrivez votre message, envoyez-le.',
      'Appui long sur une bulle : « Bloquer cet utilisateur », « Créer une '
          'discussion temporaire » (30 minutes) ou « Ajouter à une discussion ».',
    ],
    warning: 'N\'écrivez jamais dans la messagerie une information qui vous '
        'identifierait (nom, adresse, photo, numéro) : l\'espace est public et '
        'non chiffré.',
  ),
  TutorialEntry(
    category: TutorialCategory.coordination,
    feature: 'Filtre des messages et utilisateurs bloqués',
    description:
        'Vous pouvez limiter les messages reçus (tous, proches dans un rayon de '
        '300 m, administrateurs de l\'événement, alertes critiques) et bloquer '
        'un expéditeur indésirable.',
    steps: [
      'Paramètres › Messagerie & confiance › Filtre des messages : choisissez '
          'la portée souhaitée.',
      'Pour bloquer quelqu\'un : appui long sur sa bulle › « Bloquer cet '
          'utilisateur ».',
      'La liste des personnes bloquées se gère dans Paramètres › Messagerie & '
          'confiance › Utilisateurs bloqués (« Débloquer »).',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.coordination,
    feature: 'Étapes juste-à-temps',
    description: 'Les points de rassemblement d\'un événement sont révélés '
        'progressivement, selon l\'avancement du parcours. Une étape disparaît '
        'dès qu\'elle est franchie ou expirée.',
    steps: [
      'Repérez la mention « Étape n/N active » sur la carte de l\'événement.',
      'Rendez-vous au point actif : il s\'efface automatiquement quand vous '
          'êtes à moins de 30 m, ou 5 minutes après son heure prévue.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.coordination,
    feature: 'Partager l\'application',
    description:
        'Vous pouvez transmettre l\'application à quelqu\'un qui n\'a pas de '
        'connexion, sans passer par un magasin d\'applications.',
    steps: [
      'Paramètres › Application & aide › Partager l\'APK.',
      'Choisissez le moyen de transfert (Bluetooth, câble, partage de '
          'fichiers…) et envoyez le fichier.',
    ],
  ),

  // ══════════════════════════════════════════════════════════════════════════
  // RÉGLAGES
  // ══════════════════════════════════════════════════════════════════════════

  TutorialEntry(
    category: TutorialCategory.configuration,
    feature: 'Mode Économe',
    description:
        'Active un fonctionnement réduit pour préserver la batterie lors des '
        'longues journées : les mises à jour sont moins fréquentes, mais '
        'l\'essentiel reste opérationnel.',
    steps: [
      'Paramètres › Alertes & autonomie › Mode Économe.',
      'Activez-le : l\'état affiché confirme « Scans réduits, carte '
          'suspendue ».',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.configuration,
    feature: 'Alertes en arrière-plan',
    description:
        'Une surveillance en arrière-plan permet de recevoir les alertes même '
        'quand l\'application est en veille, avec une notification permanente '
        '« StreetPhare actif ».',
    steps: [
      'Paramètres › Alertes & autonomie › Service arrière-plan.',
      'Activez « Activer la surveillance » et acceptez la notification '
          'permanente.',
      'Autorisez l\'application à fonctionner en arrière-plan dans les '
          'réglages Android, sinon le système l\'arrêtera.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.configuration,
    feature: 'Canaux de notifications Android',
    description:
        'Android classe les notifications de StreetPhare en quatre canaux : '
        'alertes terrain, événements & trajets, alertes Panic collectives et '
        'messages.',
    steps: [
      'Paramètres › Alertes & autonomie › Notifications Android par canal.',
      'Choisissez le canal à régler, ou ouvrez les réglages Android pour '
          'couper ou ajuster sons et vibrations.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.configuration,
    feature: 'Mode Malvoyant',
    description:
        'Active de très grands caractères, retire le titre sur la carte et '
        'réorganise le menu de signalement en deux colonnes de grands boutons '
        'tactiles.',
    steps: [
      'Paramètres › Apparence & accessibilité › Mode Malvoyant.',
      'Activez-le : il s\'active aussi automatiquement si TalkBack ou '
          'VoiceOver est détecté.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.configuration,
    feature: 'Apparence : thème, skin et langue',
    description:
        'Le thème (système, clair, sombre), le style visuel (« Par défaut » ou '
        '« Mars Attacks ») et la langue de l\'interface se règlent séparément. '
        'La langue peut être changée en temps réel.',
    steps: [
      'Paramètres › Apparence & accessibilité.',
      'Choisissez « Thème de l\'application », « Skin / Apparence » ou « Choix '
          'de la langue ».',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.configuration,
    feature: 'Mon identifiant',
    description:
        'Affiche l\'identifiant de cet appareil sur le réseau. Il sert à vous '
        'ajouter au groupe de confiance d\'un ami ou à être reconnu d\'un '
        'événement à l\'autre.',
    steps: [
      'Paramètres › Application & aide › Mon identifiant.',
      'Copiez-le ou partagez-le avec la personne concernée.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.configuration,
    feature: 'Signaler un bug ou une suggestion',
    description:
        'Un formulaire envoie un rapport technique à l\'équipe de développement '
        ': titre, description, catégorie et version de l\'application. Aucune '
        'donnée personnelle n\'est transmise.',
    steps: [
      'Bouton « Bug » en bas à gauche de la carte, ou Paramètres › Application '
          '& aide › Signaler un bug.',
      'Décrivez précisément : ce que vous faisiez, ce qui devait se passer, ce '
          'qui s\'est passé, puis envoyez.',
    ],
  ),

  // ══════════════════════════════════════════════════════════════════════════
  // DÉPANNAGE
  // ══════════════════════════════════════════════════════════════════════════

  TutorialEntry(
    category: TutorialCategory.depannage,
    feature: 'Position GPS imprécise',
    description:
        'Quand la précision de la position est mauvaise, un badge le signale : '
        'l\'itinéraire et les alertes peuvent alors être erronés.',
    steps: [
      'Sortez à découvert (les bâtiments dégradent le signal) et attendez la '
          'reprise d\'une position précise.',
      'Vérifiez que le GPS est activé et que l\'application y a accès.',
    ],
    warning:
        'Ne vous fiez pas à la navigation tant que le badge « GPS imprécis » '
        'est affiché.',
  ),
  TutorialEntry(
    category: TutorialCategory.depannage,
    feature: 'Hors itinéraire',
    description:
        'Si vous quittez l\'itinéraire calculé, l\'application vous propose de '
        'recalculer un trajet depuis votre nouvelle position.',
    steps: [
      'Dans la fenêtre « Hors itinéraire », appuyez sur « Recalculer ».',
      'Appuyez sur « Non » pour continuer à pied sans recalcul.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.depannage,
    feature: 'Réseau indisponible',
    description:
        'Sans serveur joignable et sans appareil à proximité, l\'application ne '
        'peut plus échanger de données : elle l\'annonce par une bannière '
        'd\'isolement.',
    steps: [
      'Rapprochez-vous d\'autres participants pour rétablir les échanges de '
          'proximité.',
      'Rétablissez une connexion internet si possible, puis vérifiez l\'état '
          'réseau affiché en haut de la carte.',
    ],
    warning:
        'Tant que le réseau est indisponible, aucun signalement ni message ne '
        'part : pour alerter les secours, utilisez le téléphone (112).',
  ),
  TutorialEntry(
    category: TutorialCategory.depannage,
    feature: 'Mise à jour obligatoire',
    description:
        'Une version trop ancienne peut être bloquée au démarrage par un '
        'message qui invite à mettre à jour, afin d\'éviter des comportements '
        'erronés ou dangereux.',
    steps: [
      'Appuyez sur « Mettre à jour ».',
      'Installez la nouvelle version depuis la page de publication, puis '
          'relancez l\'application.',
    ],
  ),
];

// ════════════════════════════════════════════════════════════════════════════
// SECTION SPÉCIALE — STREET-MEDIC (masquée par défaut)
//
// Ces entrées NE sont PAS affichées par défaut. Elles sont injectées dans le
// manuel uniquement lorsque l'application a reçu le statut street-medic
// (voir `StreetMedicService.isAuthorized`). Elles décrivent le poste de
// secours vu de l'intérieur.
// ════════════════════════════════════════════════════════════════════════════

const List<TutorialEntry> kStreetMedicTutorialEntries = [
  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Devenir street-medic',
    description:
        'Le statut de street-medic (poste de secours) se demande depuis les '
        'Paramètres ; il est accordé par un administrateur de l\'événement.',
    steps: [
      'Paramètres › Urgence & sécurité › Street-medic › « Devenir '
          'street-medic ».',
      'Ajoutez un message de contact (optionnel) et envoyez la demande.',
      'Attendez l\'autorisation : la section affiche « Demande envoyée », puis '
          '« Street-medic autorisé ».',
    ],
    warning: 'La demande ne peut pas être envoyée hors ligne : rétablissez une '
        'connexion avant de valider.',
  ),
  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Mode street-medic',
    description:
        'Votre appareil est déclaré poste de secours : les autres participants '
        'vous voient sur la carte avec une croix blanche sur fond rouge.',
    steps: [
      'Vérifiez que la section Street-medic affiche « Street-medic autorisé ».',
      'Activez le partage de position : sans lui, aucune mission ne peut vous '
          'être attribuée.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.securite,
    feature: 'Partage de position (street-medic)',
    description:
        'Tant que le partage est actif, votre position est transmise au réseau '
        'pour que les personnes en difficulté puissent vous situer. Un '
        'indicateur « tracé » s\'affiche sur l\'écran d\'accueil.',
    steps: [
      'Basculez le bouton « Partager ma position » en haut de la carte.',
      'Coupez-le dès la fin de votre service : le partage s\'arrête aussi '
          'automatiquement à la fin de l\'événement.',
    ],
  ),
  TutorialEntry(
    category: TutorialCategory.coordination,
    feature: 'Missions d\'intervention',
    description:
        'Quand un participant appelle à l\'aide, le street-medic le plus proche '
        'est alerté. S\'il accepte, il suit la position de la personne jusqu\'à '
        'la fin de l\'intervention.',
    steps: [
      'À la réception de la mission, lisez la distance et la position, puis '
          'acceptez ou refusez.',
      'Suivez la position de la personne, ou lancez la Route Safe vers elle.',
      'Une fois sur place, marquez l\'intervention comme terminée.',
    ],
    warning:
        'Refusez la mission si vous n\'êtes pas en mesure d\'intervenir : un '
        'autre street-medic pourra être alerté plus vite.',
  ),
];
