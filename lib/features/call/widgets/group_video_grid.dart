import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../controllers/call_controller.dart';
import '../models/call_state.dart';
import 'call_avatar.dart';

class GroupVideoGrid extends ConsumerWidget {
  const GroupVideoGrid({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(callControllerProvider);
    final controller = ref.read(callControllerProvider.notifier);

    if (state.viewMode == CallViewMode.speaker) {
      final pinned = state.pinnedParticipant;
      return Column(
        children: [
          Expanded(
            child: Container(
              margin: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF121520),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.indigoAccent.withValues(alpha: 0.5)),
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CallAvatar(
                      name: pinned.name,
                      avatarUrl: pinned.avatarUrl,
                      size: 88,
                      isSpeaking: pinned.isSpeaking && !pinned.isMuted,
                      isMuted: pinned.isMuted,
                      showMuteBadge: true,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '${pinned.name} (已置顶)',
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(
            height: 92,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              scrollDirection: Axis.horizontal,
              itemCount: state.participants.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, index) {
                final member = state.participants[index];
                return GestureDetector(
                  onTap: () => controller.pinParticipant(member.id),
                  child: Container(
                    width: 88,
                    decoration: BoxDecoration(
                      color: const Color(0xFF121520),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        CallAvatar(
                          name: member.name,
                          avatarUrl: member.avatarUrl,
                          size: 38,
                          isMuted: member.isMuted,
                          showMuteBadge: true,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          member.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white70, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 80, 12, 110),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 0.85,
      ),
      itemCount: state.participants.length,
      itemBuilder: (_, index) {
        final member = state.participants[index];
        return GestureDetector(
          onTap: () => controller.pinParticipant(member.id),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF121520),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: member.isSpeaking
                    ? const Color(0xFF34D399).withValues(alpha: 0.7)
                    : Colors.white.withValues(alpha: 0.12),
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                CallAvatar(
                  name: member.name,
                  avatarUrl: member.avatarUrl,
                  size: 64,
                  isSpeaking: member.isSpeaking && !member.isMuted,
                  isMuted: member.isMuted,
                  showMuteBadge: true,
                ),
                const SizedBox(height: 10),
                Text(
                  member.name,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
                const SizedBox(height: 4),
                Text(
                  member.isJoined ? '点击置顶' : '呼叫中…',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
