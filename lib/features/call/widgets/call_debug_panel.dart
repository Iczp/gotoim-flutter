import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../controllers/call_controller.dart';
import '../models/call_state.dart';

class CallDebugPanel extends ConsumerStatefulWidget {
  const CallDebugPanel({super.key});

  @override
  ConsumerState<CallDebugPanel> createState() => _CallDebugPanelState();
}

class _CallDebugPanelState extends ConsumerState<CallDebugPanel> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final controller = ref.read(callControllerProvider.notifier);
    final state = ref.watch(callControllerProvider);

    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF12141C).withValues(alpha: 0.88),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.bug_report, size: 16, color: Colors.indigoAccent),
                    const SizedBox(width: 6),
                    Text(
                      'Call Debug (${state.callState.name})',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: Colors.white70,
                    ),
                  ],
                ),
              ),
              if (_expanded) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _chip('来电全屏', () {
                      controller.setMockState(
                        CallState.incoming,
                        kind: CallKind.oneToOneVideo,
                        incomingPresentation: IncomingPresentation.fullScreen,
                      );
                    }),
                    _chip('来电横幅', () {
                      controller.setMockState(
                        CallState.incoming,
                        kind: CallKind.oneToOneVideo,
                        incomingPresentation: IncomingPresentation.topBanner,
                      );
                    }),
                    _chip('群聊邀请', () {
                      controller.setMockState(
                        CallState.incoming,
                        kind: CallKind.groupVideo,
                        incomingPresentation: IncomingPresentation.groupInvite,
                      );
                    }),
                    _chip('呼叫中', () {
                      controller.setMockState(
                        CallState.calling,
                        kind: CallKind.oneToOneVideo,
                      );
                    }),
                    _chip('1v1视频', () {
                      controller.setMockState(
                        CallState.active,
                        kind: CallKind.oneToOneVideo,
                      );
                    }),
                    _chip('群聊', () {
                      controller.setMockState(
                        CallState.active,
                        kind: CallKind.groupVideo,
                      );
                    }),
                    _chip('弱网:${state.isWeakNetwork ? "开" : "关"}', controller.toggleWeakNetwork),
                    _chip('静音:${state.isMuted ? "开" : "关"}', controller.toggleMute),
                    _chip('无人接听', () {
                      controller.setMockState(
                        CallState.ended,
                        endReason: CallEndReason.noAnswer,
                      );
                    }),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          style: const TextStyle(color: Colors.white, fontSize: 11),
        ),
      ),
    );
  }
}
