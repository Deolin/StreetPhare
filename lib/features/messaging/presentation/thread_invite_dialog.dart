// lib/features/messaging/presentation/thread_invite_dialog.dart
//
// Dialogue d'invitation à une discussion de groupe temporaire.

import 'package:material_ui/material_ui.dart';

import 'hive_messaging_screen.dart';
import 'hive_messaging_service.dart';

/// Affiche la boîte de dialogue « invitation à discuter » et, si l'utilisateur
/// accepte, ouvre le fil de discussion correspondant.
Future<void> showThreadInviteDialog(
  BuildContext context,
  IncomingThreadInvite invite,
) async {
  final onSurface = Theme.of(context).colorScheme.onSurface;
  final color = Color(invite.thread.color);

  final join = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: Theme.of(ctx).colorScheme.surface,
      title: Row(
        children: [
          Icon(Icons.forum, color: color, size: 24),
          const SizedBox(width: 10),
          const Text('Invitation à discuter'),
        ],
      ),
      content: Text(
        'L\'utilisateur ${invite.fromAlias} vous invite à rejoindre une '
        'discussion temporaire '
        '(${invite.thread.participantIds.length} participant(s)).\n\n'
        'Les messages de cette discussion sont un espace PUBLIC FILTRÉ, '
        'non chiffré de bout en bout.',
        style: TextStyle(color: onSurface.withValues(alpha: 0.8), fontSize: 14),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Plus tard'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: color,
            foregroundColor: Colors.black,
          ),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Rejoindre'),
        ),
      ],
    ),
  );

  if (join == true && context.mounted) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HiveMessagingScreen(threadId: invite.thread.id),
      ),
    );
  }
}
