// lib/features/map/presentation/widgets/map_dialogs.dart
//
// Bottom sheets / dialogues de l'écran carte.
//
// Extrait de `map_screen.dart` le 30/12/2026 (audit §2.1 — découpage du
// fichier monolithique). Comportement inchangé : seuls les noms des classes
// ont été rendus publics (`_Foo` -> `MapFoo`) pour être partagés.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import '../../../../core/i18n/app_locale.dart';
import '../../../../core/theme/streetphare_theme.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../events/domain/models/event_model.dart';
import '../../../routing/domain/models/route_result.dart';
import '../../../settings/data/app_preferences_store.dart';
import '../../../settings/presentation/settings_categories.dart';
import '../../../settings/presentation/settings_screen.dart';
import 'map_event_colors.dart';

// ============================================================================
// Sélecteur de destination (bottom sheet)
// ============================================================================

class MapDestinationSelectorSheet extends StatelessWidget {
  const MapDestinationSelectorSheet(
      {super.key, required this.events, required this.strings});
  final List<EventModel> events;
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppPreferences>(
      valueListenable: AppPreferencesStore.instance,
      builder: (context, prefs, _) {
        return Container(
          decoration: BoxDecoration(
            color: StreetPhareTheme.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color:
                          StreetPhareTheme.textSecondary.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Icon(Icons.my_location,
                        color: StreetPhareTheme.primary, size: 22),
                    const SizedBox(width: 10),
                    Text(
                      strings.mapDestinationObjective,
                      style: TextStyle(
                        color: StreetPhareTheme.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  strings.mapDestinationLongPressHint,
                  style: TextStyle(
                    color: StreetPhareTheme.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 12),
                RadioGroup<RouteDestinationType>(
                  groupValue: prefs.routeDestinationType,
                  onChanged: (v) {
                    if (v == null) return;
                    AppPreferencesStore.instance.setRouteDestination(v);
                    // Ferme le sélecteur et signale le changement pour
                    // déclencher le recalcul de l'itinéraire.
                    Navigator.of(context).pop(v);
                  },
                  child: Column(
                    children: [
                      for (final type in RouteDestinationType.values)
                        RadioListTile<RouteDestinationType>(
                          value: type,
                          title: Text(
                            type.label,
                            style: TextStyle(
                              color: StreetPhareTheme.textPrimary,
                              fontSize: 14,
                            ),
                          ),
                          subtitle: Text(
                            type.description,
                            style: TextStyle(
                              color: StreetPhareTheme.textSecondary,
                              fontSize: 11,
                            ),
                          ),
                          activeColor: StreetPhareTheme.primary,
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                        ),
                    ],
                  ),
                ),
                if (events.length > 1) ...[
                  const Divider(height: 20),
                  Text(
                    strings.mapActiveEvent,
                    style: TextStyle(
                      color: StreetPhareTheme.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  RadioGroup<int>(
                    groupValue: prefs.activeEventIndex,
                    onChanged: (v) {
                      if (v == null) return;
                      AppPreferencesStore.instance.setActiveEventIndex(v);
                    },
                    child: Column(
                      children: [
                        for (int i = 0; i < events.length; i++)
                          RadioListTile<int>(
                            value: i,
                            title: Text(
                              events[i].title,
                              style: TextStyle(
                                color:
                                    kMapEventColors[i % kMapEventColors.length],
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            activeColor:
                                kMapEventColors[i % kMapEventColors.length],
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                          ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(strings.close),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ============================================================================
// Dialogues d'alerte de l'écran carte (palier 2 du découpage, 30/12/2026)
// ============================================================================

/// Dialogue « aucun événement chargé » (verrouillage de l'ajout d'événement) :
/// propose d'ouvrir directement les Paramètres sur la section « Événements ».
void showEventNoEventWarningDialog(BuildContext context) {
  final s = lookupAppLocalizations(AppLocale.instance.value.locale);
  if (!context.mounted) return;
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: StreetPhareTheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          Icon(Icons.event_busy, color: StreetPhareTheme.primary, size: 26),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              s.mapAddEventWarning,
              style: TextStyle(
                color: StreetPhareTheme.textPrimary,
                fontSize: 16,
              ),
            ),
          ),
        ],
      ),
      content: Text(
        s.mapAddEventWarning,
        style: TextStyle(
          color: StreetPhareTheme.textSecondary,
          fontSize: 14,
        ),
      ),
      actions: [
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: StreetPhareTheme.primary,
          ),
          onPressed: () {
            Navigator.of(ctx).pop();
            // Raccourci direct : Paramètres (accueil) avec surbrillance
            // clignotante sur la section « Événements ».
            unawaited(SettingsScreen.openAt(
              context,
              section: SettingsSectionId.events,
            ));
          },
          child: Text(
            s.mapAddEventButton,
            style: const TextStyle(color: Colors.black),
          ),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(s.cancel,
              style: TextStyle(color: StreetPhareTheme.textSecondary)),
        ),
      ],
    ),
  );
}

/// Dialogue fort « Descendez à l'arrêt suivant » (avant-dernier arrêt).
void showTransitAlightDialog(BuildContext context, RouteTransitLeg leg) {
  if (!context.mounted) return;
  final alight = (leg.toName ?? '').trim();
  final penultimate = leg.penultimateStop?.name.trim() ?? '';
  final line = leg.lineName?.trim() ?? '';
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Row(
        children: [
          Icon(Icons.directions_bus, color: Color(0xFFE65100), size: 28),
          SizedBox(width: 10),
          Expanded(child: Text('Descendez à l\'arrêt suivant')),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            alight.isEmpty ? 'Arrêt suivant' : alight,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            penultimate.isEmpty
                ? 'Vous êtes à l\'avant-dernier arrêt du trajet.'
                : 'Vous venez de passer : $penultimate.',
          ),
          if (line.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Ligne $line — préparez-vous à descendre.'),
          ],
        ],
      ),
      actions: [
        ElevatedButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

/// Popup d'avertissement « entorse au code de la route » : l'itinéraire
/// franchit des portions restreintes (surlignées en rouge sur la carte).
void showRoadViolationWarningDialog(
  BuildContext context,
  List<RestrictedSegment> segments,
) {
  if (!context.mounted) return;
  final reasons = segments.map((s) => s.reason).toSet().join(', ');
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: StreetPhareTheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          const Icon(Icons.warning_amber, color: Color(0xFFFF6F00), size: 26),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Entorse au code de la route',
              style: TextStyle(
                color: StreetPhareTheme.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      content: Text(
        'L\'itinéraire calculé franchit ${segments.length} portion(s) '
        'restreinte(s) : $reasons.\n\n'
        'Ces portions sont surlignées en rouge sur la carte.',
        style: TextStyle(
          color: StreetPhareTheme.textSecondary,
          fontSize: 13,
          height: 1.4,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(
            'Compris',
            style: TextStyle(color: StreetPhareTheme.primary),
          ),
        ),
      ],
    ),
  );
}
