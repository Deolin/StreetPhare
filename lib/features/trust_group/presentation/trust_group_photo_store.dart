// lib/features/trust_group/presentation/trust_group_photo_store.dart
//
// Stockage local des photos du « groupe de confiance ».
//
// Deux types d'images sont conservés sur l'appareil, dans le dossier
// `trust_group_photos` du répertoire de documents :
//   - `my_profile.jpg`  : la photo de profil de l'utilisateur. Elle sert de
//     miniature par défaut dans le cercle des marqueurs et est partagée avec
//     les amis lors de l'ajout mu/l (sauf si l'utilisateur n'en a pas défini —
//     dans ce cas on affiche l'avatar par défaut de l'app).
//   - `friend_<id>.jpg` / `friend_<id>_local.jpg` : la photo partagée par un
//     ami (`_shared`) et l'éventuelle photo locale choisie par l'utilisateur
//     pour mieux reconnaître cet ami (`_local`). La photo locale n'est JAMAIS
//     partagée : seule l'utilisateur la voit.

import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// Gestionnaire des photos du groupe de confiance (singleton).
class TrustGroupPhotoStore {
  TrustGroupPhotoStore._();
  static final TrustGroupPhotoStore instance = TrustGroupPhotoStore._();

  Future<Directory> _folder() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory(
      '${base.path}${Platform.pathSeparator}trust_group_photos',
    );
    if (!(await dir.exists())) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Sécurise un identifiant pour en faire un nom de fichier sûr.
  String _sanitize(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_');

  Future<File> _profilePhoto() async => File(
        '${(await _folder()).path}${Platform.pathSeparator}my_profile.jpg',
      );

  Future<File> _sharedPhoto(String fixedId) async => File(
        '${(await _folder()).path}${Platform.pathSeparator}'
        'friend_${_sanitize(fixedId)}.jpg',
      );

  Future<File> _localPhoto(String fixedId) async => File(
        '${(await _folder()).path}${Platform.pathSeparator}'
        'friend_${_sanitize(fixedId)}_local.jpg',
      );

  // --------------------------------------------------------------------------
  // Photo de profil
  // --------------------------------------------------------------------------

  Future<void> saveProfilePhoto(Uint8List bytes) async {
    await (await _profilePhoto()).writeAsBytes(bytes, flush: true);
  }

  Future<Uint8List?> readProfilePhoto() async {
    final f = await _profilePhoto();
    if (!(await f.exists())) return null;
    return f.readAsBytes();
  }

  Future<File?> profilePhotoFile() async {
    final f = await _profilePhoto();
    return (await f.exists()) ? f : null;
  }

  Future<void> deleteProfilePhoto() async {
    final f = await _profilePhoto();
    if (await f.exists()) await f.delete();
  }

  // --------------------------------------------------------------------------
  // Photos d'amis
  // --------------------------------------------------------------------------

  Future<void> saveSharedFriendPhoto(String fixedId, Uint8List bytes) async {
    await (await _sharedPhoto(fixedId)).writeAsBytes(bytes, flush: true);
  }

  Future<File?> sharedFriendPhotoFile(String fixedId) async {
    final f = await _sharedPhoto(fixedId);
    return (await f.exists()) ? f : null;
  }

  Future<void> deleteSharedFriendPhoto(String fixedId) async {
    final f = await _sharedPhoto(fixedId);
    if (await f.exists()) await f.delete();
  }

  Future<void> saveLocalFriendPhoto(String fixedId, Uint8List bytes) async {
    await (await _localPhoto(fixedId)).writeAsBytes(bytes, flush: true);
  }

  Future<File?> localFriendPhotoFile(String fixedId) async {
    final f = await _localPhoto(fixedId);
    return (await f.exists()) ? f : null;
  }

  Future<void> deleteFriendPhotos(String fixedId) async {
    await _deleteIfExists(await _sharedPhoto(fixedId));
    await _deleteIfExists(await _localPhoto(fixedId));
  }

  Future<void> deleteAllFriendPhotos() async {
    final dir = await _folder();
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.contains('friend_')) {
        try {
          await entity.delete();
        } catch (_) {
          // ignore : fichier verrouillé / déjà supprimé.
        }
      }
    }
  }

  /// Résout la photo à afficher pour un ami : priorité à la photo LOCALE
  /// (choisie par l'utilisateur), sinon la photo partagée par l'ami, sinon
  /// `null` (→ avatar par défaut de l'app).
  Future<File?> resolveFriendPhoto(String fixedId) async {
    return (await localFriendPhotoFile(fixedId)) ??
        (await sharedFriendPhotoFile(fixedId));
  }

  Future<void> _deleteIfExists(File f) async {
    if (await f.exists()) await f.delete();
  }
}