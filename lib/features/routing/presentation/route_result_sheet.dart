// lib/features/routing/presentation/route_result_sheet.dart
//
// Feuille d'ancrage présentant le(s) itinéraire(s) calculé(s) par
// le moteur "Safe Path".
//
// Comportement UI v2.1 (Juste-à-Temps / Lazy Loading) :
//   * Affiche UNIQUEMENT le chemin RECOMMANDÉ dès le premier calcul.
//   * Un bouton "Routes alternatives" est présent MAIS les alternatives
//     ne sont calculées QUE lorsque l'utilisateur appuie sur ce bouton
//     (via [RouteResultSheet.onRequestAlternatives] : tracé réellement
//     différent — la 2e route la moins longue).
//   * Pendant le calcul des alternatives : overlay de chargement.
//   * Les alternatives calculées remplacent le bouton et affichent
//     la liste des autres itinéraires ; l'aperçu suit la sélection.

import 'dart:math' as math;

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/i18n/app_locale.dart';
import '../../../core/network/osm_tile_headers.dart';
import '../../../core/theme/streetphare_theme.dart';
import '../../../l10n/app_localizations.dart';
import '../../../network/network_config.dart';
import '../../map/local_first_tile_provider.dart';
import '../core/models/routing_profile.dart';
import '../domain/models/route_result.dart';

/// Callback asynchrone pour charger les alternatives à la demande.
typedef AlternativesLoader = Future<List<RouteResult>> Function();

/// Mode de transport pour le calcul d'itinéraire.
///
/// Ce type est le contrat canonique « 3 modes » de l'application :
/// `pedestrian` (piéton), `car` (voiture), `transit` (transports en commun).
/// Il projette vers/depuis le [RoutingProfile] interne (qui conserve les
/// valeurs supplémentaires `bicycle` et `emergency` pour rétro-compatibilité).
enum TransportMode {
  pedestrian,
  car,
  transit;

  IconData get icon {
    switch (this) {
      case TransportMode.pedestrian:
        return Icons.directions_walk;
      case TransportMode.car:
        return Icons.directions_car;
      case TransportMode.transit:
        return Icons.directions_bus;
    }
  }

  String label(AppLocalizations s) {
    switch (this) {
      case TransportMode.pedestrian:
        return s.transportModePedestrian;
      case TransportMode.car:
        return s.transportModeCar;
      case TransportMode.transit:
        return s.transportModeTransit;
    }
  }

  /// Projette ce mode sur le [RoutingProfile] interne correspondant.
  RoutingProfile toRoutingProfile() => switch (this) {
        TransportMode.pedestrian => RoutingProfile.pedestrian,
        TransportMode.car => RoutingProfile.vehicle,
        TransportMode.transit => RoutingProfile.transit,
      };

  /// Convertit un [RoutingProfile] interne vers ce mode canonique.
  ///
  /// `bicycle` est assimilé au piéton (mode doux) et `emergency` à la voiture
  /// (mode motorisé).
  static TransportMode fromRoutingProfile(RoutingProfile p) => switch (p) {
        RoutingProfile.pedestrian => TransportMode.pedestrian,
        RoutingProfile.bicycle => TransportMode.pedestrian,
        RoutingProfile.vehicle => TransportMode.car,
        RoutingProfile.emergency => TransportMode.car,
        RoutingProfile.transit => TransportMode.transit,
      };

  /// Parse un mode depuis sa représentation « fil ».
  ///
  /// Toute valeur inconnue retombe sur [pedestrian] (sécurité : ne jamais
  /// produire un tracé voiture par défaut).
  static TransportMode fromWire(String value) => switch (value) {
        'car' => TransportMode.car,
        'transit' => TransportMode.transit,
        'pedestrian' => TransportMode.pedestrian,
        _ => TransportMode.pedestrian,
      };

  /// Représentation « fil » stable (JSON / logs / paramètres serveur).
  String get wire => switch (this) {
        TransportMode.pedestrian => 'pedestrian',
        TransportMode.car => 'car',
        TransportMode.transit => 'transit',
      };
}

class RouteResultSheet extends StatefulWidget {
  const RouteResultSheet({
    super.key,
    required this.routes,
    this.onRequestAlternatives,
    this.warnings = const [],
  });

