import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../controllers/call_controller.dart';
import 'participants_bottom_sheet.dart';

class CallControlBar extends ConsumerWidget {
  const CallControlBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(callControllerProvider);
    final controller = ref.read(callControllerProvider.notifier);

    if (state.isImmersive) return const SizedBox.shrink();

    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(32),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.45),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(32),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF12141C).withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(32),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                ),
                child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _ActionBtn(
                icon: state.isMuted ? Icons.mic_off : Icons.mic,
                active: state.isMuted,
                onTap: controller.toggleMute,
              ),
              if (!state.isAudioOnly)
                _ActionBtn(
                  icon: state.isCameraOff ? Icons.videocam_off : Icons.videocam,
                  active: state.isCameraOff,
                  onTap: controller.toggleCamera,
                ),
              _ActionBtn(
                icon: Icons.screen_share,
                active: state.isScreenSharing,
                onTap: controller.toggleScreenSharing,
              ),
              if (state.isGroupCall)
                _ActionBtn(
                  icon: Icons.group,
                  active: false,
                  onTap: () => showParticipantsBottomSheet(context),
                ),
              _ActionBtn(
                icon: Icons.picture_in_picture_alt,
                active: false,
                onTap: controller.minimize,
              ),
              GestureDetector(
                onTap: controller.hangup,
                child: const CircleAvatar(
                  radius: 22,
                  backgroundColor: Colors.redAccent,
                  child: Icon(Icons.call_end, color: Colors.white),
                ),
              ),
            ],
          ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  const _ActionBtn({
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: CircleAvatar(
        radius: 21,
        backgroundColor: active
            ? Colors.indigoAccent.withValues(alpha: 0.85)
            : Colors.white.withValues(alpha: 0.12),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    );
  }
}
