// test/sound_service_test.dart
//
// Tests unitaires de SoundService : variante sonore selon le skin, réglage
// « Sons de l'application », premier plan, anti-spam, son de démarrage unique
// et rejeu fiable d'un même son (SoundPool Android / mode lowLatency).

import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_streetphare/core/theme/app_skin.dart';
import 'package:flutter_streetphare/core/theme/skin_controller.dart';
import 'package:flutter_streetphare/features/settings/data/app_preferences_store.dart';
import 'package:flutter_streetphare/services/sound_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

/// Lecteur factice : enregistre les lectures demandées.
class _MockAudioPlayer extends Mock implements AudioPlayer {}

void main() {
  setUpAll(() {
    registerFallbackValue(AssetSource('audio/sfx_fallback.wav'));
    registerFallbackValue(ReleaseMode.stop);
  });

  late List<_MockAudioPlayer> players;
  late List<AssetSource> played;
  late DateTime now;

  /// Journal ordonné des appels reçus par les lecteurs factices.
  late List<String> calls;

  _MockAudioPlayer newPlayer() {
    final player = _MockAudioPlayer();
    when(() => player.play(any<Source>(), mode: any(named: 'mode')))
        .thenAnswer((invocation) async {
      played.add(invocation.positionalArguments.first as AssetSource);
      calls.add('play');
    });
    when(() => player.stop()).thenAnswer((_) async => calls.add('stop'));
    when(() => player.setReleaseMode(any())).thenAnswer((invocation) async {
      calls.add('releaseMode:${invocation.positionalArguments.first}');
    });
    when(() => player.dispose()).thenAnswer((_) async {});
    players.add(player);
    return player;
  }

  SoundService buildService({
    bool Function()? enabled,
    bool Function()? foreground,
  }) =>
      SoundService.forTesting(
        playerFactory: newPlayer,
        enabledOverride: enabled ?? () => true,
        foregroundOverride: foreground ?? () => true,
        clock: () => now,
      );

  setUp(() {
    players = <_MockAudioPlayer>[];
    played = <AssetSource>[];
    calls = <String>[];
    now = DateTime(2026, 1, 1, 12);
    SkinController.instance.value = AppSkin.defaultSkin;
  });

  tearDown(() {
    SkinController.instance.value = AppSkin.defaultSkin;
  });

  group('assets', () {
    test('chaque son existe en deux variantes et est déclaré dans pubspec', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      for (final sound in AppSound.values) {
        for (final skin in AppSkin.values) {
          final asset = SoundService.assetFor(sound, skin);
          expect(
            File('assets/$asset').existsSync(),
            isTrue,
            reason: 'Fichier manquant : assets/$asset',
          );
          expect(
            pubspec.contains('- assets/$asset'),
            isTrue,
            reason: 'Asset non déclaré dans pubspec.yaml : assets/$asset',
          );
        }
      }
    });

    test('le skin choisit la variante (neutral / harmonic)', () {
      expect(
        SoundService.assetFor(AppSound.mapStart, AppSkin.defaultSkin),
        'audio/sfx_welcome_long_neutral.wav',
      );
      expect(
        SoundService.assetFor(AppSound.mapStart, AppSkin.marsAttacks),
        'audio/sfx_welcome_long_harmonic.wav',
      );
      expect(
        SoundService.assetFor(AppSound.alert, AppSkin.defaultSkin),
        'audio/sfx_danger_neutral.wav',
      );
      expect(
        SoundService.assetFor(AppSound.message, AppSkin.marsAttacks),
        'audio/sfx_info_harmonic.wav',
      );
      expect(
        SoundService.assetFor(AppSound.panic, AppSkin.marsAttacks),
        'audio/sfx_streetphare_alert_harmonic.wav',
      );
    });
  });

  group('play()', () {
    test('joue l\'asset de la variante du skin actif', () async {
      final service = buildService();

      await service.play(AppSound.alert);
      expect(played.single.path, 'audio/sfx_danger_neutral.wav');

      SkinController.instance.value = AppSkin.marsAttacks;
      now = now.add(const Duration(seconds: 10));
      await service.play(AppSound.alert);
      expect(played.last.path, 'audio/sfx_danger_harmonic.wav');
    });

    test(
        'désactive l\'updater de position : pas de FramePositionUpdater qui '
        'redemande une image à chaque frame (SoundPool)', () async {
      // `audioplayers` 6.x arme par défaut un `FramePositionUpdater` qui
      // rappelle `SchedulerBinding.scheduleFrameCallback` à chaque image et
      // n'est arrêté que par `onPlayerComplete` — jamais émis en
      // PlayerMode.lowLatency → 60 images/s en continu, même app au repos.
      final service = buildService();

      await service.play(AppSound.alert);

      verify(() => players.single.positionUpdater = null).called(1);
    });

    test('un lecteur par son : deux sons différents se superposent', () async {
      final service = buildService();

      await service.play(AppSound.alert);
      await service.play(AppSound.message);

      expect(players.length, 2);
      expect(played.length, 2);
    });

    test('réutilise le même lecteur pour un même son', () async {
      final service = buildService();

      await service.play(AppSound.alert);
      now = now.add(const Duration(seconds: 5));
      await service.play(AppSound.alert);

      expect(players.length, 1);
      expect(played.length, 2);
    });

    test('ne joue rien si les sons de l\'application sont coupés', () async {
      final service = buildService(enabled: () => false);

      await service.play(AppSound.mapStart);
      await service.play(AppSound.alert);
      await service.play(AppSound.message);
      await service.play(AppSound.panic);

      expect(played, isEmpty);
      expect(players, isEmpty);
    });

    test('ne joue rien en arrière-plan', () async {
      final service = buildService(foreground: () => false);

      await service.play(AppSound.alert);
      await service.play(AppSound.message);

      expect(played, isEmpty);
    });

    test('anti-spam : un même son n\'est pas rejoué immédiatement', () async {
      final service = buildService();

      await service.play(AppSound.alert);
      now = now.add(const Duration(milliseconds: 500));
      await service.play(AppSound.alert);
      expect(played.length, 1);

      // Après l'intervalle minimal (1,5 s), le son est rejoué.
      now = now.add(const Duration(milliseconds: 1100));
      await service.play(AppSound.alert);
      expect(played.length, 2);
    });

    test('une erreur du lecteur n\'interrompt pas l\'appelant', () async {
      final service = SoundService.forTesting(
        playerFactory: () {
          final player = _MockAudioPlayer();
          when(() => player.play(any<Source>(), mode: any(named: 'mode')))
              .thenThrow(Exception('plugin indisponible'));
          when(() => player.stop()).thenAnswer((_) async {});
          when(() => player.setReleaseMode(any())).thenAnswer((_) async {});
          return player;
        },
        enabledOverride: () => true,
        foregroundOverride: () => true,
        clock: () => now,
      );

      await expectLater(service.play(AppSound.alert), completes);
    });

    test(
        'rejoue un son déjà joué : le lecteur est remis à zéro avant chaque '
        'lecture (SoundPool Android)', () async {
      // Android + PlayerMode.lowLatency (SoundPool) : le plugin n'émet aucun
      // événement de fin de lecture, donc son drapeau natif `playing` reste à
      // true et `WrappedPlayer.play()` ignore toutes les lectures suivantes.
      // Sans stop() préalable, un son ne sortait qu'une seule fois.
      final service = buildService();

      await service.play(AppSound.alert);
      now = now.add(const Duration(seconds: 5));
      await service.play(AppSound.alert);
      now = now.add(const Duration(seconds: 5));
      await service.play(AppSound.alert);

      expect(played.length, 3);

      // Un seul lecteur, remis à zéro AVANT chaque lecture ; le mode de
      // libération n'est réglé qu'une seule fois (il conserve l'échantillon
      // SoundPool chargé → rejeu immédiat).
      expect(players, hasLength(1));
      expect(calls, <String>[
        'releaseMode:ReleaseMode.stop',
        'stop',
        'play',
        'stop',
        'play',
        'stop',
        'play',
      ]);
    });
  });

  group('playMapStartOnce()', () {
    test('le son de démarrage n\'est joué qu\'une fois par lancement',
        () async {
      final service = buildService();

      await service.playMapStartOnce();
      await service.playMapStartOnce();
      await service.playMapStartOnce();

      expect(played.length, 1);
      expect(played.single.path, 'audio/sfx_welcome_long_neutral.wav');
    });

    test('le son de démarrage suit le skin actif', () async {
      SkinController.instance.value = AppSkin.marsAttacks;
      final service = buildService();

      await service.playMapStartOnce();

      expect(played.single.path, 'audio/sfx_welcome_long_harmonic.wav');
    });
  });

  group('préférence « Sons de l\'application »', () {
    test('activée par défaut et persistée dans le JSON', () {
      const prefs = AppPreferences();
      expect(prefs.soundEffectsEnabled, isTrue);

      final json = prefs.copyWith(soundEffectsEnabled: false).toJson();
      expect(json['soundEffects'], isFalse);
      expect(AppPreferences.fromJson(json).soundEffectsEnabled, isFalse);
    });
  });
}