  /// Liste des itinéraires (le premier = recommandé, les suivants = alternatives
  /// pré-calculées). Si [onRequestAlternatives] est fourni, les alternatives
  /// ne sont chargées que sur demande (JIT).
  final List<RouteResult> routes;

  /// Callback appelé quand l'utilisateur demande les alternatives.
  /// Si null, les alternatives de [routes] sont affichées directement.
  final AlternativesLoader? onRequestAlternatives;

  /// Avertissements non bloquants à afficher (ex : transports en commun
  /// indisponibles → itinéraire piéton de repli, réseau local partiel…).
  final List<String> warnings;

  /// Affiche la feuille d'ancrage modale.
  ///
  /// [routes] : itinéraires pré-calculés (ou [primary only]).
  /// [onRequestAlternatives] : callback JIT pour les alternatives.
  /// [warnings] : avertissements non bloquants à afficher en bannière.
  static Future<RouteResult?> show(
    BuildContext context, {
    required List<RouteResult> routes,
    AlternativesLoader? onRequestAlternatives,
    List<String> warnings = const [],
  }) {
    return showModalBottomSheet<RouteResult>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => RouteResultSheet(
        routes: routes,
        onRequestAlternatives: onRequestAlternatives,
        warnings: warnings,
      ),
    );
  }

  @override
  State<RouteResultSheet> createState() => _RouteResultSheetState();
}

class _RouteResultSheetState extends State<RouteResultSheet> {
  bool _showAlternatives = false;
  bool _noAlternatives = false;
  bool _loadingAlternatives = false;
  RouteResult? _selected;
  List<RouteResult> _alternatives = const [];

  @override
  void initState() {
    super.initState();
    if (widget.routes.isNotEmpty) _selected = widget.routes.first;
    // Si des alternatives sont déjà dans routes (pas de JIT), on les stocke.
    if (widget.onRequestAlternatives == null && widget.routes.length > 1) {
      _alternatives = widget.routes.skip(1).toList();
    }
  }

