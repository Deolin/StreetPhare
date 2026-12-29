/**
 * StreetPhare — Internationalisation légère (i18n)
 * ================================================
 * Charge les traductions FR/EN/NL/DE et les applique au DOM.
 * Préserve la langue choisie dans localStorage.
 *
 * Usage HTML :
 *   <span data-i18n="hero.pill">Open Source · Gratuit · Sans traçage</span>
 *   <span data-i18n="hero.stat1_val">100%</span>
 *
 * Stratégie de chargement :
 *   - Protocole file:// → dictionnaires inline (pas de fetch, pas de CORS)
 *   - Protocole http(s) → fetch() avec fallback inline en cas d'échec
 */

(function () {
  "use strict";

  const SUPPORTED_LANGS = ["fr", "en", "nl", "de"];
  const STORAGE_KEY = "streetphare_lang";
  const DATA_ATTR = "data-i18n";

  // ════════════════════════════════════════════════════════════════
  //  DICTIONNAIRES INLINE (fallback pour file:// et échec fetch)
  // ════════════════════════════════════════════════════════════════

  var INLINE = {};
  INLINE["fr"] = {
    lang: "fr",
    lang_name: "Français",
    nav: {
      why: "Pourquoi",
      features: "Fonctionnalités",
      download: "Télécharger",
      legal: "Légal",
      credits: "Crédits",
      download_free: "⬇ Télécharger gratuitement",
    },
    hero: {
      pill: "Open Source · Gratuit · Sans traçage",
      title: 'Votre <span class="grad">balise de sécurité</span> en événement',
      sub: "StreetPhare sécurise vos trajets lors des rassemblements grâce à un réseau décentralisé pair-à-pair (P2P), des signalements communautaires en temps réel et une navigation intelligente vers les zones sûres — sans serveur central, sans publicité, sans traçage commercial.",
      cta_download: "⬇ Télécharger maintenant",
      cta_github: "⭐ GitHub",
      stat1_val: "100%",
      stat1_lbl: "Gratuit & sans pub",
      stat2_val: "0",
      stat2_lbl: "Données vendues",
      stat3_val: "P2P",
      stat3_lbl: "Réseau décentralisé",
      phone_status1: "🟢 Hive actif",
      phone_status1b: "3 pairs · BLE",
      phone_status2: "✓ Zone safe",
      phone_status2b: "Route calculée",
      phone_map_label: "Carte OpenStreetMap",
    },
    why: {
      tag: "Le pourquoi",
      title: "Conçu pour vous protéger,<br>pas pour vous surveiller",
      lead: "En rassemblement public, l'information circule mal, les réseaux mobiles saturent et les forces de l'ordre peuvent bloquer les accès. StreetPhare répond à ces réalités de terrain.",
      cards: [
        {
          icon: "📡",
          title: "Réseau pair-à-pair décentralisé",
          desc: "Même sans connexion internet, StreetPhare maintient un réseau maillé local via Bluetooth Low Energy (BLE) entre les participants. Aucun serveur central n'est requis pour fonctionner.",
        },
        {
          icon: "🔐",
          title: "Vie privée par conception",
          desc: "Aucun compte, aucune inscription. Les identifiants sont éphémères et rotatifs. Zéro donnée personnelle collectée ou transmise. Chiffrement de bout en bout. Aucun traçage commercial. Jamais.",
        },
        {
          icon: "🗺️",
          title: "Cartes hors-ligne OpenStreetMap",
          desc: "Les cartes OSM sont embarquées localement. La navigation fonctionne intégralement sans réseau : calcul de route vers les zones sûres, centres de soins, sorties de secours.",
        },
        {
          icon: "🚨",
          title: "Signalements communautaires",
          desc: "Signalez et recevez en temps réel : barrages, nassages, zones dangereuses, centres de soins. Chaque signalement est validé par consensus (≥3 confirmations) avant d'être visible de tous.",
        },
        {
          icon: "🆘",
          title: "Bouton Panic collectif",
          desc: "En cas d'urgence collective, déclenchez un signal d'alerte propagé instantanément à tous les participants à proximité via le maillage P2P, même sans connexion internet.",
        },
        {
          icon: "⚡",
          title: "100% gratuit, pour toujours",
          desc: "Aucune publicité. Aucun achat intégré. Aucun abonnement. Aucune monétisation de vos données. StreetPhare est un outil militant open source sous licence GPLv3.",
        },
      ],
    },
    features: {
      tag: "Fonctionnalités",
      title: "Tout ce dont vous avez besoin,<br>sur le terrain",
      screenshot_label: "📸 Capture d'écran app",
      items: [
        {
          pill: "Carte & Navigation",
          title: "Navigation intelligente vers la sécurité",
          desc: "La carte affiche en temps réel les signalements de danger validés par la communauté, tracés sur fond OpenStreetMap avec un thème sombre optimisé pour une lecture parfaite même en plein soleil.",
          img_title: "Carte interactive en temps réel",
          img_desc:
            "Visualisez votre position, les alertes communautaires, la route sûre et les zones safe directement sur la carte OSM sombre haute-visibilité.",
          points: [
            "Route Safe calculée et affichée avec flèches directionnelles",
            "Destination prioritaire : Zone Safe / Centre de soins le plus proche",
            "Thème sombre haute-visibilité (lisible en extérieur)",
            "Fonctionne hors-ligne avec cartes OSM embarquées",
            "Boussole et GPS optimisés (seuil 5m pour masquer les oscillations)",
          ],
        },
        {
          pill: "Communication",
          title: "Messagerie décentralisée Hive",
          desc: "Communiquez avec les autres participants via un système de messagerie pair-à-pair chiffré de bout en bout. Les messages sont propagés sur le maillage BLE local sans passer par aucun serveur.",
          img_title: "Messagerie Hive P2P",
          img_desc:
            "Échangez des messages chiffrés avec les participants à proximité, même sans connexion internet, via le maillage Bluetooth.",
          points: [
            "Chiffrement de bout en bout (AES-256 + signature)",
            "Fonctionne sans connexion internet (BLE mesh)",
            "Identifiants éphémères automatiquement rotatifs",
            "Système de blocs & signalement de contenu indésirable",
            "Compteur de pairs actifs (fenêtre glissante 5 minutes)",
          ],
        },
        {
          pill: "Événements",
          title: "Suivi de trajet de rassemblement public",
          desc: "Chargez un événement via QR Code et suivez le cortège en temps réel. Les waypoints sont révélés progressivement pour des raisons de sécurité opérationnelle. Les zones safe, sorties de secours et centres de soins sont affichés directement sur la carte.",
          img_title: "Suivi de rassemblement public",
          img_desc:
            "Suivez le point de rassemblement en temps réel, les waypoints révélés progressivement et les zones de rassemblement sécurisées.",
          points: [
            "Chargement via QR Code sécurisé",
            "Waypoints révélés progressivement",
            "Zones safe, sorties de secours, street-médics sur la carte",
            "Suivi verrouillé si aucun événement chargé (protection)",
            "Mode autonome si serveurs inaccessibles (Hive pur)",
          ],
        },
      ],
    },
    download: {
      tag: "Téléchargement",
      badge: "✅ Gratuit — Aucune publicité — Aucun traçage",
      title: "Téléchargez StreetPhare<br>sur votre plateforme",
      sub: "Disponible sur Android et Windows Desktop. iOS bientôt disponible. Entièrement gratuit, sans abonnement, sans achat intégré, pour toujours.",
      pledge_title: "🔒 Notre engagement de transparence",
      pledge_items: [
        "Aucune publicité, jamais",
        "Aucun achat intégré",
        "Aucun traçage commercial",
        "Aucune donnée personnelle collectée",
        "Aucun compte requis",
        "Code source 100% ouvert (GPLv3)",
        "Auditable par quiconque",
        "Fonctionne sans serveur (P2P)",
      ],
      android_req: "Android 7.0+ (API 24+)",
      ios_req: "iOS 13+ (iPhone & iPad)",
      windows_req: "Windows 10/11 (64-bit)",
      web_req: "Non hébergée publiquement — compilation locale (flutter build web)",
      btn_download: "⬇ Télécharger",
      btn_web: "📖 Instructions de build",
      btn_coming_soon: "🚧 Prochainement",
      note: "Les binaires sont compilés depuis le code source public. Vous pouvez également compiler l'application vous-même depuis GitHub en suivant les instructions d'installation.",
    },
    legal: {
      tag: "Légal & Sources",
      title: "Transparence totale",
      lead: "StreetPhare est un projet open source militant. Tout le code, la documentation et les politiques sont publics et auditables.",
      cards: [
        {
          icon: "🔐",
          title: "Politique de confidentialité",
          desc: "Aucune donnée personnelle collectée. Aucun serveur de tracking. Les identifiants sont éphémères et rotatifs. Aucune télémétrie commerciale.",
          link: "Lire la politique →",
          href: "privacy.html",
        },
        {
          icon: "⚖️",
          title: "Licence GPLv3",
          desc: "StreetPhare est distribué sous licence GNU General Public License v3. Vous êtes libre d'utiliser, étudier, modifier et redistribuer le code.",
          link: "Voir la licence →",
          href: "https://github.com/Deolin/StreetPhare/blob/main/LICENSE",
        },
        {
          icon: "📂",
          title: "Code source",
          desc: "L'intégralité du code Flutter, des serveurs Node.js et de la documentation technique est disponible publiquement sur GitHub.",
          link: "Voir sur GitHub →",
          href: "https://github.com/Deolin/StreetPhare",
        },
        {
          icon: "📖",
          title: "Documentation technique",
          desc: "Architecture P2P, protocole Hive, guide d'installation des serveurs, API et documentation développeur complète.",
          link: "Lire la documentation →",
          href: "https://github.com/Deolin/StreetPhare/blob/main/README.md",
        },
        {
          icon: "👤",
          title: "À propos du projet",
          desc: "StreetPhare est né du besoin concret de sécuriser les trajets lors des grands événements. C'est un outil pour les participants aux rassemblements publics, par les participants.",
          link: "En savoir plus →",
          href: "about.html",
        },
        {
          icon: "🐛",
          title: "Signaler un bug",
          desc: "Trouvé un problème ? Signalez-le directement via l'application (bouton Bug Report) ou ouvrez une issue sur GitHub. Toute contribution est bienvenue.",
          link: "Ouvrir une issue →",
          href: "https://github.com/Deolin/StreetPhare/issues",
        },
      ],
    },
    credits: {
      tag: "Remerciements & Crédits",
      title: "StreetPhare existe grâce<br>à ces projets",
      lead: "StreetPhare repose sur des bibliothèques open source remarquables. Voici les remerciements et crédits explicites à leurs auteurs.",
      box_title: "📦 Bibliothèques et frameworks utilisés",
      libraries: [
        {
          name: "Flutter & Dart SDK",
          desc: "Framework UI multiplateforme (Google). Base de l'application mobile et desktop.",
          license: "BSD-3-Clause",
        },
        {
          name: "flutter_map",
          desc: "Cartographie interactive pour Flutter. Affichage des tuiles OSM et des couches de données.",
          license: "MIT",
        },
        {
          name: "GraphHopper Core 7.0",
          desc: "Moteur de routage piéton embarqué (Android, hors-ligne). Calcul de la Route Safe à partir des données OpenStreetMap.",
          license: "Apache-2.0",
        },
        {
          name: "flutter_reactive_ble",
          desc: "Bibliothèque BLE réactive pour Flutter. Communication Bluetooth Low Energy du maillage P2P.",
          license: "MIT",
        },
        {
          name: "Hive CE (hive_ce)",
          desc: "Base de données locale légère et rapide pour Flutter. Stockage des alertes, préférences et messages.",
          license: "Apache-2.0",
        },
        {
          name: "geolocator",
          desc: "Accès au GPS et à la géolocalisation multiplateforme. Position en temps réel et calcul de distance.",
          license: "MIT",
        },
        {
          name: "latlong2",
          desc: "Calculs géodésiques (distances, bearings, conversions). Utilisé pour la navigation et les géofences.",
          license: "MIT",
        },
        {
          name: "cryptography",
          desc: "Chiffrement AES-256, signatures Ed25519 et dérivation de clés. Sécurité des messages et alertes Hive.",
          license: "BSD-3-Clause",
        },
        {
          name: "Node.js + Express",
          desc: "Serveurs de relais chiffrés (Port 3000/3001) et tableau de bord d'administration web.",
          license: "MIT",
        },
        {
          name: "OpenStreetMap contributors",
          desc: "Données cartographiques mondiales libres et collaboratives. Tuiles servies par le serveur StreetPhare, avec repli sur les tuiles OpenStreetMap.",
          license: "ODbL 1.0",
        },
        {
          name: "OsmAnd",
          desc: "Application de navigation open source, sollicitée si elle est installée sur l'appareil (moteur de routage alternatif). Projet indépendant, non affilié à StreetPhare.",
          license: "GPLv3",
        },
      ],
      authors:
        '<strong style="color:var(--text)">Auteurs du projet StreetPhare</strong><br>Développé avec ❤️ par la communauté contributrice. Projet initié en 2026 comme outil militant open source.<br>Contributions bienvenues via <a href="https://github.com/Deolin/StreetPhare" target="_blank" rel="noopener">GitHub</a>.',
    },
    footer: {
      links: {
        why: "Pourquoi",
        features: "Fonctionnalités",
        download: "Télécharger",
        privacy: "Confidentialité",
        license: "GPLv3",
        github: "GitHub",
      },
      copy: '© 2026 StreetPhare Contributors · Distribué sous licence <a href="https://github.com/Deolin/StreetPhare/blob/main/LICENSE" target="_blank" rel="noopener">GNU GPLv3</a> · Aucune publicité · Aucune donnée vendue · <a href="https://github.com/Deolin/StreetPhare" target="_blank" rel="noopener">Code source ouvert</a>',
    },
  };

  INLINE["en"] = {
    lang: "en",
    lang_name: "English",
    nav: {
      why: "Why",
      features: "Features",
      download: "Download",
      legal: "Legal",
      credits: "Credits",
      download_free: "⬇ Download Free",
    },
    hero: {
      pill: "Open Source · Free · No Tracking",
      title: 'Your <span class="grad">safety beacon</span> at events',
      sub: "StreetPhare secures your journeys during gatherings through a decentralized peer-to-peer (P2P) network, real-time community reporting, and intelligent navigation to safe zones — no central server, no ads, no commercial tracking.",
      cta_download: "⬇ Download Now",
      cta_github: "⭐ GitHub",
      stat1_val: "100%",
      stat1_lbl: "Free & Ad-Free",
      stat2_val: "0",
      stat2_lbl: "Data Sold",
      stat3_val: "P2P",
      stat3_lbl: "Decentralized Network",
      phone_status1: "🟢 Hive Active",
      phone_status1b: "3 peers · BLE",
      phone_status2: "✓ Safe Zone",
      phone_status2b: "Route Calculated",
      phone_map_label: "OpenStreetMap",
    },
    why: {
      tag: "The Why",
      title: "Built to protect you,<br>not to surveil you",
      lead: "During public gatherings, information flows poorly, mobile networks get congested, and law enforcement may block access points. StreetPhare addresses these on-the-ground realities.",
      cards: [
        {
          icon: "📡",
          title: "Decentralized Peer-to-Peer Network",
          desc: "Even without internet, StreetPhare maintains a local mesh network via Bluetooth Low Energy (BLE) between participants. No central server required to operate.",
        },
        {
          icon: "🔐",
          title: "Privacy by Design",
          desc: "No account, no registration. Identifiers are ephemeral and rotating. Zero personal data collected or transmitted. End-to-end encryption. No commercial tracking. Ever.",
        },
        {
          icon: "🗺️",
          title: "Offline OpenStreetMap Maps",
          desc: "OSM maps are locally embedded. Navigation works entirely offline: route calculation to safe zones, medical centers, emergency exits.",
        },
        {
          icon: "🚨",
          title: "Community Reporting",
          desc: "Report and receive in real-time: roadblocks, kettling, danger zones, medical centers. Each report is validated by consensus (≥3 confirmations) before being visible to all.",
        },
        {
          icon: "🆘",
          title: "Collective Panic Button",
          desc: "In case of collective emergency, trigger an alert signal instantly propagated to all nearby participants via the P2P mesh, even without internet.",
        },
        {
          icon: "⚡",
          title: "100% Free, Forever",
          desc: "No ads. No in-app purchases. No subscriptions. No monetization of your data. StreetPhare is an activist open-source tool licensed under GPLv3.",
        },
      ],
    },
    features: {
      tag: "Features",
      title: "Everything you need,<br>on the ground",
      screenshot_label: "📸 App Screenshot",
      items: [
        {
          pill: "Map & Navigation",
          title: "Intelligent Navigation to Safety",
          desc: "The map displays real-time danger reports validated by the community, plotted on an OpenStreetMap background with a dark theme optimized for perfect readability even in direct sunlight.",
          img_title: "Real-Time Interactive Map",
          img_desc:
            "View your position, community alerts, safe route, and safe zones directly on the high-visibility dark OSM map.",
          points: [
            "Safe Route calculated and displayed with directional arrows",
            "Priority destination: Nearest Safe Zone / Medical Center",
            "High-visibility dark theme (outdoor-readable)",
            "Works offline with embedded OSM maps",
            "Compass and GPS optimized (5m threshold to mask oscillations)",
          ],
        },
        {
          pill: "Communication",
          title: "Decentralized Hive Messaging",
          desc: "Communicate with other participants via an end-to-end encrypted peer-to-peer messaging system. Messages are propagated over the local BLE mesh without going through any server.",
          img_title: "Hive P2P Messaging",
          img_desc:
            "Exchange encrypted messages with nearby participants, even without internet, via Bluetooth mesh.",
          points: [
            "End-to-end encryption (AES-256 + signature)",
            "Works without internet (BLE mesh)",
            "Automatically rotating ephemeral identifiers",
            "Blocks & reporting system for unwanted content",
            "Active peer counter (5-minute sliding window)",
          ],
        },
        {
          pill: "Events",
          title: "Public Gathering Route Tracking",
          desc: "Load an event via QR Code and track the procession in real-time. Waypoints are progressively revealed for operational security reasons. Safe zones, emergency exits, and medical centers are displayed directly on the map.",
          img_title: "Public Gathering Tracking",
          img_desc:
            "Track the gathering point in real-time, progressively revealed waypoints, and secured assembly areas.",
          points: [
            "Secure QR Code loading",
            "Progressively revealed waypoints",
            "Safe zones, emergency exits, street medics on the map",
            "Locked tracking if no event loaded (protection)",
            "Autonomous mode if servers unreachable (Pure Hive)",
          ],
        },
      ],
    },
    download: {
      tag: "Download",
      badge: "✅ Free — No Ads — No Tracking",
      title: "Download StreetPhare<br>on your platform",
      sub: "Available on Android and Windows Desktop. iOS coming soon. Completely free, no subscription, no in-app purchases, forever.",
      pledge_title: "🔒 Our Transparency Commitment",
      pledge_items: [
        "No ads, ever",
        "No in-app purchases",
        "No commercial tracking",
        "No personal data collected",
        "No account required",
        "100% open source code (GPLv3)",
        "Auditable by anyone",
        "Works without server (P2P)",
      ],
      android_req: "Android 7.0+ (API 24+)",
      ios_req: "iOS 13+ (iPhone & iPad)",
      windows_req: "Windows 10/11 (64-bit)",
      web_req: "Not hosted publicly — local build (flutter build web)",
      btn_download: "⬇ Download",
      btn_web: "📖 Build instructions",
      btn_coming_soon: "🚧 Coming soon",
      note: "Binaries are compiled from public source code. You can also compile the application yourself from GitHub by following the build instructions.",
    },
    legal: {
      tag: "Legal & Sources",
      title: "Complete Transparency",
      lead: "StreetPhare is an activist open-source project. All code, documentation, and policies are public and auditable.",
      cards: [
        {
          icon: "🔐",
          title: "Privacy Policy",
          desc: "No personal data collected. No tracking server. Identifiers are ephemeral and rotating. No commercial telemetry.",
          link: "Read the policy →",
          href: "privacy.html",
        },
        {
          icon: "⚖️",
          title: "GPLv3 License",
          desc: "StreetPhare is distributed under the GNU General Public License v3. You are free to use, study, modify, and redistribute the code.",
          link: "View license →",
          href: "https://github.com/Deolin/StreetPhare/blob/main/LICENSE",
        },
        {
          icon: "📂",
          title: "Source Code",
          desc: "All Flutter code, Node.js servers, and technical documentation are publicly available on GitHub.",
          link: "View on GitHub →",
          href: "https://github.com/Deolin/StreetPhare",
        },
        {
          icon: "📖",
          title: "Technical Documentation",
          desc: "P2P architecture, Hive protocol, server setup guide, API and complete developer documentation.",
          link: "Read documentation →",
          href: "https://github.com/Deolin/StreetPhare/blob/main/README.md",
        },
        {
          icon: "👤",
          title: "About the Project",
          desc: "StreetPhare was born from the concrete need to secure journeys during large events. It's a tool for public gathering participants, by participants.",
          link: "Learn more →",
          href: "about.html",
        },
        {
          icon: "🐛",
          title: "Report a Bug",
          desc: "Found an issue? Report it directly via the app (Bug Report button) or open an issue on GitHub. All contributions welcome.",
          link: "Open an issue →",
          href: "https://github.com/Deolin/StreetPhare/issues",
        },
      ],
    },
    credits: {
      tag: "Acknowledgements & Credits",
      title: "StreetPhare exists thanks<br>to these projects",
      lead: "StreetPhare relies on remarkable open-source libraries. Here are the acknowledgements and explicit credits to their authors.",
      box_title: "📦 Used Libraries and Frameworks",
      libraries: [
        {
          name: "Flutter & Dart SDK",
          desc: "Multi-platform UI framework (Google). Base of the mobile and desktop application.",
          license: "BSD-3-Clause",
        },
        {
          name: "flutter_map",
          desc: "Interactive mapping for Flutter. Display of OSM tiles and data layers.",
          license: "MIT",
        },
        {
          name: "GraphHopper Core 7.0",
          desc: "Embedded pedestrian routing engine (Android, offline). Computes the Safe Route from OpenStreetMap data.",
          license: "Apache-2.0",
        },
        {
          name: "flutter_reactive_ble",
          desc: "Reactive BLE library for Flutter. Bluetooth Low Energy communication for P2P mesh.",
          license: "MIT",
        },
        {
          name: "Hive CE (hive_ce)",
          desc: "Lightweight and fast local database for Flutter. Storage of alerts, preferences, and messages.",
          license: "Apache-2.0",
        },
        {
          name: "geolocator",
          desc: "Cross-platform GPS and geolocation access. Real-time position and distance calculation.",
          license: "MIT",
        },
        {
          name: "latlong2",
          desc: "Geodesic calculations (distances, bearings, conversions). Used for navigation and geofences.",
          license: "MIT",
        },
        {
          name: "cryptography",
          desc: "AES-256 encryption, Ed25519 signatures, and key derivation. Hive messages and alerts security.",
          license: "BSD-3-Clause",
        },
        {
          name: "Node.js + Express",
          desc: "Encrypted relay servers (Port 3000/3001) and web administration dashboard.",
          license: "MIT",
        },
        {
          name: "OpenStreetMap contributors",
          desc: "Free and collaborative worldwide map data. Tiles served by the StreetPhare server, with fallback to OpenStreetMap tiles.",
          license: "ODbL 1.0",
        },
        {
          name: "OsmAnd",
          desc: "Open-source navigation app, used if it is installed on the device (alternative routing engine). Independent project, not affiliated with StreetPhare.",
          license: "GPLv3",
        },
      ],
      authors:
        '<strong style="color:var(--text)">StreetPhare Project Authors</strong><br>Developed with ❤️ by the contributor community. Project initiated in 2026 as an activist open-source tool.<br>Contributions welcome via <a href="https://github.com/Deolin/StreetPhare" target="_blank" rel="noopener">GitHub</a>.',
    },
    footer: {
      links: {
        why: "Why",
        features: "Features",
        download: "Download",
        privacy: "Privacy",
        license: "GPLv3",
        github: "GitHub",
      },
      copy: '© 2026 StreetPhare Contributors · Distributed under <a href="https://github.com/Deolin/StreetPhare/blob/main/LICENSE" target="_blank" rel="noopener">GNU GPLv3</a> · No advertising · No data sold · <a href="https://github.com/Deolin/StreetPhare" target="_blank" rel="noopener">Open Source Code</a>',
    },
  };

  INLINE["nl"] = {
    lang: "nl",
    lang_name: "Nederlands",
    nav: {
      why: "Waarom",
      features: "Functies",
      download: "Downloaden",
      legal: "Juridisch",
      credits: "Credits",
      download_free: "⬇ Gratis downloaden",
    },
    hero: {
      pill: "Open Source · Gratis · Geen tracking",
      title: 'Uw <span class="grad">veiligheidsbaken</span> bij evenementen',
      sub: "StreetPhare beveiligt uw reizen tijdens bijeenkomsten via een gedecentraliseerd peer-to-peer (P2P) netwerk, realtime meldingen van de gemeenschap en intelligente navigatie naar veilige zones — geen centrale server, geen reclame, geen commerciële tracking.",
      cta_download: "⬇ Nu downloaden",
      cta_github: "⭐ GitHub",
      stat1_val: "100%",
      stat1_lbl: "Gratis & reclamevrij",
      stat2_val: "0",
      stat2_lbl: "Data verkocht",
      stat3_val: "P2P",
      stat3_lbl: "Gedecentraliseerd netwerk",
      phone_status1: "🟢 Hive actief",
      phone_status1b: "3 peers · BLE",
      phone_status2: "✓ Veilige zone",
      phone_status2b: "Route berekend",
      phone_map_label: "OpenStreetMap",
    },
    why: {
      tag: "Het waarom",
      title: "Ontworpen om u te beschermen,<br>niet om u te bewaken",
      lead: "Tijdens openbare bijeenkomsten circuleert informatie slecht, raken mobiele netwerken overbelast en kunnen autoriteiten toegangspunten blokkeren. StreetPhare beantwoordt deze realiteit op het terrein.",
      cards: [
        {
          icon: "📡",
          title: "Gedecentraliseerd peer-to-peer netwerk",
          desc: "Zelfs zonder internetverbinding onderhoudt StreetPhare een lokaal mesh-netwerk via Bluetooth Low Energy (BLE) tussen deelnemers. Geen centrale server vereist om te functioneren.",
        },
        {
          icon: "🔐",
          title: "Privacy by design",
          desc: "Geen account, geen registratie. Identificatoren zijn tijdelijk en roterend. Nul persoonlijke gegevens verzameld of verzonden. End-to-end encryptie. Geen commerciële tracking. Nooit.",
        },
        {
          icon: "🗺️",
          title: "Offline OpenStreetMap-kaarten",
          desc: "OSM-kaarten zijn lokaal ingebed. Navigatie werkt volledig zonder netwerk: routeberekening naar veilige zones, medische posten, nooduitgangen.",
        },
        {
          icon: "🚨",
          title: "Meldingen van de gemeenschap",
          desc: "Meld en ontvang in realtime: wegversperringen, kettling, gevaarlijke zones, medische posten. Elke melding wordt gevalideerd door consensus (≥3 bevestigingen) voordat deze voor iedereen zichtbaar is.",
        },
        {
          icon: "🆘",
          title: "Collectieve paniekknop",
          desc: "Activeer bij een collectieve noodsituatie een alarmsignaal dat direct wordt verspreid naar alle deelnemers in de buurt via het P2P-mesh, zelfs zonder internetverbinding.",
        },
        {
          icon: "⚡",
          title: "100% gratis, voor altijd",
          desc: "Geen reclame. Geen in-app aankopen. Geen abonnementen. Geen geld verdienen aan uw gegevens. StreetPhare is een activistische open-source tool onder GPLv3-licentie.",
        },
      ],
    },
    features: {
      tag: "Functies",
      title: "Alles wat u nodig heeft,<br>op het terrein",
      screenshot_label: "📸 App screenshot",
      items: [
        {
          pill: "Kaart & Navigatie",
          title: "Intelligente navigatie naar veiligheid",
          desc: "De kaart toont realtime gevalideerde gevaarmeldingen van de gemeenschap, weergegeven op OpenStreetMap met een donker thema geoptimaliseerd voor perfecte leesbaarheid, zelfs in direct zonlicht.",
          img_title: "Realtime interactieve kaart",
          img_desc:
            "Bekijk uw positie, gemeenschapswaarschuwingen, veilige route en veilige zones direct op de hoog-contrast donkere OSM-kaart.",
          points: [
            "Veilige route berekend en weergegeven met richtingspijlen",
            "Prioritaire bestemming: dichtstbijzijnde veilige zone / medische post",
            "Hoog-contrast donker thema (leesbaar buiten)",
            "Werkt offline met ingebedde OSM-kaarten",
            "Kompas en GPS geoptimaliseerd (5m drempel om oscillaties te maskeren)",
          ],
        },
        {
          pill: "Communicatie",
          title: "Gedecentraliseerde Hive-berichten",
          desc: "Communiceer met andere deelnemers via een end-to-end versleuteld peer-to-peer berichtensysteem. Berichten worden verspreid via het lokale BLE-mesh zonder via een server te gaan.",
          img_title: "Hive P2P-berichten",
          img_desc:
            "Wissel versleutelde berichten uit met deelnemers in de buurt, zelfs zonder internet, via Bluetooth-mesh.",
          points: [
            "End-to-end encryptie (AES-256 + handtekening)",
            "Werkt zonder internet (BLE-mesh)",
            "Automatisch roterende tijdelijke identificatoren",
            "Blokkade- & meldingssysteem voor ongewenste inhoud",
            "Actieve peer-teller (5-minuten schuifvenster)",
          ],
        },
        {
          pill: "Evenementen",
          title: "Route volgen bij openbare bijeenkomsten",
          desc: "Laad een evenement via QR-code en volg de optocht in realtime. Waypoints worden geleidelijk onthuld om operationele veiligheidsredenen. Veilige zones, nooduitgangen en medische posten worden direct op de kaart weergegeven.",
          img_title: "Volgen van openbare bijeenkomsten",
          img_desc:
            "Volg het verzamelpunt in realtime, geleidelijk onthulde waypoints en beveiligde verzamelgebieden.",
          points: [
            "Veilige QR-code laden",
            "Geleidelijk onthulde waypoints",
            "Veilige zones, nooduitgangen, straat-medici op de kaart",
            "Vergrendelde tracking als er geen evenement geladen is (bescherming)",
            "Autonome modus als servers onbereikbaar zijn (Pure Hive)",
          ],
        },
      ],
    },
    download: {
      tag: "Downloaden",
      badge: "✅ Gratis — Geen reclame — Geen tracking",
      title: "Download StreetPhare<br>op uw platform",
      sub: "Beschikbaar op Android en Windows Desktop. iOS binnenkort beschikbaar. Volledig gratis, geen abonnement, geen in-app aankopen, voor altijd.",
      pledge_title: "🔒 Onze transparantiebelofte",
      pledge_items: [
        "Nooit reclame",
        "Geen in-app aankopen",
        "Geen commerciële tracking",
        "Geen persoonlijke gegevens verzameld",
        "Geen account vereist",
        "100% open source code (GPLv3)",
        "Door iedereen te controleren",
        "Werkt zonder server (P2P)",
      ],
      android_req: "Android 7.0+ (API 24+)",
      ios_req: "iOS 13+ (iPhone & iPad)",
      windows_req: "Windows 10/11 (64-bit)",
      web_req: "Niet publiek gehost — lokale build (flutter build web)",
      btn_download: "⬇ Downloaden",
      btn_web: "📖 Buildinstructies",
      btn_coming_soon: "🚧 Binnenkort",
      note: "Binaire bestanden worden gecompileerd vanuit openbare broncode. U kunt de applicatie ook zelf compileren vanaf GitHub door de bouwinstructies te volgen.",
    },
    legal: {
      tag: "Juridisch & Bronnen",
      title: "Volledige transparantie",
      lead: "StreetPhare is een activistisch open-source project. Alle code, documentatie en beleid zijn openbaar en controleerbaar.",
      cards: [
        {
          icon: "🔐",
          title: "Privacybeleid",
          desc: "Geen persoonlijke gegevens verzameld. Geen trackingserver. Identificatoren zijn tijdelijk en roterend. Geen commerciële telemetrie.",
          link: "Lees het beleid →",
          href: "privacy.html",
        },
        {
          icon: "⚖️",
          title: "GPLv3-licentie",
          desc: "StreetPhare wordt gedistribueerd onder de GNU General Public License v3. U bent vrij om de code te gebruiken, te bestuderen, te wijzigen en te herdistribueren.",
          link: "Licentie bekijken →",
          href: "https://github.com/Deolin/StreetPhare/blob/main/LICENSE",
        },
        {
          icon: "📂",
          title: "Broncode",
          desc: "Alle Flutter-code, Node.js-servers en technische documentatie zijn openbaar beschikbaar op GitHub.",
          link: "Bekijk op GitHub →",
          href: "https://github.com/Deolin/StreetPhare",
        },
        {
          icon: "📖",
          title: "Technische documentatie",
          desc: "P2P-architectuur, Hive-protocol, serverinstallatiegids, API en volledige ontwikkelaarsdocumentatie.",
          link: "Documentatie lezen →",
          href: "https://github.com/Deolin/StreetPhare/blob/main/README.md",
        },
        {
          icon: "👤",
          title: "Over het project",
          desc: "StreetPhare is ontstaan uit de concrete behoefte om reizen tijdens grote evenementen te beveiligen. Het is een tool voor deelnemers aan openbare bijeenkomsten, door deelnemers.",
          link: "Meer weten →",
          href: "about.html",
        },
        {
          icon: "🐛",
          title: "Een bug melden",
          desc: "Een probleem gevonden? Meld het rechtstreeks via de app (Bug Report-knop) of open een issue op GitHub. Alle bijdragen zijn welkom.",
          link: "Open een issue →",
          href: "https://github.com/Deolin/StreetPhare/issues",
        },
      ],
    },
    credits: {
      tag: "Dankbetuigingen & Credits",
      title: "StreetPhare bestaat dankzij<br>deze projecten",
      lead: "StreetPhare vertrouwt op opmerkelijke open-source bibliotheken. Hier zijn de dankbetuigingen en expliciete credits aan hun auteurs.",
      box_title: "📦 Gebruikte bibliotheken en frameworks",
      libraries: [
        {
          name: "Flutter & Dart SDK",
          desc: "Multi-platform UI-framework (Google). Basis van de mobiele en desktop applicatie.",
          license: "BSD-3-Clause",
        },
        {
          name: "flutter_map",
          desc: "Interactieve kaarten voor Flutter. Weergave van OSM-tegels en datalagen.",
          license: "MIT",
        },
        {
          name: "GraphHopper Core 7.0",
          desc: "Ingebouwde voetgangersrouteringsengine (Android, offline). Berekent de veilige route op basis van OpenStreetMap-gegevens.",
          license: "Apache-2.0",
        },
        {
          name: "flutter_reactive_ble",
          desc: "Reactieve BLE-bibliotheek voor Flutter. Bluetooth Low Energy-communicatie voor P2P-mesh.",
          license: "MIT",
        },
        {
          name: "Hive CE (hive_ce)",
          desc: "Lichtgewicht en snelle lokale database voor Flutter. Opslag van waarschuwingen, voorkeuren en berichten.",
          license: "Apache-2.0",
        },
        {
          name: "geolocator",
          desc: "Cross-platform GPS en geolocatietoegang. Realtime positie en afstandsberekening.",
          license: "MIT",
        },
        {
          name: "latlong2",
          desc: "Geodetische berekeningen (afstanden, peilingen, conversies). Gebruikt voor navigatie en geofences.",
          license: "MIT",
        },
        {
          name: "cryptography",
          desc: "AES-256 encryptie, Ed25519-handtekeningen en sleutelafleiding. Beveiliging van Hive-berichten en waarschuwingen.",
          license: "BSD-3-Clause",
        },
        {
          name: "Node.js + Express",
          desc: "Versleutelde relayservers (poort 3000/3001) en webbeheer-dashboard.",
          license: "MIT",
        },
        {
          name: "OpenStreetMap contributors",
          desc: "Vrije en collaboratieve wereldwijde kaartgegevens. Tegels geleverd door de StreetPhare-server, met terugval op OpenStreetMap-tegels.",
          license: "ODbL 1.0",
        },
        {
          name: "OsmAnd",
          desc: "Open-source navigatie-app, gebruikt als ze op het toestel is geïnstalleerd (alternatieve routeringsengine). Onafhankelijk project, niet verbonden aan StreetPhare.",
          license: "GPLv3",
        },
      ],
      authors:
        '<strong style="color:var(--text)">Auteurs van het StreetPhare-project</strong><br>Ontwikkeld met ❤️ door de bijdragersgemeenschap. Project geïnitieerd in 2026 als activistische open-source tool.<br>Bijdragen welkom via <a href="https://github.com/Deolin/StreetPhare" target="_blank" rel="noopener">GitHub</a>.',
    },
    footer: {
      links: {
        why: "Waarom",
        features: "Functies",
        download: "Downloaden",
        privacy: "Privacy",
        license: "GPLv3",
        github: "GitHub",
      },
      copy: '© 2026 StreetPhare Contributors · Gedistribueerd onder <a href="https://github.com/Deolin/StreetPhare/blob/main/LICENSE" target="_blank" rel="noopener">GNU GPLv3</a> · Geen reclame · Geen data verkocht · <a href="https://github.com/Deolin/StreetPhare" target="_blank" rel="noopener">Open source code</a>',
    },
  };

  INLINE["de"] = {
    lang: "de",
    lang_name: "Deutsch",
    nav: {
      why: "Warum",
      features: "Funktionen",
      download: "Herunterladen",
      legal: "Rechtliches",
      credits: "Credits",
      download_free: "⬇ Kostenlos herunterladen",
    },
    hero: {
      pill: "Open Source · Kostenlos · Kein Tracking",
      title:
        'Ihr <span class="grad">Sicherheitsbake</span> bei Veranstaltungen',
      sub: "StreetPhare sichert Ihre Wege bei Versammlungen durch ein dezentrales Peer-to-Peer (P2P) Netzwerk, gemeinschaftliche Echtzeit-Meldungen und intelligente Navigation zu sicheren Zonen — kein zentraler Server, keine Werbung, kein kommerzielles Tracking.",
      cta_download: "⬇ Jetzt herunterladen",
      cta_github: "⭐ GitHub",
      stat1_val: "100%",
      stat1_lbl: "Kostenlos & werbefrei",
      stat2_val: "0",
      stat2_lbl: "Daten verkauft",
      stat3_val: "P2P",
      stat3_lbl: "Dezentrales Netzwerk",
      phone_status1: "🟢 Hive aktiv",
      phone_status1b: "3 Peers · BLE",
      phone_status2: "✓ Sichere Zone",
      phone_status2b: "Route berechnet",
      phone_map_label: "OpenStreetMap",
    },
    why: {
      tag: "Das Warum",
      title: "Entwickelt, um Sie zu schützen,<br>nicht um Sie zu überwachen",
      lead: "Bei öffentlichen Versammlungen fließen Informationen schlecht, Mobilfunknetze werden überlastet und Ordnungskräfte können Zugänge blockieren. StreetPhare antwortet auf diese Gegebenheiten vor Ort.",
      cards: [
        {
          icon: "📡",
          title: "Dezentrales Peer-to-Peer Netzwerk",
          desc: "Selbst ohne Internetverbindung unterhält StreetPhare ein lokales Mesh-Netzwerk via Bluetooth Low Energy (BLE) zwischen den Teilnehmern. Kein zentraler Server erforderlich.",
        },
        {
          icon: "🔐",
          title: "Privacy by Design",
          desc: "Kein Konto, keine Registrierung. Identifikatoren sind kurzlebig und rotierend. Keinerlei personenbezogene Daten werden erhoben oder übermittelt. Ende-zu-Ende-Verschlüsselung. Kein kommerzielles Tracking. Niemals.",
        },
        {
          icon: "🗺️",
          title: "Offline OpenStreetMap-Karten",
          desc: "OSM-Karten sind lokal eingebettet. Die Navigation funktioniert vollständig ohne Netzwerk: Routenberechnung zu sicheren Zonen, Sanitätsstellen, Notausgängen.",
        },
        {
          icon: "🚨",
          title: "Gemeinschaftliche Meldungen",
          desc: "Melden und empfangen Sie in Echtzeit: Straßensperren, Einkesselungen, Gefahrenzonen, Sanitätsstellen. Jede Meldung wird per Konsens (≥3 Bestätigungen) validiert, bevor sie für alle sichtbar wird.",
        },
        {
          icon: "🆘",
          title: "Kollektiver Panik-Button",
          desc: "Lösen Sie bei einem kollektiven Notfall ein Alarmsignal aus, das sofort über das P2P-Mesh an alle Teilnehmer in der Nähe weitergeleitet wird, selbst ohne Internetverbindung.",
        },
        {
          icon: "⚡",
          title: "100% kostenlos, für immer",
          desc: "Keine Werbung. Keine In-App-Käufe. Keine Abonnements. Keine Monetarisierung Ihrer Daten. StreetPhare ist ein aktivistisches Open-Source-Werkzeug unter GPLv3-Lizenz.",
        },
      ],
    },
    features: {
      tag: "Funktionen",
      title: "Alles, was Sie brauchen,<br>vor Ort",
      screenshot_label: "📸 App-Screenshot",
      items: [
        {
          pill: "Karte & Navigation",
          title: "Intelligente Navigation zur Sicherheit",
          desc: "Die Karte zeigt in Echtzeit die von der Gemeinschaft validierten Gefahrenmeldungen auf einem OpenStreetMap-Hintergrund mit einem dunklen Thema, das für perfekte Lesbarkeit auch bei direkter Sonneneinstrahlung optimiert ist.",
          img_title: "Interaktive Echtzeit-Karte",
          img_desc:
            "Sehen Sie Ihre Position, Gemeinschaftswarnungen, sichere Route und sichere Zonen direkt auf der kontrastreichen dunklen OSM-Karte.",
          points: [
            "Sichere Route berechnet und mit Richtungspfeilen angezeigt",
            "Vorrangiges Ziel: Nächstgelegene sichere Zone / Sanitätsstelle",
            "Kontrastreiches dunkles Thema (im Freien lesbar)",
            "Funktioniert offline mit eingebetteten OSM-Karten",
            "Kompass und GPS optimiert (5m-Schwelle zur Unterdrückung von Oszillationen)",
          ],
        },
        {
          pill: "Kommunikation",
          title: "Dezentrale Hive-Nachrichten",
          desc: "Kommunizieren Sie mit anderen Teilnehmern über ein Ende-zu-Ende-verschlüsseltes Peer-to-Peer-Nachrichtensystem. Nachrichten werden über das lokale BLE-Mesh verbreitet, ohne einen Server zu durchlaufen.",
          img_title: "Hive P2P-Nachrichten",
          img_desc:
            "Tauschen Sie verschlüsselte Nachrichten mit Teilnehmern in der Nähe aus, selbst ohne Internet, via Bluetooth-Mesh.",
          points: [
            "Ende-zu-Ende-Verschlüsselung (AES-256 + Signatur)",
            "Funktioniert ohne Internet (BLE-Mesh)",
            "Automatisch rotierende kurzlebige Identifikatoren",
            "Blockierungs- & Meldesystem für unerwünschte Inhalte",
            "Aktiver Peer-Zähler (5-Minuten-Gleitfenster)",
          ],
        },
        {
          pill: "Veranstaltungen",
          title: "Routenverfolgung bei öffentlichen Versammlungen",
          desc: "Laden Sie eine Veranstaltung per QR-Code und verfolgen Sie den Zug in Echtzeit. Wegpunkte werden aus Gründen der operationellen Sicherheit schrittweise enthüllt. Sichere Zonen, Notausgänge und Sanitätsstellen werden direkt auf der Karte angezeigt.",
          img_title: "Verfolgung öffentlicher Versammlungen",
          img_desc:
            "Verfolgen Sie den Sammelpunkt in Echtzeit, schrittweise enthüllte Wegpunkte und gesicherte Versammlungsbereiche.",
          points: [
            "Sicheres QR-Code-Laden",
            "Schrittweise enthüllte Wegpunkte",
            "Sichere Zonen, Notausgänge, Street-Medics auf der Karte",
            "Gesperrte Verfolgung, wenn keine Veranstaltung geladen ist (Schutz)",
            "Autonomer Modus, wenn Server nicht erreichbar sind (Pure Hive)",
          ],
        },
      ],
    },
    download: {
      tag: "Herunterladen",
      badge: "✅ Kostenlos — Keine Werbung — Kein Tracking",
      title: "Laden Sie StreetPhare<br>für Ihre Plattform herunter",
      sub: "Verfügbar für Android und Windows Desktop. iOS bald verfügbar. Vollständig kostenlos, kein Abonnement, keine In-App-Käufe, für immer.",
      pledge_title: "🔒 Unser Transparenzversprechen",
      pledge_items: [
        "Niemals Werbung",
        "Keine In-App-Käufe",
        "Kein kommerzielles Tracking",
        "Keine personenbezogenen Daten erhoben",
        "Kein Konto erforderlich",
        "100% quelloffener Code (GPLv3)",
        "Von jedem prüfbar",
        "Funktioniert ohne Server (P2P)",
      ],
      android_req: "Android 7.0+ (API 24+)",
      ios_req: "iOS 13+ (iPhone & iPad)",
      windows_req: "Windows 10/11 (64-bit)",
      web_req: "Nicht öffentlich gehostet — lokaler Build (flutter build web)",
      btn_download: "⬇ Herunterladen",
      btn_web: "📖 Build-Anleitung",
      btn_coming_soon: "🚧 Demnächst",
      note: "Die Binärdateien werden aus öffentlichem Quellcode kompiliert. Sie können die Anwendung auch selbst von GitHub aus kompilieren, indem Sie den Build-Anweisungen folgen.",
    },
    legal: {
      tag: "Rechtliches & Quellen",
      title: "Vollständige Transparenz",
      lead: "StreetPhare ist ein aktivistisches Open-Source-Projekt. Der gesamte Code, die Dokumentation und die Richtlinien sind öffentlich und prüfbar.",
      cards: [
        {
          icon: "🔐",
          title: "Datenschutzerklärung",
          desc: "Keine personenbezogenen Daten erhoben. Kein Tracking-Server. Identifikatoren sind kurzlebig und rotierend. Keine kommerzielle Telemetrie.",
          link: "Richtlinie lesen →",
          href: "privacy.html",
        },
        {
          icon: "⚖️",
          title: "GPLv3-Lizenz",
          desc: "StreetPhare wird unter der GNU General Public License v3 vertrieben. Sie sind frei, den Code zu verwenden, zu studieren, zu ändern und weiterzugeben.",
          link: "Lizenz anzeigen →",
          href: "https://github.com/Deolin/StreetPhare/blob/main/LICENSE",
        },
        {
          icon: "📂",
          title: "Quellcode",
          desc: "Der gesamte Flutter-Code, die Node.js-Server und die technische Dokumentation sind öffentlich auf GitHub verfügbar.",
          link: "Auf GitHub ansehen →",
          href: "https://github.com/Deolin/StreetPhare",
        },
        {
          icon: "📖",
          title: "Technische Dokumentation",
          desc: "P2P-Architektur, Hive-Protokoll, Server-Installationsanleitung, API und vollständige Entwicklerdokumentation.",
          link: "Dokumentation lesen →",
          href: "https://github.com/Deolin/StreetPhare/blob/main/README.md",
        },
        {
          icon: "👤",
          title: "Über das Projekt",
          desc: "StreetPhare entstand aus dem konkreten Bedürfnis, Wege bei Großveranstaltungen zu sichern. Es ist ein Werkzeug für Teilnehmer öffentlicher Versammlungen, von Teilnehmern.",
          link: "Mehr erfahren →",
          href: "about.html",
        },
        {
          icon: "🐛",
          title: "Fehler melden",
          desc: "Problem gefunden? Melden Sie es direkt über die App (Bug-Report-Button) oder öffnen Sie ein Issue auf GitHub. Alle Beiträge sind willkommen.",
          link: "Issue öffnen →",
          href: "https://github.com/Deolin/StreetPhare/issues",
        },
      ],
    },
    credits: {
      tag: "Danksagungen & Credits",
      title: "StreetPhare existiert dank<br>dieser Projekte",
      lead: "StreetPhare stützt sich auf bemerkenswerte Open-Source-Bibliotheken. Hier sind die Danksagungen und ausdrücklichen Credits an ihre Autoren.",
      box_title: "📦 Verwendete Bibliotheken und Frameworks",
      libraries: [
        {
          name: "Flutter & Dart SDK",
          desc: "Multiplattform-UI-Framework (Google). Basis der Mobil- und Desktop-Anwendung.",
          license: "BSD-3-Clause",
        },
        {
          name: "flutter_map",
          desc: "Interaktive Kartendarstellung für Flutter. Anzeige von OSM-Kacheln und Datenebenen.",
          license: "MIT",
        },
        {
          name: "GraphHopper Core 7.0",
          desc: "Eingebettete Fußgänger-Routing-Engine (Android, offline). Berechnet die sichere Route aus OpenStreetMap-Daten.",
          license: "Apache-2.0",
        },
        {
          name: "flutter_reactive_ble",
          desc: "Reaktive BLE-Bibliothek für Flutter. Bluetooth Low Energy-Kommunikation für P2P-Mesh.",
          license: "MIT",
        },
        {
          name: "Hive CE (hive_ce)",
          desc: "Leichte und schnelle lokale Datenbank für Flutter. Speicherung von Warnungen, Einstellungen und Nachrichten.",
          license: "Apache-2.0",
        },
        {
          name: "geolocator",
          desc: "Plattformübergreifender GPS- und Geolokalisierungszugriff. Echtzeitposition und Entfernungsberechnung.",
          license: "MIT",
        },
        {
          name: "latlong2",
          desc: "Geodätische Berechnungen (Entfernungen, Peilungen, Konvertierungen). Verwendet für Navigation und Geofences.",
          license: "MIT",
        },
        {
          name: "cryptography",
          desc: "AES-256-Verschlüsselung, Ed25519-Signaturen und Schlüsselableitung. Sicherheit von Hive-Nachrichten und Warnungen.",
          license: "BSD-3-Clause",
        },
        {
          name: "Node.js + Express",
          desc: "Verschlüsselte Relay-Server (Port 3000/3001) und Web-Administrations-Dashboard.",
          license: "MIT",
        },
        {
          name: "OpenStreetMap contributors",
          desc: "Freie und kollaborative weltweite Kartendaten. Kacheln vom StreetPhare-Server, mit Rückfall auf OpenStreetMap-Kacheln.",
          license: "ODbL 1.0",
        },
        {
          name: "OsmAnd",
          desc: "Open-Source-Navigations-App, wird genutzt, wenn sie auf dem Gerät installiert ist (alternative Routing-Engine). Unabhängiges Projekt, nicht mit StreetPhare verbunden.",
          license: "GPLv3",
        },
      ],
      authors:
        '<strong style="color:var(--text)">Autoren des StreetPhare-Projekts</strong><br>Entwickelt mit ❤️ von der Beitragsgemeinschaft. Projekt 2026 als aktivistisches Open-Source-Werkzeug initiiert.<br>Beiträge willkommen über <a href="https://github.com/Deolin/StreetPhare" target="_blank" rel="noopener">GitHub</a>.',
    },
    footer: {
      links: {
        why: "Warum",
        features: "Funktionen",
        download: "Download",
        privacy: "Datenschutz",
        license: "GPLv3",
        github: "GitHub",
      },
      copy: '© 2026 StreetPhare Contributors · Vertrieben unter <a href="https://github.com/Deolin/StreetPhare/blob/main/LICENSE" target="_blank" rel="noopener">GNU GPLv3</a> · Keine Werbung · Keine Daten verkauft · <a href="https://github.com/Deolin/StreetPhare" target="_blank" rel="noopener">Open-Source-Code</a>',
    },
  };

  // ════════════════════════════════════════════════════════════════
  //  ÉTAT INTERNE
  // ════════════════════════════════════════════════════════════════

  var currentLang = "fr";
  var translations = {};
  var isFileProtocol =
    typeof window !== "undefined" &&
    window.location &&
    window.location.protocol === "file:";

  // ════════════════════════════════════════════════════════════════
  //  DÉTECTION DE LA LANGUE INITIALE
  // ════════════════════════════════════════════════════════════════

  function detectLang() {
    // 1. localStorage
    var stored;
    try {
      stored = localStorage.getItem(STORAGE_KEY);
    } catch (e) {}
    if (stored && SUPPORTED_LANGS.indexOf(stored) !== -1) return stored;

    // 2. préférence navigateur
    var navLang = (navigator.language || "").slice(0, 2).toLowerCase();
    if (SUPPORTED_LANGS.indexOf(navLang) !== -1) return navLang;

    // 3. défaut français
    return "fr";
  }

  // ════════════════════════════════════════════════════════════════
  //  CHARGEMENT DES TRADUCTIONS
  // ════════════════════════════════════════════════════════════════

  function loadTranslations(lang) {
    // Stratégie :
    //   1. Protocole file:// → toujours inline (pas de fetch possible)
    //   2. Protocole http(s) → essaie fetch, fallback inline si échec
    if (isFileProtocol) {
      return Promise.resolve(INLINE[lang] || INLINE["fr"]);
    }

    // Chemin relatif vers le dossier locales/ : `locales/` est un dossier
    // FRÈRE des pages HTML (index.html, about.html, privacy.html…) et les URLs
    // relatives sont résolues par rapport à la page courante. Cela fonctionne
    // aussi bien à la racine d'un domaine que dans un sous-chemin
    // (ex. https://deolin.github.io/StreetPhare/index.html).
    // ⚠️ L'ancien calcul (`"../"` dès que le chemin contenait un « / »)
    // produisait `/locales/xx.json` sur un site de projet → 404 → repli
    // systématique sur les dictionnaires inline.
    var url = "locales/" + lang + ".json";

    // Cache-breaker en dev uniquement
    var cacheBuster =
      location.hostname === "localhost" ? "?v=" + Date.now() : "";

    return fetch(url + cacheBuster)
      .then(function (r) {
        if (!r.ok) throw new Error("HTTP " + r.status);
        return r.json();
      })
      .catch(function (err) {
        console.warn(
          "[i18n] fetch échoué pour " +
            lang +
            " (" +
            err.message +
            "), fallback inline",
        );
        return INLINE[lang] || INLINE["fr"] || {};
      });
  }

  // ════════════════════════════════════════════════════════════════
  //  RÉSOLUTION DE CLÉ (ex: "hero.pill" → obj.hero.pill)
  // ════════════════════════════════════════════════════════════════

  function resolve(obj, path) {
    return path.split(".").reduce(function (o, k) {
      return o && o[k] !== undefined ? o[k] : null;
    }, obj);
  }

  // ════════════════════════════════════════════════════════════════
  //  APPLICATION DES TRADUCTIONS AU DOM
  // ════════════════════════════════════════════════════════════════

  function applyTranslations() {
    // 1. Éléments avec data-i18n
    document.querySelectorAll("[" + DATA_ATTR + "]").forEach(function (el) {
      var key = el.getAttribute(DATA_ATTR);
      var value = resolve(translations, key);
      if (value !== null && value !== undefined) {
        if (
          el.tagName === "INPUT" &&
          el.getAttribute("data-i18n-type") === "placeholder"
        ) {
          el.setAttribute("placeholder", String(value));
        } else {
          el.innerHTML = String(value);
        }
      }
    });

    // 2. Mise à jour de l'attribut lang de <html>
    document.documentElement.lang = currentLang;

    // 3. Mise à jour du sélecteur de langue
    document.querySelectorAll(".lang-switch").forEach(function (btn) {
      var btnLang = btn.getAttribute("data-lang");
      if (btnLang === currentLang) {
        btn.classList.add("active");
        btn.setAttribute("aria-pressed", "true");
      } else {
        btn.classList.remove("active");
        btn.setAttribute("aria-pressed", "false");
      }
    });

    // 4. Dispatch un événement pour les mises à jour dynamiques
    document.dispatchEvent(
      new CustomEvent("i18n-updated", {
        detail: { lang: currentLang, translations: translations },
      }),
    );
  }

  // ════════════════════════════════════════════════════════════════
  //  CHANGEMENT DE LANGUE
  // ════════════════════════════════════════════════════════════════

  function setLang(lang) {
    if (SUPPORTED_LANGS.indexOf(lang) === -1) return;
    if (lang === currentLang) return;

    loadTranslations(lang)
      .then(function (data) {
        currentLang = lang;
        translations = data;
        try {
          localStorage.setItem(STORAGE_KEY, lang);
        } catch (e) {}
        applyTranslations();
      })
      .catch(function (err) {
        console.warn(
          '[i18n] Échec chargement de la langue "' + lang + '":',
          err.message,
        );
      });
  }

  // ════════════════════════════════════════════════════════════════
  //  INITIALISATION
  // ════════════════════════════════════════════════════════════════

  function init() {
    currentLang = detectLang();
    loadTranslations(currentLang)
      .then(function (data) {
        translations = data;
        applyTranslations();
      })
      .catch(function (err) {
        console.warn(
          "[i18n] Échec chargement initial, fallback FR:",
          err.message,
        );
        if (currentLang !== "fr") {
          translations = INLINE["fr"] || {};
        } else {
          translations = INLINE["fr"] || {};
        }
        currentLang = "fr";
        try {
          localStorage.setItem(STORAGE_KEY, "fr");
        } catch (e) {}
        applyTranslations();
      });

    // Gestion des clics sur les boutons de langue
    document.addEventListener("click", function (e) {
      var btn = e.target.closest(".lang-switch");
      if (!btn) return;
      var lang = btn.getAttribute("data-lang");
      if (lang) setLang(lang);
    });

    // API publique
    window.StreetPhareI18n = {
      getLang: function () {
        return currentLang;
      },
      setLang: setLang,
      t: function (key) {
        return resolve(translations, key) || key;
      },
    };
  }

  // ════════════════════════════════════════════════════════════════
  //  ANCRES SAFE : interception des clics sur les ancres internes
  //  pour éviter les avertissements d'origine unique sur file://
  // ════════════════════════════════════════════════════════════════

  function initAnchors() {
    document.addEventListener("click", function (e) {
      var anchor = e.target.closest('a[href^="#"]');
      if (!anchor) return;

      var href = anchor.getAttribute("href");
      if (!href || href === "#") return;

      var targetId = href.substring(1);
      var target = document.getElementById(targetId);
      if (!target) return;

      // Empêche la navigation par hash (qui peut déclencher
      // des avertissements de sécurité sur file://)
      e.preventDefault();

      // Défilement fluide vers la section cible
      target.scrollIntoView({ behavior: "smooth", block: "start" });

      // Met à jour l'URL sans rechargement (optionnel, compatible file://)
      try {
        history.replaceState(null, "", href);
      } catch (_) {}
    });
  }

  // Démarrage différé pour laisser le DOM se construire
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", function () {
      initAnchors();
      init();
    });
  } else {
    initAnchors();
    init();
  }
})();
