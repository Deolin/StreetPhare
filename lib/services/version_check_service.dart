// lib/services/version_check_service.dart
//
// Système d'Audit et de Forçage des Mises à Jour (Kill Switch Applicatif).
//
// Interroge `GET /api/version/check` (`server/src/services/versionCheck.js`)
// au démarrage, pendant le splash. Réponse attendue :
//   { "min_required": "0.6.2-alpha", "url": "https://…", "message": "" }
//
// Si la version installée est inférieure à `min_required`, [checkVersion]
// affiche un dialogue NON FERMABLE et le splash coupe toutes les émissions
// réseau (`SplashScreen._cutNetworkForKillSwitch`).
//
// ⚠️ Le dispositif ne bloque JAMAIS sur un échec réseau ou une réponse
// inexploitable : on retombe en mode dégradé (l'application démarre).

import 'dart:convert';
import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/network/shared_http_client.dart';
import '../core/utils/app_version.dart';
import '../network/network_config.dart';

/// Motif semver accepté pour `min_required` : `X.Y.Z` suivi éventuellement
/// d'un suffixe pré-release (`-alpha`, `-beta.1`, `-rc.2`…).
/// Toute autre valeur est ignorée côté client (aucun blocage).
final RegExp _semverPattern = RegExp(r'^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$');

/// Décision renvoyée par `GET /api/version/check` (kill switch applicatif).
///
/// Le serveur répond toujours `200` avec :
/// `{ "min_required": "0.6.2-alpha", "url": "https://…", "message": "…" }`
/// (voir `server/src/services/versionCheck.js`).
@immutable
class VersionCheckDecision {
  const VersionCheckDecision({
    required this.minRequired,
    required this.updateUrl,
    this.message = '',
  });

  /// Version minimale acceptée par le serveur (semver `X.Y.Z[-pre]`).
  final String minRequired;

  /// Page ouverte par le bouton « Mettre à jour ».
  final String updateUrl;

  /// Message complémentaire optionnel défini par l'administration.
  final String message;

  /// Vrai si [currentVersion] est strictement inférieure à [minRequired]
  /// (comparaison semver : `alpha < beta < rc < stable`).
  bool isObsoleteFor(String currentVersion) =>
      AppVersion.parse(currentVersion) < AppVersion.parse(minRequired);
}

class VersionCheckService {
  VersionCheckService._() : _httpClient = sharedHttpClient;

  /// Instance isolée pour les tests : client HTTP et version injectés
  /// (aucun appel à `PackageInfo` ni au réseau réel).
  @visibleForTesting
  VersionCheckService.forTesting({
    required http.Client httpClient,
    required String version,
    String buildNumber = '0',
  })  : _httpClient = httpClient,
        _version = version,
        _buildNumber = buildNumber,
        _isInitialized = true;

  static final VersionCheckService instance = VersionCheckService._();

  /// Client HTTP partagé (pool keep-alive), injectable en test.
  final http.Client _httpClient;

  /// Version et build number lus depuis le package natif au démarrage.
  String _version = '';
  String _buildNumber = '';

  /// Version actuelle de l'application (format X.Y.Z).
  String get currentVersion => _version;

  /// Numéro de build (provenant de pubspec.yaml ou du build natif).
  String get buildNumber => _buildNumber;

  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;

  bool _isObsolete = false;
  bool get isObsolete => _isObsolete;

  /// Version minimale exigée par le serveur lors du dernier contrôle.
  String _minRequired = '';
  String get minRequiredVersion => _minRequired;

  /// Message complémentaire renvoyé par l'administration (vide par défaut).
  String _message = '';
  String get killSwitchMessage => _message;

  /// Page ouverte par le bouton « Mettre à jour » (surchargée par le serveur).
  String _updateUrl = 'https://github.com/Deolin/StreetPhare/releases';
  String get updateUrl => _updateUrl;

  /// Charge la version et le build number depuis [PackageInfo.fromPlatform].
  /// Doit être appelé une fois au démarrage, avant tout appel à [checkVersion].
  Future<void> init() async {
    if (_isInitialized) return;
    try {
      final info = await PackageInfo.fromPlatform();
      _version = info.version;
      _buildNumber = info.buildNumber;
      _isInitialized = true;
      debugPrint('[VersionCheck] version=$_version build=$_buildNumber');
    } catch (e) {
      debugPrint('[VersionCheck] Échec lecture PackageInfo : $e');
      // Fallback : on garde les chaînes vides, le checkVersion ignorera.
    }
  }

