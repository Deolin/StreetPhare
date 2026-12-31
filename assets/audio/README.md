# Assets audio — effets sonores de l'application

Ce dossier contient les effets sonores (SFX) de StreetPhare et leur source de
vérité tonale.

## Fichiers

| Fichier | Rôle |
|---|---|
| `sourceaudio.js` | **Source de vérité** des tonalités (script Web Audio d'origine). Stub de démonstration avec boutons HTML : il n'est **pas** embarqué dans l'application. |
| `sfx_welcome_long_*.wav` | Son de démarrage, joué quand la carte apparaît (1× par lancement) |
| `sfx_danger_*.wav` | Nouvelle alerte (signalement) reçue |
| `sfx_info_*.wav` | Nouveau message Hive reçu |
| `sfx_streetphare_alert_*.wav` | Alerte panic collective (« danger collectif ») |

Chaque son existe en **deux variantes**, comme dans `sourceaudio.js` :

* `neutral` → skin **classique** (`AppSkin.defaultSkin`) ;
* `harmonic` → skin **« Mars Attacks »** (`AppSkin.marsAttacks`).

## Format

WAV **PCM 16 bits, mono, 44 100 Hz**, silence de queue rogné et fondu de sortie
de 40 ms. Les niveaux relatifs entre sons sont ceux du script d'origine (le
« info neutral » est volontairement très doux : sa porteuse traverse un
bandpass étroit centré à 1 950 Hz).

## Régénérer les WAV

Les WAV sont **générés** (jamais édités à la main) à partir des tonalités de
`sourceaudio.js` :

```bash
node scripts/generate_audio_assets.mjs          # (re)génère les 8 WAV
node scripts/generate_audio_assets.mjs --check  # vérifie que les WAV sont à jour
```

`scripts/generate_audio_assets.mjs` embarque un mini-moteur Web Audio hors-ligne
(oscillateurs bande-limitée, biquads, lignes de retard avec feedback, bruit) et
joue les mêmes graphes que `sourceaudio.js` : fréquences, durées, gains et
filtres sont identiques (seul le bruit des transitoires est rendu déterministe
via une graine fixe).

Toute modification des tonalités doit être reportée dans
`scripts/generate_audio_assets.mjs` puis suivie d'une régénération + mise à jour
de la liste `assets:` de `pubspec.yaml` si un fichier est ajouté/renommé.

## Lecture dans l'application

`lib/services/sound_service.dart` (service `SoundService`) :

* choisit la variante selon le skin actif ;
* respecte le réglage **Réglages → Alertes & autonomie → Sons de
  l'application** (`AppPreferences.soundEffectsEnabled`) ;
* ne joue qu'au premier plan (en arrière-plan, ce sont les notifications
  système qui portent le son) ;
* applique un délai anti-spam par son (1 s message / 1,5 s alerte / 3 s panic).
