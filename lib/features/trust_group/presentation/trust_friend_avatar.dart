// lib/features/trust_group/presentation/trust_friend_avatar.dart
//
// Avatars circulaires du « groupe de confiance ».
//
// - [TrustFriendAvatar] : miniatures des amis sur la carte et dans l'écran.
//   Priorité d'affichage : photo LOCALE (choisie par l'utilisateur) → photo
//   partagée par l'ami → avatar par défaut de l'app.
// - [TrustProfileAvatar] : photo de profil de l'utilisateur (défaut si absente).

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'trust_group_photo_store.dart';
import 'trust_group_service.dart';

/// Petite image ronde (photo ou avatar par défaut) pour un ami.
class TrustFriendAvatar extends StatefulWidget {
  const TrustFriendAvatar({super.key, required this.fixedId, this.size = 36});

  final String fixedId;
  final double size;

  @override
  State<TrustFriendAvatar> createState() => _TrustFriendAvatarState();
}

class _TrustFriendAvatarState extends State<TrustFriendAvatar> {
  File? _photo;

  @override
  void initState() {
    super.initState();
    TrustGroupService.instance.photosRevision.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    TrustGroupService.instance.photosRevision.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final photo =
        await TrustGroupPhotoStore.instance.resolveFriendPhoto(widget.fixedId);
    if (mounted) setState(() => _photo = photo);
  }

  @override
  Widget build(BuildContext context) =>
      _CircleAvatar(photo: _photo, size: widget.size);
}

/// Avatar de la photo de profil de l'utilisateur.
class TrustProfileAvatar extends StatefulWidget {
  const TrustProfileAvatar({super.key, this.size = 40});

  final double size;

  @override
  State<TrustProfileAvatar> createState() => _TrustProfileAvatarState();
}

class _TrustProfileAvatarState extends State<TrustProfileAvatar> {
  File? _photo;

  @override
  void initState() {
    super.initState();
    TrustGroupService.instance.photosRevision.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    TrustGroupService.instance.photosRevision.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final photo = await TrustGroupPhotoStore.instance.profilePhotoFile();
    if (mounted) setState(() => _photo = photo);
  }

  @override
  Widget build(BuildContext context) =>
      _CircleAvatar(photo: _photo, size: widget.size);
}

/// Cercle avec bordure et ombre contenant soit la photo (recadrée), soit
/// l'icône par défaut de l'app.
class _CircleAvatar extends StatelessWidget {
  const _CircleAvatar({required this.photo, required this.size});

  final File? photo;
  final double size;

  @override
  Widget build(BuildContext context) {
    final hasPhoto = photo != null;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: hasPhoto ? Colors.transparent : const Color(0xFF4CAF50),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF4CAF50).withValues(alpha: 0.5),
            blurRadius: 8,
            spreadRadius: 2,
          ),
        ],
      ),
      child: hasPhoto
          ? ClipOval(
              child: Image.file(
                photo!,
                width: size,
                height: size,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const Icon(
                  Icons.person,
                  color: Colors.white,
                  size: 18,
                ),
              ),
            )
          : Icon(Icons.person, color: Colors.white, size: size * 0.5),
    );
  }
}
