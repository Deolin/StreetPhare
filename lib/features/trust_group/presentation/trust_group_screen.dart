// lib/features/trust_group/presentation/trust_group_screen.dart
//
// Écran de gestion du « groupe de confiance » :
//   - Affiche l'ID secondaire fixe de l'appareil (à partager hors-ligne).
//   - Active/désactive le partage de position.
//   - Ajoute/retire des amis de confiance (alias + ID fixe).

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/streetphare_theme.dart';
import '../domain/models/follow_request.dart';
import '../domain/models/friend_position.dart';
import '../domain/models/trust_group_member.dart';
import 'follow_request_dialog.dart';
import 'trust_friend_avatar.dart';
import 'trust_group_service.dart';

class TrustGroupScreen extends StatefulWidget {
  const TrustGroupScreen({super.key});

  @override
  State<TrustGroupScreen> createState() => _TrustGroupScreenState();
}

class _TrustGroupScreenState extends State<TrustGroupScreen> {
  final _aliasController = TextEditingController();
  final _idController = TextEditingController();

  @override
  void initState() {
    super.initState();
    // Check ponctuel à l'ouverture : l'état affiché (interrupteur, diffusion)
    // reflète la réalité, et toute incohérence est réparée immédiatement.
    unawaited(TrustGroupService.instance.verifySharingState());
  }

