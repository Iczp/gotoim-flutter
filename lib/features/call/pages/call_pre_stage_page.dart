import 'dart:ui';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../controllers/call_controller.dart';
import '../models/call_state.dart';
import '../widgets/call_avatar.dart';

class CallPreStagePage extends ConsumerWidget {
  const CallPreStagePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(callControllerProvider);
    final controller = ref.read(callControllerProvider.notifier);
    final bgUrl = state.peer.avatarUrl?.trim() ?? '';

    return Scaffold(
      backgroundColor: const Color(0xFF07090F),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (bgUrl.isNotEmpty)
            CachedNetworkImage(
              imageUrl: bgUrl,
              fit: BoxFit.cover,
              errorWidget: (_, __, ___) => const SizedBox.shrink(),
            ),
          BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 32, sigmaY: 32),
            child: Container(color: Colors.black.withValues(alpha: 0.62)),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Column(
                children: [
                  Align(
                    alignment: Alignment.topRight,
                    child: IconButton(
                      onPressed: controller.toggleRingtoneMute,
                      icon: Icon(
                        state.isRingtoneMuted
                            ? Icons.notifications_off
                            : Icons.notifications_active,
                        color: Colors.white70,
                      ),
                    ),
                  ),
                  const Spacer(),
                  CallAvatar(
                    name: state.peer.name,
                    avatarUrl: state.peer.avatarUrl,
                    size: 108,
                    isSpeaking: state.callState != CallState.ended,
                  ),
                  const SizedBox(height: 20),
                  Text(
                    state.peer.name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _subtitle(state),
                    style: const TextStyle(color: Colors.white70, fontSize: 14),
                  ),
                  const Spacer(),
                  _buildActions(state, controller),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _subtitle(CallUiState state) {
    switch (state.callState) {
      case CallState.incoming:
        return state.isGroupCall ? '${state.groupName} · 邀请你加入' : '邀请你进行视频通话…';
      case CallState.calling:
        return '正在等待对方接听 · ${state.formattedDuration}';
      case CallState.ended:
        return switch (state.endReason) {
          CallEndReason.busy => '对方忙线中',
          CallEndReason.rejected => '对方已拒绝',
          CallEndReason.networkError => '网络连接异常',
          CallEndReason.noAnswer => '对方暂未接听',
        };
      default:
        return '';
    }
  }

  Widget _buildActions(CallUiState state, CallController controller) {
    if (state.callState == CallState.incoming) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _CircleAction(
            icon: Icons.call_end,
            label: '拒绝',
            color: Colors.redAccent,
            onTap: controller.rejectCall,
          ),
          _CircleAction(
            icon: Icons.phone,
            label: '转语音',
            color: Colors.indigoAccent,
            onTap: () => controller.acceptCall(asAudioOnly: true),
          ),
          _CircleAction(
            icon: Icons.videocam,
            label: '接听',
            color: const Color(0xFF10B981),
            onTap: () => controller.acceptCall(asAudioOnly: false),
          ),
        ],
      );
    }

    if (state.callState == CallState.calling) {
      return _CircleAction(
        icon: Icons.call_end,
        label: '取消',
        color: Colors.redAccent,
        onTap: controller.hangup,
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _CircleAction(
          icon: Icons.close,
          label: '关闭',
          color: Colors.white24,
          onTap: controller.hangup,
        ),
        _CircleAction(
          icon: Icons.refresh,
          label: '重呼',
          color: const Color(0xFF10B981),
          onTap: controller.redial,
        ),
      ],
    );
  }
}

class _CircleAction extends StatelessWidget {
  const _CircleAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          CircleAvatar(
            radius: 30,
            backgroundColor: color,
            child: Icon(icon, color: Colors.white, size: 28),
          ),
          const SizedBox(height: 8),
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ],
      ),
    );
  }
}
