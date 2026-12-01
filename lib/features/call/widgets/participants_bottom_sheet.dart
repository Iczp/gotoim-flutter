import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../controllers/call_controller.dart';
import 'call_avatar.dart';

Future<void> showParticipantsBottomSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF12141C),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => const _ParticipantsSheetBody(),
  );
}

class _ParticipantsSheetBody extends ConsumerWidget {
  const _ParticipantsSheetBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(callControllerProvider);
    final controller = ref.read(callControllerProvider.notifier);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '通话成员 (${state.participants.length})',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: state.participants.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, index) {
                  final member = state.participants[index];
                  return ListTile(
                    onTap: () {
                      controller.pinParticipant(member.id);
                      Navigator.of(context).pop();
                    },
                    leading: CallAvatar(
                      name: member.name,
                      avatarUrl: member.avatarUrl,
                      size: 42,
                      isSpeaking: member.isSpeaking && !member.isMuted,
                      isMuted: member.isMuted,
                      showMuteBadge: true,
                    ),
                    title: Text(
                      member.name,
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                    ),
                    subtitle: Text(
                      member.isMuted ? '已静音' : '麦克风已开启',
                      style: const TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                    trailing: member.isPinned
                        ? const Chip(label: Text('置顶'))
                        : null,
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
