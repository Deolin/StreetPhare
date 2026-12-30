// lib/features/map/presentation/widgets/map_controls.dart
//
// Contrôles et tiroirs de l'écran carte.
//
// Extrait de `map_screen.dart` le 30/12/2026 (audit §2.1 — découpage du
// fichier monolithique). Comportement inchangé : seuls les noms des classes
// ont été rendus publics (`_Foo` -> `MapFoo`) pour être partagés.

import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../../../core/theme/streetphare_theme.dart';

class MapActionFab extends StatelessWidget {
  const MapActionFab({
    super.key,
    required this.icon,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.onPressed,
    this.borderColor,
  });

  final IconData icon;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color? borderColor;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 6,
      shadowColor: backgroundColor.withValues(alpha: 0.4),
      borderRadius: BorderRadius.circular(16),
      color: backgroundColor,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: borderColor != null
                ? Border.all(color: borderColor!, width: 1.5)
                : null,
          ),
          child: Icon(icon, color: foregroundColor, size: 24),
        ),
      ),
    );
  }
}

class MapCircleIconButton extends StatelessWidget {
  const MapCircleIconButton(
      {super.key, required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: StreetPhareTheme.surface.withValues(alpha: 0.85),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Icon(icon, color: StreetPhareTheme.textPrimary, size: 22),
        ),
      ),
    );
  }
}

// ============================================================================
// Widget option de transport (popup)
// ============================================================================

class MapTransportOption extends StatelessWidget {
  const MapTransportOption({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: StreetPhareTheme.primary.withValues(alpha: 0.15),
          foregroundColor: StreetPhareTheme.textPrimary,
          padding: const EdgeInsets.symmetric(vertical: 12),
        ),
        icon: Icon(icon, size: 20),
        label: Text(label),
        onPressed: onTap,
      ),
    );
  }
}

// ============================================================================
// Tiroir latéral escamotable (« nav » / « utilitaires »)
// ============================================================================

/// Bord sur lequel le tiroir se replie.
enum MapDrawerEdge { left, right }

/// Tiroir escamotable : un panneau de boutons qui se range automatiquement
/// hors écran sur un bord pour dégager la carte. Seule l'étiquette verticale
/// ([label]) reste visible au bord ; un appui ou un glissement la ramène, et il
/// se replie tout seul après quelques secondes.
class MapEdgeDrawer extends StatefulWidget {
  const MapEdgeDrawer({
    super.key,
    required this.edge,
    required this.label,
    required this.panelWidth,
    required this.child,
  });

  final MapDrawerEdge edge;
  final String label;
  final double panelWidth;
  final Widget child;

  @override
  State<MapEdgeDrawer> createState() => MapEdgeDrawerState();
}

class MapEdgeDrawerState extends State<MapEdgeDrawer>
    with SingleTickerProviderStateMixin {
  bool _open = false;
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  late final Animation<double> _slide =
      CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
  Timer? _autoHide;

  bool get _isRight => widget.edge == MapDrawerEdge.right;

  @override
  void dispose() {
    _autoHide?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _toggle() => _open ? _hide() : _show();

  void _show() {
    _autoHide?.cancel();
    setState(() => _open = true);
    _controller.forward();
    _autoHide = Timer(const Duration(seconds: 5), _hide);
  }

  void _hide() {
    _autoHide?.cancel();
    if (!_open) return;
    setState(() => _open = false);
    _controller.reverse();
  }

  void _onDragEnd(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    // Tirer vers l'intérieur de l'écran → ouvrir ; pousser dehors → ranger.
    if ((_isRight && v < -200) || (!_isRight && v > 200)) {
      _show();
    } else if ((_isRight && v > 200) || (!_isRight && v < -200)) {
      _hide();
    }
  }

  Widget _buildHandle() {
    return Material(
      color: StreetPhareTheme.surface.withValues(alpha: 0.9),
      borderRadius: BorderRadius.horizontal(
        left: _isRight ? const Radius.circular(10) : Radius.zero,
        right: _isRight ? Radius.zero : const Radius.circular(10),
      ),
      child: SizedBox(
        width: 30,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RotatedBox(
                quarterTurns: _isRight ? 1 : 3,
                child: Text(
                  widget.label.toUpperCase(),
                  style: TextStyle(
                    color: StreetPhareTheme.primary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Icon(
                _open
                    ? (_isRight ? Icons.chevron_right : Icons.chevron_left)
                    : (_isRight ? Icons.chevron_left : Icons.chevron_right),
                size: 16,
                color: StreetPhareTheme.primary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final handle = _buildHandle();
    final panel = SizedBox(width: widget.panelWidth, child: widget.child);

    return Positioned(
      top: 0,
      bottom: 0,
      left: _isRight ? null : 0,
      right: _isRight ? 0 : null,
      child: Align(
        alignment: _isRight ? Alignment.centerRight : Alignment.centerLeft,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          onHorizontalDragEnd: _onDragEnd,
          child: AnimatedBuilder(
            animation: _slide,
            builder: (context, _) {
              // 0 (fermé) → 1 (ouvert) : le panneau sort de l'écran.
              final dx = (_isRight ? widget.panelWidth : -widget.panelWidth) *
                  (1 - _slide.value);
              return Transform.translate(
                offset: Offset(dx, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: _isRight ? [handle, panel] : [panel, handle],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
