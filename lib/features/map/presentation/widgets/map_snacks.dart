// lib/features/map/presentation/widgets/map_snacks.dart
//
// SnackBars (retours transitoires) de l'écran carte.
//
// Extrait de `map_screen.dart` le 30/12/2026 (audit §2.1 — palier 2). Ces
// méthodes ne lisaient aucun champ de `_MapScreenState` : elles prennent
// désormais le `BuildContext` en paramètre et vérifient `context.mounted`
// (équivalent du `mounted` du State) avant d'afficher. Comportement inchangé.

import 'package:material_ui/material_ui.dart';

import '../../../../core/i18n/app_locale.dart';
import '../../../../core/theme/streetphare_theme.dart';
import '../../../../l10n/app_localizations.dart';

/// SnackBar « Route Safe : calcul en cours » (spinner), orange en mode
/// [isFailover] (bascule sur le routeur de secours).
void showRouteSafeProgressSnack(
  BuildContext context,
  String message, {
  bool isFailover = false,
}) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        backgroundColor:
            isFailover ? const Color(0xFFFF6F00) : StreetPhareTheme.surface,
        duration: const Duration(seconds: 4),
        behavior: SnackBarBehavior.floating,
        content: Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                valueColor: AlwaysStoppedAnimation<Color>(
                  isFailover ? Colors.white : StreetPhareTheme.primary,
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color:
                      isFailover ? Colors.white : StreetPhareTheme.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
}

/// SnackBar d'erreur « aucune destination » (rouge, 4 s).
void showNoDestinationErrorSnack(BuildContext context, {String? message}) {
  final s = lookupAppLocalizations(AppLocale.instance.value.locale);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        backgroundColor: StreetPhareTheme.danger,
        duration: const Duration(seconds: 4),
        behavior: SnackBarBehavior.floating,
        content: Row(
          children: [
            const Icon(Icons.error_outline, color: Colors.white, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message ?? s.mapNoDestinationError,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
}

/// Message visuel (SnackBar) pour l'approche de l'arrivée de descente.
void showTransitSnack(BuildContext context, String message,
    {bool strong = false}) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        backgroundColor:
            strong ? StreetPhareTheme.danger : const Color(0xFFE65100),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 5),
        content: Row(
          children: [
            Icon(
              strong ? Icons.directions_bus : Icons.notifications_active,
              color: Colors.white,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
}

/// Affiche un message quand la limite serveur de chargement des tuiles est
/// atteinte pour cet utilisateur (429 TILE_RATE_LIMITED).
void showTileRateLimitedSnack(BuildContext context, Duration? waitFor) {
  if (!context.mounted) return;
  final String message = waitFor != null
      ? 'Limite de chargement de carte atteinte. Patientez environ '
          '${waitFor.inMinutes} minute(s) avant de charger de nouvelles '
          'zones de la carte.'
      : 'Limite de chargement de carte atteinte. Patientez quelques '
          'minutes avant de charger de nouvelles zones de la carte.';
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 8),
      ),
    );
}

/// SnackBar de confirmation / d'erreur d'un signalement (icône + couleur).
void showReportSnackBar(
  BuildContext context,
  String message, {
  required IconData icon,
  required Color backgroundColor,
}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      backgroundColor: backgroundColor,
      content: Row(
        children: [
          Icon(icon, color: Colors.white),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
      duration: const Duration(seconds: 4),
      behavior: SnackBarBehavior.floating,
    ),
  );
}