  /// Charge les alternatives à la demande (JIT) lorsque l'utilisateur
  /// appuie sur "Routes alternatives".
  Future<void> _loadAlternatives() async {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    if (_loadingAlternatives) return;

    final loader = widget.onRequestAlternatives;
    if (loader == null) {
      // Alternatives déjà disponibles dans routes.
      final alts = widget.routes.skip(1).toList();
      setState(() {
        _alternatives = alts;
        _showAlternatives = alts.isNotEmpty;
        _noAlternatives = alts.isEmpty;
      });
      return;
    }

    setState(() {
      _loadingAlternatives = true;
      _noAlternatives = false;
    });

    try {
      final alts = await loader();
      if (!mounted) return;
      setState(() {
        _alternatives = alts;
        _showAlternatives = alts.isNotEmpty;
        _noAlternatives = alts.isEmpty;
        _loadingAlternatives = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingAlternatives = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(s.routeAlternativesError),
          duration: const Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    if (widget.routes.isEmpty) {
      return _wrap(
        Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            s.routeNotFound,
            textAlign: TextAlign.center,
            style: TextStyle(color: StreetPhareTheme.textSecondary),
          ),
        ),
      );
    }

    final recommended = widget.routes.first;
    final selectedRoute = _selected ?? recommended;

    return _wrap(
      Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── En-tête ─────────────────────────────────────────────────
            Row(
              children: [
                Icon(Icons.shield, color: StreetPhareTheme.primary, size: 22),
                const SizedBox(width: 8),
                Text(
                  s.routeTitle,
                  style: TextStyle(
                    color: StreetPhareTheme.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon:
                      Icon(Icons.close, color: StreetPhareTheme.textSecondary),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // ── Avertissements non bloquants ─────────────────────────────
            if (widget.warnings.isNotEmpty) ...[
              _WarningsBanner(warnings: widget.warnings),
              const SizedBox(height: 8),
            ],

            // ── Mini-carte (aperçu) ──────────────────────────────────────
            // La clé (identité de l'objet RouteResult sélectionné) recrée la
            // mini-carte quand l'utilisateur change d'itinéraire : le cadrage
            // et la rotation sont recalculés sur le tracé sélectionné.
            _MiniRouteMap(
              key: ValueKey<RouteResult>(selectedRoute),
              route: selectedRoute,
            ),
            const SizedBox(height: 12),

            // ── Itinéraire recommandé ────────────────────────────────────
            _RouteTile(
              route: recommended,
              strings: s,
              isSelected: _selected?.id == recommended.id,
              onTap: () => setState(() => _selected = recommended),
              badge: s.routeRecommended,
            ),
            const SizedBox(height: 8),

            // ── Bouton "Routes alternatives" (JIT) ───────────────────────
            if (!_showAlternatives && !_loadingAlternatives) ...[
              // Affiche le bouton si des alternatives peuvent être chargées.
              if (widget.onRequestAlternatives != null ||
                  widget.routes.length > 1)
                TextButton.icon(
                  onPressed: _loadAlternatives,
                  icon: Icon(Icons.alt_route, color: StreetPhareTheme.primary),
                  label: Text(
                    s.routeShowAlternatives,
                    style: TextStyle(color: StreetPhareTheme.primary),
                  ),
                ),
            ],

            // ── Indicateur de chargement des alternatives ────────────────
            if (_loadingAlternatives)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation<Color>(
                            StreetPhareTheme.primary),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      s.routeCalculatingAlternatives,
                      style: TextStyle(
                        color: StreetPhareTheme.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),

            // ── Aucune alternative distincte trouvée ─────────────────────
            if (_noAlternatives)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  s.routeNoAlternatives,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: StreetPhareTheme.textSecondary,
                    fontSize: 13,
                  ),
                ),
              ),

            // ── Liste des alternatives chargées ──────────────────────────
            if (_showAlternatives)
              ..._alternatives.map(
                (r) => Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _RouteTile(
                    route: r,
                    strings: s,
                    isSelected: _selected?.id == r.id,
                    onTap: () => setState(() => _selected = r),
                  ),
                ),
              ),

            const SizedBox(height: 12),

            // ── Détail des tronçons TC (lignes, arrêts, horaires) ────────
            if ((_selected ?? recommended).transitLegs.isNotEmpty) ...[
              _TransitLegsList(
                legs: (_selected ?? recommended).transitLegs,
                strings: s,
              ),
              const SizedBox(height: 12),
            ],

            // ── Bouton "Accepter" ─────────────────────────────────────────
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () =>
                    Navigator.of(context).pop(_selected ?? recommended),
                icon: const Icon(Icons.check, color: Colors.black),
                label: Text(
                  '${s.routeAccept} : ${(_selected ?? recommended).distanceLabel}'
                  ' \u2022 ${(_selected ?? recommended).durationLabel}',
                  style: const TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: StreetPhareTheme.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _wrap(Widget child) {
    return Container(
      decoration: BoxDecoration(
        color: StreetPhareTheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(top: false, child: child),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// _RouteTile
// ══════════════════════════════════════════════════════════════════════════════

class _RouteTile extends StatelessWidget {
  const _RouteTile({
    required this.route,
    required this.strings,
    required this.isSelected,
    required this.onTap,
    this.badge,
  });

  final RouteResult route;
  final AppLocalizations strings;
  final bool isSelected;
  final VoidCallback onTap;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isSelected
                ? StreetPhareTheme.primary.withValues(alpha: 0.15)
                : StreetPhareTheme.darkSurfaceVariant.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected
                  ? StreetPhareTheme.primary
                  : StreetPhareTheme.textSecondary.withValues(alpha: 0.3),
              width: isSelected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(
                isSelected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                color: isSelected
                    ? StreetPhareTheme.primary
                    : StreetPhareTheme.textSecondary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            route.label.isEmpty
                                ? strings.routeItinerary
                                : route.label,
                            style: TextStyle(
                              color: StreetPhareTheme.textPrimary,
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (badge != null) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: StreetPhareTheme.primary,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              badge!,
                              style: const TextStyle(
                                color: Colors.black,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                        if (route.totalRiskScore <= 0.001) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFF2E7D32),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              '0 risque',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${route.distanceLabel} \u2022 '
                      '${route.durationLabel}${route.durationQualifier.isEmpty ? '' : ' ${route.durationQualifier}'} \u2022 '
                      '${strings.routeRisk} ${route.totalRiskScore.toStringAsFixed(0)}',
                      style: TextStyle(
                        color: StreetPhareTheme.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// _WarningsBanner
// ══════════════════════════════════════════════════════════════════════════════

/// Bannière d'avertissements non bloquants (repli TC → piéton, réseau
/// local partiel, zone de danger…).
class _WarningsBanner extends StatelessWidget {
  const _WarningsBanner({required this.warnings});

  final List<String> warnings;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFB300).withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border:
            Border.all(color: const Color(0xFFFFB300).withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final w in warnings)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline,
                      size: 15, color: Color(0xFFFFB300)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      w,
                      style: TextStyle(
                        color: StreetPhareTheme.textPrimary,
                        fontSize: 12,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// _TransitLegsList
// ══════════════════════════════════════════════════════════════════════════════

/// Détail étape par étape d'un itinéraire TC : marche d'accès, lignes
/// empruntées (direction, arrêts, horaires).
class _TransitLegsList extends StatelessWidget {
  const _TransitLegsList({required this.legs, required this.strings});

  final List<RouteTransitLeg> legs;
  final AppLocalizations strings;

  static IconData _iconFor(String mode, bool isWalk) {
    if (isWalk) return Icons.directions_walk;
    switch (mode) {
      case 'BUS':
        return Icons.directions_bus;
      case 'TRAM':
        return Icons.tram;
      case 'RAIL':
      case 'TRAIN':
        return Icons.train;
      case 'SUBWAY':
        return Icons.subway;
      case 'FERRY':
        return Icons.directions_boat;
      default:
        return Icons.directions_transit;
    }
  }

  static Color? _colorFor(String? hex) {
    if (hex == null || hex.isEmpty) return null;
    final cleaned = hex.replaceAll('#', '');
    if (cleaned.length != 6) return null;
    final rgb = int.tryParse(cleaned, radix: 16);
    if (rgb == null) return null;
    return Color.fromARGB(
        255, (rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
  }

  String _title(RouteTransitLeg leg) {
    if (leg.isWalk) return strings.transitWalkLeg;
    final parts = <String>[];
    final line = leg.lineName;
    if (line != null && line.isNotEmpty) {
      parts.add('${strings.transitLine} $line');
    }
    final agency = leg.agencyName;
    if (agency != null && agency.isNotEmpty) parts.add(agency);
    return parts.isEmpty ? strings.transitLine : parts.join(' · ');
  }

  String _subtitle(RouteTransitLeg leg) {
    final parts = <String>[];
    if (!leg.isWalk && leg.headsign != null && leg.headsign!.isNotEmpty) {
      parts.add('${strings.transitTowards} ${leg.headsign}');
    }
    if (leg.stopCount > 0) {
      parts.add('${leg.stopCount} ${strings.transitStopsCount}');
    } else if (leg.isWalk && leg.durationLabel.isNotEmpty) {
      parts.add(leg.durationLabel);
    }
    final dep = leg.formatClock(leg.departure);
    final arr = leg.formatClock(leg.arrival);
    if (dep.isNotEmpty && arr.isNotEmpty) parts.add('$dep → $arr');
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    if (legs.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final leg in legs)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Builder(
                  builder: (_) {
                    final color =
                        _colorFor(leg.colorHex) ?? StreetPhareTheme.primary;
                    return Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.18),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(_iconFor(leg.mode, leg.isWalk),
                          size: 16, color: color),
                    );
                  },
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _title(leg),
                        style: TextStyle(
                          color: StreetPhareTheme.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_subtitle(leg).isNotEmpty)
                        Text(
                          _subtitle(leg),
                          style: TextStyle(
                            color: StreetPhareTheme.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// _MiniRouteMap
// ══════════════════════════════════════════════════════════════════════════════

class _MiniRouteMap extends StatefulWidget {
  const _MiniRouteMap({super.key, required this.route});
  final RouteResult route;

  @override
  State<_MiniRouteMap> createState() => _MiniRouteMapState();
}

class _MiniRouteMapState extends State<_MiniRouteMap> {
  /// Fournisseur de tuiles « local d'abord » (cache disque → serveur
  /// StreetPhare → OSM en dernier recours), identique à la carte principale.
  /// Évite de s'appuyer sur un accès direct à tile.openstreetmap.org, qui peut
  /// être bloqué et laisser l'aperçu sur fond gris.
  late final LocalFirstTileProvider _tileProvider =
      LocalFirstTileProvider(headers: kStreetPhareTileHeaders);

  /// Vrai lorsque la carte a terminé son premier rendu. Tant que ce n'est
  /// pas le cas, un indicateur de chargement est affiché par-dessus l'aperçu.
  bool _mapReady = false;

  @override
  void dispose() {
    _tileProvider.dispose();
    super.dispose();
  }

  static const double _earthRadiusM = 6378137.0;

  static LatLng _center(List<LatLng> pts) {
    if (pts.isEmpty) return const LatLng(48.8566, 2.3522);
    double lat = 0, lng = 0;
    for (final p in pts) {
      lat += p.latitude;
      lng += p.longitude;
    }
    return LatLng(lat / pts.length, lng / pts.length);
  }

  /// Projection Mercator (x est, y nord, en mètres), cohérente avec la
  /// projection de la carte, pour calculer un angle sans distorsion.
  static double _mercatorY(double latDeg) {
    final latRad = latDeg * math.pi / 180;
    final sinLat = math.sin(latRad);
    return _earthRadiusM / 2 * math.log((1 + sinLat) / (1 - sinLat));
  }

  /// Rotation (en degrés) qui aligne la plus grande longueur de l'itinéraire
  /// à l'horizontale, pour exploiter au mieux la fenêtre rectangulaire de
  /// l'aperçu (plus large que haute). L'axe principal est obtenu par ACP
  /// (analyse en composantes principales) sur les points projetés.
  static double _bestBearing(List<LatLng> pts) {
    if (pts.length < 2) return 0;

    var meanX = 0.0, meanY = 0.0;
    final xs = <double>[];
    final ys = <double>[];
    for (final p in pts) {
      final x = _earthRadiusM * p.longitude * math.pi / 180;
      final y = _mercatorY(p.latitude);
      xs.add(x);
      ys.add(y);
      meanX += x;
      meanY += y;
    }
    meanX /= pts.length;
    meanY /= pts.length;

    var sxx = 0.0, syy = 0.0, sxy = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final dx = xs[i] - meanX;
      final dy = ys[i] - meanY;
      sxx += dx * dx;
      syy += dy * dy;
      sxy += dx * dy;
    }

    final theta = 0.5 * math.atan2(2 * sxy, sxx - syy);
    final azimuth =
        math.atan2(math.cos(theta), math.sin(theta)) * 180 / math.pi;

    var bearing = azimuth - 90.0;
    bearing = ((bearing % 360) + 360) % 360;
    return bearing;
  }

  @override
  Widget build(BuildContext context) {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final pts = widget.route.points;
    final hasRoute = pts.length >= 2;

    return SizedBox(
      height: 160,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            FlutterMap(
              options: MapOptions(
                initialCenter: _center(pts),
                initialZoom: 14,
                initialRotation: hasRoute ? _bestBearing(pts) : 0,
                initialCameraFit: hasRoute
                    ? CameraFit.coordinates(
                        coordinates: pts,
                        padding: const EdgeInsets.all(16),
                        maxZoom: 18,
                      )
                    : null,
                minZoom: 3,
                maxZoom: 19,
                onMapReady: () {
                  if (mounted) setState(() => _mapReady = true);
                },
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.none,
                ),
              ),
              children: [
                TileLayer(
                  urlTemplate: '${NetworkConfig.baseUrl}/tiles/{z}/{x}/{y}.png',
                  fallbackUrl: kStreetPhareOsmTileUrlTemplate,
                  userAgentPackageName: 'com.streetphare.app',
                  tileProvider: _tileProvider,
                ),
                if (hasRoute)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: pts,
                        color: StreetPhareTheme.primary,
                        strokeWidth: 4,
                      ),
                    ],
                  ),
                MarkerLayer(
                  markers: [
                    if (pts.isNotEmpty)
                      Marker(
                        point: pts.first,
                        rotate: true,
                        width: 16,
                        height: 16,
                        child: Icon(Icons.trip_origin,
                            color: StreetPhareTheme.primary, size: 16),
                      ),
                    if (hasRoute)
                      Marker(
                        point: pts.last,
                        rotate: true,
                        width: 16,
                        height: 16,
                        child: Icon(Icons.location_on,
                            color: StreetPhareTheme.accent, size: 16),
                      ),
                  ],
                ),
              ],
            ),
            if (!_mapReady)
              IgnorePointer(
                child: Container(
                  color: Colors.black.withValues(alpha: 0.55),
                  alignment: Alignment.center,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(
                        valueColor: AlwaysStoppedAnimation<Color>(
                          StreetPhareTheme.primary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        s.mapLoadingTiles,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