  /// Interroge le serveur et renvoie la décision du kill switch.
  ///
  /// Retourne `null` si le serveur est injoignable, s'il répond autre chose
  /// que `200`, si la réponse est inexploitable ou si l'administration a
  /// désarmé le dispositif (`enabled: false`) : **on ne bloque JAMAIS
  /// l'application sur un échec réseau** (mode dégradé, cf. splash).
  Future<VersionCheckDecision?> fetchDecision() async {
    try {
      final response = await _httpClient
          .get(
            Uri.parse('${NetworkConfig.primaryServer}/api/version/check'),
          )
          // Timeout court : ce contrôle est fait pendant le splash et ne doit
          // pas retarder le démarrage (serveur injoignable → mode dégradé).
          .timeout(const Duration(seconds: 2));

      if (response.statusCode != 200) {
        debugPrint('[VersionCheck] HTTP ${response.statusCode} — ignoré');
        return null;
      }

      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic>) return null;

      // Coupe-circuit administrateur : aucun blocage.
      if (data['enabled'] == false) return null;

      // Lecture DÉFENSIVE : un champ absent ou d'un autre type ne doit ni
      // faire échouer le démarrage ni déclencher un blocage à tort.
      final minRequired =
          (data['min_required'] as Object?)?.toString().trim() ?? '';
      if (minRequired.isEmpty) {
        debugPrint('[VersionCheck] réponse sans min_required — ignorée');
        return null;
      }
      if (!_semverPattern.hasMatch(minRequired)) {
        debugPrint('[VersionCheck] min_required invalide '
            '(« $minRequired ») — ignoré');
        return null;
      }

      final rawUrl = (data['url'] as Object?)?.toString().trim() ?? '';
      final rawMessage = (data['message'] as Object?)?.toString().trim() ?? '';

      return VersionCheckDecision(
        minRequired: minRequired,
        updateUrl: rawUrl.isEmpty ? _updateUrl : rawUrl,
        message: rawMessage,
      );
    } catch (e) {
      debugPrint('[VersionCheck] Échec de la vérification de version : $e');
      // En cas d'échec de connexion, on laisse l'utilisateur continuer
      // (la déconnexion critique prendra le relais si besoin).
      return null;
    }
  }

  /// Vérifie la version auprès du serveur principal et, si elle est obsolète,
  /// affiche le dialogue de mise à jour obligatoire (kill switch).
  ///
  /// Consommé par le splash (`SplashScreen._checkVersionWhenReady`).
  Future<void> checkVersion(BuildContext context) async {
    final decision = await fetchDecision();
    if (decision == null) return;

    _minRequired = decision.minRequired;
    _message = decision.message;
    _updateUrl = decision.updateUrl;

    if (!decision.isObsoleteFor(currentVersion)) return;

    _isObsolete = true;
    debugPrint('[VersionCheck] Kill switch : $currentVersion < '
        '${decision.minRequired} — application bloquée');
    if (context.mounted) {
      _showKillSwitchDialog(context, decision.minRequired);
    }
  }

  /// Affiche le dialogue modal disruptif (Kill Switch).
  void _showKillSwitchDialog(BuildContext context, String minVersion) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        return PopScope(
          canPop: false, // Empêche le retour arrière
          child: AlertDialog(
            backgroundColor: const Color(0xFF161B22),
            title: const Text(
              'Mise à jour obligatoire',
              style: TextStyle(
                  color: Color(0xFFF85149), fontWeight: FontWeight.bold),
            ),
            content: Text(
              'Votre version actuelle ($currentVersion) est obsolète et ne permet plus '
              'de garantir la sécurité ou la compatibilité avec le réseau Hive.\n\n'
              'La version $minVersion ou supérieure est requise pour continuer.'
              '${_message.isEmpty ? '' : '\n\n$_message'}',
              style: const TextStyle(color: Colors.white70),
            ),
            actions: [
              TextButton(
                onPressed: () => _quitApp(),
                child: const Text('Quitter l\'application',
                    style: TextStyle(color: Colors.white54)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFFB300)),
                onPressed: () => _launchUpdateUrl(),
                child: const Text('Mettre à jour manuellement',
                    style: TextStyle(color: Colors.black)),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _launchUpdateUrl() async {
    final uri = Uri.parse(_updateUrl);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  void _quitApp() {
    if (kIsWeb) return;
    if (io.Platform.isAndroid) {
      SystemNavigator.pop();
    } else {
      io.exit(0);
    }
  }
}