  @override
  void dispose() {
    _aliasController.dispose();
    _idController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final service = TrustGroupService.instance;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Groupe de confiance',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        backgroundColor: Theme.of(context).colorScheme.surface,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _Card(
            child: Row(
              children: [
                InkWell(
                  onTap: _showProfilePhotoSheet,
                  customBorder: const CircleBorder(),
                  child: const TrustProfileAvatar(size: 56),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Ma photo de profil',
                        style: TextStyle(
                          color: onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      ValueListenableBuilder<String>(
                        valueListenable: service.myPseudoNotifier,
                        builder: (context, pseudo, _) => Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Pseudo : $pseudo',
                                style: TextStyle(
                                  color: onSurface,
                                  fontSize: 13,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            TextButton.icon(
                              onPressed: _showEditPseudoDialog,
                              icon: const Icon(Icons.edit_outlined, size: 15),
                              label: const Text('Changer'),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 6),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        'Photo et pseudo sont partagés ensemble avec vos amis.',
                        style: TextStyle(
                          color: onSurface.withValues(alpha: 0.6),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Changer la photo',
                  icon: const Icon(Icons.photo_camera_outlined, size: 22),
                  onPressed: _showProfilePhotoSheet,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Mon identifiant de groupe',
                  style:
                      TextStyle(color: onSurface, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  'Partagez cet ID (hors-ligne) avec vos amis pour qu\'ils '
                  'puissent vous ajouter à leur groupe.',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        service.myFixedId.isEmpty ? '…' : service.myFixedId,
                        style: TextStyle(
                          color: StreetPhareTheme.primary,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          letterSpacing: 1.1,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Copier',
                      icon: const Icon(Icons.copy, size: 20),
                      onPressed: () => _copyMyId(service.myFixedId),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ValueListenableBuilder<bool>(
            valueListenable: service.sharingNotifier,
            builder: (context, sharing, _) {
              return SwitchListTile(
                value: sharing,
                onChanged: (v) {
                  // Choix explicite persisté : les démarrages automatiques
                  // (demandes de suivi, acceptations) ne pourront plus
                  // réactiver le partage s'il est coupé ici.
                  unawaited(service.setSharingChoice(v));
                },
                title: Text(
                  'Partager ma position',
                  style:
                      TextStyle(color: onSurface, fontWeight: FontWeight.w500),
                ),
                subtitle: Text(
                  sharing
                      ? 'Diffusée toutes les 15 s à vos amis de confiance '
                          '(vérification auto toutes les 20 s)'
                      : 'Désactivé — aucune position n\'est diffusée',
                  style: TextStyle(
                    color: sharing
                        ? const Color(0xFF43A047)
                        : onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
                activeTrackColor: StreetPhareTheme.primary,
              );
            },
          ),
          const SizedBox(height: 12),
          Text(
            'Demandes en attente',
            style: TextStyle(color: onSurface, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder<List<FollowRequest>>(
            valueListenable: service.pendingFollowRequests,
            builder: (context, requests, _) {
              if (requests.isEmpty) {
                return _Card(
                  child: Text(
                    'Aucune demande en attente.',
                    style: TextStyle(
                      color: onSurface.withValues(alpha: 0.6),
                      fontSize: 13,
                    ),
                  ),
                );
              }
              return Column(
                children: [
                  for (final r in requests)
                    _Card(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              TrustFriendAvatar(
                                fixedId: r.fromFixedId,
                                size: 36,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  '« ${r.fromAlias} » souhaite suivre '
                                  'votre position',
                                  style: TextStyle(
                                    color: onSurface,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              OutlinedButton(
                                onPressed: () =>
                                    service.declineFollowRequest(r),
                                child: const Text('Refuser'),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: StreetPhareTheme.primary,
                                  foregroundColor: Colors.black,
                                ),
                                onPressed: () => _acceptFromList(r),
                                child: const Text('Accepter'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          Text(
            'Amis de confiance',
            style: TextStyle(color: onSurface, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder<List<TrustGroupMember>>(
            valueListenable: service.members,
            builder: (context, members, _) {
              if (members.isEmpty) {
                return _Card(
                  child: Text(
                    'Aucun ami ajouté.\n'
                    'Ajoutez un ami en saisissant son ID de groupe.',
                    style: TextStyle(
                      color: onSurface.withValues(alpha: 0.6),
                      fontSize: 13,
                    ),
                  ),
                );
              }
              return ValueListenableBuilder<Map<String, FriendPosition>>(
                valueListenable: service.positions,
                builder: (context, positions, _) {
                  return Column(
                    children: [
                      for (final m in members)
                        _Card(
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            onTap: () => _showFriendPhotoSheet(m.fixedId),
                            leading: TrustFriendAvatar(
                              fixedId: m.fixedId,
                              size: 40,
                            ),
                            title: Text(
                              m.displayName,
                              style: TextStyle(
                                color: onSurface,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  m.fixedId,
                                  style: TextStyle(
                                    color: onSurface.withValues(alpha: 0.5),
                                    fontSize: 11,
                                  ),
                                ),
                                if ((m.alias?.trim().isNotEmpty ?? false) &&
                                    m.pseudo.trim().isNotEmpty &&
                                    m.pseudo.trim() != m.alias!.trim())
                                  Text(
                                    'Pseudo partagé : ${m.pseudo}',
                                    style: TextStyle(
                                      color: onSurface.withValues(alpha: 0.55),
                                      fontSize: 11,
                                    ),
                                  ),
                                if (service.isFriendSharing(m.fixedId))
                                  const Padding(
                                    padding: EdgeInsets.only(top: 3),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.circle,
                                          size: 8,
                                          color: Color(0xFF43A047),
                                        ),
                                        SizedBox(width: 4),
                                        Text(
                                          'Partage sa position',
                                          style: TextStyle(
                                            color: Color(0xFF43A047),
                                            fontSize: 11,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Alias local (surnom)',
                                  icon:
                                      const Icon(Icons.edit_outlined, size: 20),
                                  onPressed: () => _showEditAliasDialog(m),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline,
                                      size: 20),
                                  onPressed: () =>
                                      service.removeMember(m.fixedId),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
          const SizedBox(height: 12),
          _Card(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.shield_outlined,
                    color: Color(0xFFF85149), size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'En cas de PANIC, le groupe se dissout instantanément : '
                    'les positions des autres disparaissent et tous les '
                    'identifiants tournent vers de nouvelles valeurs. '
                    'L\'effacement d\'urgence (Paramètres → Urgence & sécurité) '
                    'supprime en plus les contacts d\'urgence, les messages, '
                    'les photos et le journal local.',
                    style: TextStyle(
                      color: onSurface.withValues(alpha: 0.65),
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddDialog,
        backgroundColor: StreetPhareTheme.primary,
        foregroundColor: Colors.black,
        icon: const Icon(Icons.person_add_alt),
        label: const Text('Ajouter un ami'),
      ),
    );
  }

  Future<void> _copyMyId(String id) async {
    if (id.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: id));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('ID copié dans le presse-papiers.')),
    );
  }

  /// Accepte une demande depuis la liste : propose de suivre en retour
  /// puis accepte (avec ou sans suivi réciproque).
  Future<void> _acceptFromList(FollowRequest request) async {
    final followBack = await showFollowBackOffer(context, request);
    if (!mounted) return;
    await TrustGroupService.instance
        .acceptFollowRequest(request, followBack: followBack == true);
  }

  /// Sélectionne une image (caméra ou galerie), redimensionnée/compressée pour
  /// rester légère à partager. Retourne les octets ou `null` si annulé.
  Future<Uint8List?> _pickImage(ImageSource source) async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: source,
        maxWidth: 256,
        maxHeight: 256,
        imageQuality: 70,
      );
      if (picked == null) return null;
      return await picked.readAsBytes();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Impossible de choisir l\'image : $e')),
        );
      }
      return null;
    }
  }

  /// Affiche le choix caméra / galerie / retirer. Retourne l'action choisie.
  Future<_PhotoAction?> _pickPhotoSource({bool allowRemove = false}) {
    return showModalBottomSheet<_PhotoAction>(
      context: context,
      builder: (ctx) {
        final onSurface = Theme.of(ctx).colorScheme.onSurface;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('Prendre une photo'),
                onTap: () => Navigator.of(ctx).pop(_PhotoAction.camera),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Choisir depuis la galerie'),
                subtitle: Text(
                  'Fichiers de l\'appareil',
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
                onTap: () => Navigator.of(ctx).pop(_PhotoAction.gallery),
              ),
              if (allowRemove)
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Retirer la photo'),
                  onTap: () => Navigator.of(ctx).pop(_PhotoAction.remove),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showProfilePhotoSheet() async {
    final service = TrustGroupService.instance;
    final action = await _pickPhotoSource(allowRemove: true);
    if (!mounted || action == null) return;
    if (action == _PhotoAction.remove) {
      await service.removeProfilePhoto();
      return;
    }
    final bytes = await _pickImage(
      action == _PhotoAction.camera ? ImageSource.camera : ImageSource.gallery,
    );
    if (bytes != null) await service.setProfilePhoto(bytes);
  }

  Future<void> _showFriendPhotoSheet(String fixedId) async {
    final service = TrustGroupService.instance;
    final action = await _pickPhotoSource(allowRemove: true);
    if (!mounted || action == null) return;
    if (action == _PhotoAction.remove) {
      await service.removeFriendPhoto(fixedId);
      return;
    }
    final bytes = await _pickImage(
      action == _PhotoAction.camera ? ImageSource.camera : ImageSource.gallery,
    );
    if (bytes != null) await service.setFriendPhoto(fixedId, bytes);
  }

  /// Dialogue de modification du pseudo local (partagé avec la photo).
  Future<void> _showEditPseudoDialog() async {
    final service = TrustGroupService.instance;
    final controller = TextEditingController(text: service.myPseudo);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        title: Text(
          'Changer mon pseudo',
          style: TextStyle(color: onSurface, fontWeight: FontWeight.bold),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: 24,
              style: TextStyle(color: onSurface),
              decoration: InputDecoration(
                labelText: 'Pseudo partagé (ex. Lina)',
                labelStyle: TextStyle(color: onSurface.withValues(alpha: 0.6)),
              ),
            ),
            Text(
              'Ce pseudo est partagé avec la photo à vos amis de confiance.',
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.6),
                fontSize: 12,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: StreetPhareTheme.primary,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Enregistrer'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await service.setMyPseudo(controller.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Pseudo mis à jour et partagé avec vos amis.'),
        ),
      );
    }
    controller.dispose();
  }

  /// Dialogue de définition de l'alias LOCAL d'un ami (surnom qui prime sur
  /// le pseudo partagé ; vide → revenir au pseudo partagé).
  Future<void> _showEditAliasDialog(TrustGroupMember member) async {
    final controller = TextEditingController(text: member.alias ?? '');
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        title: Text(
          'Alias pour ${member.displayName}',
          style: TextStyle(color: onSurface, fontWeight: FontWeight.bold),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: 24,
              style: TextStyle(color: onSurface),
              decoration: InputDecoration(
                labelText: 'Alias local (ex. Alice)',
                labelStyle: TextStyle(color: onSurface.withValues(alpha: 0.6)),
              ),
            ),
            Text(
              'Visible uniquement par vous. Laissez vide pour afficher son '
              'pseudo partagé (« ${member.pseudo} »).',
              style: TextStyle(
                color: onSurface.withValues(alpha: 0.6),
                fontSize: 12,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: StreetPhareTheme.primary,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Enregistrer'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await TrustGroupService.instance
          .setMemberAlias(member.fixedId, controller.text);
    }
    controller.dispose();
  }

  Future<void> _showAddDialog() async {
    _aliasController.clear();
    _idController.clear();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        title: Text(
          'Ajouter un ami',
          style: TextStyle(color: onSurface, fontWeight: FontWeight.bold),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _aliasController,
              style: TextStyle(color: onSurface),
              decoration: InputDecoration(
                labelText: 'Alias local (optionnel, ex. Alice)',
                labelStyle: TextStyle(color: onSurface.withValues(alpha: 0.6)),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _idController,
              style: TextStyle(color: onSurface),
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: 'ID de groupe (ex. SP-ABCD-EFGH-JKLM-NPQR)',
                labelStyle: TextStyle(color: onSurface.withValues(alpha: 0.6)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: StreetPhareTheme.primary,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Ajouter'),
          ),
        ],
      ),
    );

    if (ok == true && mounted) {
      final id = _idController.text.trim();
      if (id.isEmpty) return;
      await TrustGroupService.instance.addMember(
        fixedId: id,
        alias: _aliasController.text.trim(),
      );
    }
  }
}

/// Actions disponibles pour le choix d'une photo (caméra / galerie / retrait).
enum _PhotoAction { camera, gallery, remove }

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: child,
    );
  }
}
