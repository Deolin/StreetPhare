// lib/services/sound_service.dart
//
// Effets sonores (SFX) de StreetPhare.
//
// Les sons sont les tonalités de `assets/audio/sourceaudio.js` (script Web
// Audio de référence), rendues hors-ligne en WAV par
// `scripts/generate_audio_assets.mjs` puis embarquées dans l'application
// (`assets/audio/sfx_*.wav`).
//
// Responsabilités :
//   * Choisir la variante sonore du skin actif (`neutral` pour le skin
//     StreetPhare, `harmonic` pour « Mars Attacks ») — même logique que
//     `activeSkin` dans le script d'origine.
//   * Respecter le réglage « Sons de l'application » (AppPreferences).
//   * Ne jouer qu'au premier plan (en arrière-plan, ce sont les notifications
//     système qui portent le son).
//   * Anti-spam : délai minimal entre deux lectures d'un même son ; le son de
//     démarrage n'est joué qu'une fois par lancement.
//   * Rejeu fiable sur Android : en [PlayerMode.lowLatency] (SoundPool), le
//     plugin n'émet aucun événement de fin de lecture ; le lecteur doit être
//     remis à zéro avant chaque lecture (voir [_prepareReplay]).
//   * Dégradation silencieuse : une erreur de lecture (plateforme non
//     supportée, autoplay bloqué par le navigateur…) n'interrompt jamais
//     l'appelant.

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import '../core/theme/app_skin.dart';
import '../core/theme/skin_controller.dart';
import '../features/settings/data/app_preferences_store.dart';

// ============================================================================
// Sons disponibles
// ============================================================================

/// Effets sonores de l'application.
enum AppSound {
  /// Son de démarrage, joué quand la carte apparaît (une seule fois par
  /// lancement de l'application).
  mapStart,

  /// Nouveau signalement (alerte) reçu.
  alert,

  /// Nouveau message Hive reçu.
  message,

  /// Alerte panic collective (« danger collectif »).
  panic,
}

/// Famille sonore : le script d'origine définit chaque son en deux variantes
/// (`playWelcomeLongHarmonic` / `playWelcomeLongNeutral`, …).
enum _SoundVariant { neutral, harmonic }

// ============================================================================
// Service
// ============================================================================

/// Service singleton de lecture des effets sonores.
class SoundService {
  SoundService._({
    AudioPlayer Function()? playerFactory,
    bool Function()? enabledOverride,
    bool Function()? foregroundOverride,
    DateTime Function()? clock,
  })  : _playerFactory = playerFactory ?? AudioPlayer.new,
        _enabledOverride = enabledOverride,
        _foregroundOverride = foregroundOverride,
        _clock = clock ?? DateTime.now;

  /// Construction dédiée aux tests : permet d'injecter des lecteurs factices
  /// et de piloter l'état (sons activés, premier plan) sans plugin natif.
  @visibleForTesting
  factory SoundService.forTesting({
    AudioPlayer Function()? playerFactory,
    bool Function()? enabledOverride,
    bool Function()? foregroundOverride,
    DateTime Function()? clock,
  }) =>
      SoundService._(
        playerFactory: playerFactory,
        enabledOverride: enabledOverride,
        foregroundOverride: foregroundOverride,
        clock: clock,
      );

  /// Instance globale utilisée par l'application.
  static final SoundService instance = SoundService._();

  /// Fabrique de lecteurs (un lecteur par son, créé à la demande).
  final AudioPlayer Function() _playerFactory;

  /// Force l'état « sons activés » (tests). `null` = réglage utilisateur.
  final bool Function()? _enabledOverride;

  /// Force l'état « application au premier plan » (tests).
  final bool Function()? _foregroundOverride;

  /// Horloge (tests).
  final DateTime Function() _clock;

  /// Lecteurs instanciés, indexés par son (un lecteur par son : deux sons
  /// différents peuvent se superposer).
  final Map<AppSound, AudioPlayer> _players = {};

  /// Sons dont le lecteur a déjà reçu son [ReleaseMode] (voir
  /// [_prepareReplay]) : inutile de refaire l'appel à chaque lecture.
  final Set<AppSound> _configuredPlayers = {};

  /// Date de la dernière lecture de chaque son (anti-spam).
  final Map<AppSound, DateTime> _lastPlayed = {};

  /// Vrai dès que le son de démarrage a été déclenché pour ce lancement.
  bool _mapStartPlayed = false;

  /// Intervalle minimal entre deux lectures d'un même son.
  static const Map<AppSound, Duration> _minIntervals = {
    AppSound.mapStart: Duration.zero,
    AppSound.alert: Duration(milliseconds: 1500),
    AppSound.message: Duration(milliseconds: 1000),
    AppSound.panic: Duration(seconds: 3),
  };

  // --------------------------------------------------------------------------
  // API publique
  // --------------------------------------------------------------------------

  /// Chemin de l'asset WAV (relatif à `assets/`, tel qu'attendu par
  /// [AssetSource]) pour [sound] dans la variante du [skin] donné.
  ///
  /// `audio/sfx_<son>_<variante>.wav`
  static String assetFor(AppSound sound, AppSkin skin) {
    final variant = switch (skin) {
      AppSkin.defaultSkin => _SoundVariant.neutral,
      AppSkin.marsAttacks => _SoundVariant.harmonic,
    };
    final name = switch (sound) {
      AppSound.mapStart => 'welcome_long',
      AppSound.alert => 'danger',
      AppSound.message => 'info',
      AppSound.panic => 'streetphare_alert',
    };
    return 'audio/sfx_${name}_${variant.name}.wav';
  }

