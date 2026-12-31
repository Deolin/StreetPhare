// lib/features/map/presentation/widgets/welcome_greeting_toast.dart
//
// Petit message de bienvenue éphémère affiché par-dessus la carte au démarrage
// de l'application, en même temps que le son de démarrage
// (`SoundService.playMapStartOnce` dans `onMapReady` de `map_screen.dart`).
//
// Comportement :
//   * insertion dans l'overlay RACINE : le toast survit à la construction de
//     la carte et n'ajoute aucun état à `MapScreen` ;
//   * apparition (fondu + glissement depuis le haut), maintien pendant
//     [visibleFor] (3 s par défaut) puis disparition — il se retire ensuite de
//     l'overlay (`OverlayEntry.remove`) : aucun widget résiduel ;
//   * `IgnorePointer` : il ne bloque jamais la carte (déplacement, boutons) ;
//   * `Semantics(liveRegion: true)` : annoncé par les lecteurs d'écran.
//
// Le texte vient de `GreetingService` (choix aléatoire adapté à l'usage).

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/streetphare_theme.dart';

/// Durée d'affichage par défaut du message de bienvenue.
const Duration kWelcomeGreetingDuration = Duration(seconds: 3);

/// Affiche [message] pendant [visibleFor] puis le retire.
///
/// Sans effet si [message] est vide ou si aucun overlay n'est disponible
/// (widget test isolé, contexte non monté) : l'appel est toujours sûr.
void showWelcomeGreetingToast(
  BuildContext context, {
  required String message,
  Duration visibleFor = kWelcomeGreetingDuration,
}) {
  if (message.trim().isEmpty) return;
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => WelcomeGreetingToast(
      message: message,
      visibleFor: visibleFor,
      onDismissed: () {
        if (entry.mounted) entry.remove();
      },
    ),
  );
  overlay.insert(entry);
}

/// Toast de bienvenue : bulle arrondie en haut de l'écran, 3 secondes.
class WelcomeGreetingToast extends StatefulWidget {
  const WelcomeGreetingToast({
    super.key,
    required this.message,
    required this.onDismissed,
    this.visibleFor = kWelcomeGreetingDuration,
  });

  /// Texte à afficher (déjà traduit).
  final String message;

  /// Appelé une seule fois, après l'animation de disparition.
  final VoidCallback onDismissed;

  /// Durée d'affichage avant disparition.
  final Duration visibleFor;

  @override
  State<WelcomeGreetingToast> createState() => _WelcomeGreetingToastState();
}

class _WelcomeGreetingToastState extends State<WelcomeGreetingToast>
    with SingleTickerProviderStateMixin {
  static const Duration _fadeIn = Duration(milliseconds: 260);
  static const Duration _fadeOut = Duration(milliseconds: 340);

  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  Timer? _dismissTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: _fadeIn,
      reverseDuration: _fadeOut,
    );
    final curve =
        CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    _opacity = curve;
    _slide = Tween<Offset>(
      begin: const Offset(0, -0.35),
      end: Offset.zero,
    ).animate(curve);

    _controller.forward();
    _dismissTimer = Timer(widget.visibleFor, _dismiss);
  }

  /// Lance la disparition puis prévient le parent (retrait de l'overlay).
  Future<void> _dismiss() async {
    if (!mounted) return;
    await _controller.reverse();
    if (!mounted) return;
    widget.onDismissed();
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.maybeOf(context);
    final topInset = (media?.padding.top ?? 0) + 16;

    return Positioned(
      top: topInset,
      left: 16,
      right: 16,
      child: IgnorePointer(
        child: FadeTransition(
          opacity: _opacity,
          child: SlideTransition(
            position: _slide,
            child: Center(
              child: Semantics(
                liveRegion: true,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: StreetPhareTheme.surface,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: StreetPhareTheme.primary.withValues(alpha: 0.55),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.35),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Text(
                    widget.message,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: StreetPhareTheme.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
