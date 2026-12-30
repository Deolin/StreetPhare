// lib/core/auth/identity_token_service.dart
//
// Identité AUTO-CERTIFIÉE côté client (pendant de
// `server/src/auth/identityService.js`).
//
//   1. Au premier besoin, l'appareil génère une paire de clés Ed25519. La
//      graine (32 octets) est conservée dans le keystore de l'OS ; elle ne
//      quitte JAMAIS l'appareil. La clé publique est enregistrée auprès du
//      serveur (`POST /api/identity/register`) pour le `userId` éphémère.
//   2. Pour obtenir un jeton d'identité, l'appareil signe un message frais
//      `streetphare-identity:<userId>:<ts>` et l'envoie à
//      `POST /api/identity/token`. Le serveur vérifie la signature avec la
//      clé publique enregistrée puis renvoie un jeton HMAC de courte durée.
//   3. Les routes qui manipulent des données personnelles (street-medic…)
//      exigent ce jeton dans `Authorization: Bearer <jeton>` : l'identité de
//      l'appelant ne peut plus être usurpée en connaissant un simple `userId`.
//
// Aucun compte : le seul secret est la clé privée, stockée localement.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../network/shared_http_client.dart';

/// Jeton d'identité en cache, valable jusqu'à [expiresAt].
class _CachedIdentityToken {
  const _CachedIdentityToken(this.token, this.expiresAt);

  final String token;
  final DateTime expiresAt;
}

/// Service d'identité auto-certifiée (Ed25519 local + jeton HMAC serveur).
class IdentityTokenService {
  IdentityTokenService._({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(
                keyCipherAlgorithm:
                    KeyCipherAlgorithm.RSA_ECB_OAEPwithSHA_256andMGF1Padding,
                storageCipherAlgorithm:
                    StorageCipherAlgorithm.AES_GCM_NoPadding,
              ),
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            );

  /// Constructeur de test : injecte un stockage sécurisé mocké.
  @visibleForTesting
  factory IdentityTokenService.test({required FlutterSecureStorage storage}) =>
      IdentityTokenService._(storage: storage);

  static final IdentityTokenService instance = IdentityTokenService._();

  /// Clé du keystore OS contenant la graine Ed25519 (base64).
  static const String _seedKey = 'streetphare_identity_seed_v1';

  /// Préfixe du message signé — doit rester identique côté serveur.
  static const String _messagePrefix = 'streetphare-identity';

  /// Marge avant expiration : au-delà, un nouveau jeton est demandé.
  static const Duration _refreshMargin = Duration(minutes: 5);

  static const Duration _httpTimeout = Duration(seconds: 8);

  final FlutterSecureStorage _storage;
  final Ed25519 _ed = Ed25519();

  SimpleKeyPair? _keyPair;
  final Map<String, _CachedIdentityToken> _tokens = {};

  /// Retourne un jeton d'identité valide pour [userId] (en le délivrant ou en
  /// le renouvelant si nécessaire).
  ///
  /// Retourne `null` si le serveur est injoignable ou si l'identité est
  /// refusée (conflit de clé, erreur réseau…) : l'appelant doit alors se
  /// comporter comme hors-ligne.
  Future<String?> ensureToken({
    required String apiBase,
    required String userId,
  }) async {
    final cached = _tokens[userId];
    if (cached != null &&
        cached.expiresAt.isAfter(DateTime.now().add(_refreshMargin))) {
      return cached.token;
    }

    try {
      final keyPair = await _loadOrCreateKeyPair();
      final publicKey = await keyPair.extractPublicKey();
      final publicKeyB64 = _b64(publicKey.bytes);

      if (!await _register(apiBase, userId, publicKeyB64)) return null;

      final ts = DateTime.now().toUtc().millisecondsSinceEpoch;
      final signature = await _ed.sign(
        utf8.encode('$_messagePrefix:$userId:$ts'),
        keyPair: keyPair,
      );

      final res = await sharedHttpClient
          .post(
            Uri.parse('$apiBase/api/identity/token'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'userId': userId,
              'ts': ts,
              'signature': _b64(signature.bytes),
            }),
          )
          .timeout(_httpTimeout);
      if (res.statusCode != 200) return null;

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final token = data['token'] as String?;
      final expiresAt = DateTime.tryParse((data['expiresAt'] ?? '').toString());
      if (token == null || expiresAt == null) return null;

      _tokens[userId] = _CachedIdentityToken(token, expiresAt);
      return token;
    } catch (_) {
      // Hors-ligne ou réponse inattendue : pas de jeton cette fois.
      return null;
    }
  }

  /// Enregistre la clé publique (idempotent : 200 si déjà enregistrée).
  ///
  /// Retourne `false` en cas de conflit (409) : le `userId` appartient déjà à
  /// un autre appareil — on refuse de continuer plutôt que d'usurper.
  Future<bool> _register(
    String apiBase,
    String userId,
    String publicKeyB64,
  ) async {
    final res = await sharedHttpClient
        .post(
          Uri.parse('$apiBase/api/identity/register'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'userId': userId, 'publicKey': publicKeyB64}),
        )
        .timeout(_httpTimeout);
    if (res.statusCode == 200 || res.statusCode == 201) return true;
    if (kDebugMode && res.statusCode == 409) {
      debugPrint(
          '[Identity] ⛔ identité déjà liée à une autre clé pour $userId');
    }
    return false;
  }

  /// Charge la graine du keystore ou en génère une nouvelle (32 octets).
  Future<SimpleKeyPair> _loadOrCreateKeyPair() async {
    final cached = _keyPair;
    if (cached != null) return cached;

    List<int>? seed;
    try {
      final stored = await _storage.read(key: _seedKey);
      if (stored != null && stored.isNotEmpty) {
        final bytes = base64Url.decode(base64Url.normalize(stored));
        if (bytes.length == 32) seed = bytes;
      }
    } catch (_) {
      seed = null; // keystore inaccessible ou graine corrompue → régénération
    }

    var resolved = seed;
    if (resolved == null) {
      final rng = Random.secure();
      resolved = List<int>.generate(32, (_) => rng.nextInt(256));
      try {
        await _storage.write(key: _seedKey, value: base64Url.encode(resolved));
      } catch (_) {
        // Stockage indisponible : la clé ne survivra pas au redémarrage.
      }
    }

    final keyPair = await _ed.newKeyPairFromSeed(resolved);
    _keyPair = keyPair;
    return keyPair;
  }

  /// Base64url sans padding (format attendu par le serveur).
  String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

  /// Oublie les jetons en cache (tests / changement d'utilisateur).
  @visibleForTesting
  void clearCache() {
    _tokens.clear();
  }
}