  /// Joue [sound] si les sons de l'application sont activés, si l'application
  /// est au premier plan et si le même son ne vient pas d'être joué.
  Future<void> play(AppSound sound) async {
    if (!_isEnabled || !_isInForeground || _isThrottled(sound)) return;
    _lastPlayed[sound] = _clock();
    final asset = assetFor(sound, SkinController.instance.value);
    try {
      final player = _players.putIfAbsent(sound, _createPlayer);
      await _prepareReplay(player, sound);
      await player.play(AssetSource(asset), mode: PlayerMode.lowLatency);
    } catch (e) {
      // Jamais bloquant : un son absent ne doit pas casser le flux appelant.
      if (kDebugMode) {
        debugPrint('[SoundService] échec lecture $asset : $e');
      }
    }
  }

  /// Joue le son de démarrage de la carte, au plus une fois par lancement.
  Future<void> playMapStartOnce() async {
    if (_mapStartPlayed) return;
    _mapStartPlayed = true;
    await play(AppSound.mapStart);
  }

  /// Libère les lecteurs natifs (appelé à la fermeture de l'application ou
  /// entre deux tests).
  Future<void> dispose() async {
    final players = _players.values.toList();
    _players.clear();
    _configuredPlayers.clear();
    _lastPlayed.clear();
    _mapStartPlayed = false;
    for (final player in players) {
      try {
        await player.dispose();
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[SoundService] échec libération lecteur : $e');
        }
      }
    }
  }

  // --------------------------------------------------------------------------
  // Privé
  // --------------------------------------------------------------------------

  /// Crée un lecteur configuré pour StreetPhare.
  ///
  /// ⚠️ `audioplayers` 6.x installe par défaut un `FramePositionUpdater`
  /// (constructeur de `AudioPlayer`) qui **se réenregistre sur
  /// `SchedulerBinding.scheduleFrameCallback` à chaque image** tant qu'il
  /// tourne. Il est démarré par `play()`/`resume()` et n'est arrêté que par
  /// l'événement `onPlayerComplete`… or en [PlayerMode.lowLatency] (SoundPool)
  /// le backend n'émet JAMAIS cet événement (cf. [_prepareReplay]) :
  /// l'updater tournait donc indéfiniment, demandant une image 60 fois par
  /// seconde en permanence — application au repos comprise (≈1 cœur de CPU en
  /// continu, raster inclus, et ANR sur les mobiles d'entrée de gamme).
  ///
  /// StreetPhare ne consomme jamais `onPositionChanged` : l'updater de
  /// position est donc désactivé (`positionUpdater = null`), ce qui libère
  /// aussi le `MethodChannel` `getCurrentPosition` appelé à chaque image.
  AudioPlayer _createPlayer() {
    final player = _playerFactory();
    player.positionUpdater = null;
    return player;
  }

  /// Remet [player] dans un état « prêt à rejouer » avant CHAQUE lecture.
  ///
  /// ⚠️ Android + [PlayerMode.lowLatency] (SoundPool) : le backend n'émet
  /// jamais d'événement de fin de lecture — documentation du plugin :
  /// « In this mode the backend won't fire any duration, position or playback
  /// completion events. This means you are responsible for stopping the
  /// player. » (`PlayerMode.lowLatency`).
  ///
  /// Sans ce nettoyage, le drapeau natif `playing` reste à `true` après la
  /// première lecture, et `WrappedPlayer.play()` — qui commence par
  /// `if (!playing && !released) return` — ignore TOUTES les lectures
  /// suivantes : un son ne sortait qu'UNE SEULE FOIS par lancement, et
  /// basculer le réglage « Sons de l'application » n'y changeait rien (les
  /// lecteurs restaient bloqués).
  ///
  /// [ReleaseMode.stop] : `stop()` libère le flux SoundPool mais conserve
  /// l'échantillon chargé (`soundId` non libéré, contrairement au mode
  /// `release` par défaut) → le rejeu est immédiat, sans rechargement ni
  /// nouvelle copie de l'asset.
  Future<void> _prepareReplay(AudioPlayer player, AppSound sound) async {
    if (_configuredPlayers.add(sound)) {
      await player.setReleaseMode(ReleaseMode.stop);
    }
    await player.stop();
  }

  /// Sons activés ? (réglage « Sons de l'application », vrai par défaut).
  bool get _isEnabled =>
      _enabledOverride?.call() ??
      AppPreferencesStore.instance.value.soundEffectsEnabled;

  /// Application au premier plan ? (en arrière-plan, les notifications
  /// système portent déjà le son).
  bool get _isInForeground {
    final override = _foregroundOverride;
    if (override != null) return override();
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  /// Vrai si [sound] a été joué il y a moins que son intervalle minimal.
  bool _isThrottled(AppSound sound) {
    final last = _lastPlayed[sound];
    if (last == null) return false;
    final minInterval = _minIntervals[sound] ?? Duration.zero;
    return _clock().difference(last) < minInterval;
  }
}
