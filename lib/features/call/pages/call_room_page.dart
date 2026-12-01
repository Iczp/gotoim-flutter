import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../controllers/call_controller.dart';
import '../models/call_state.dart';
import '../widgets/call_avatar.dart';
import '../widgets/call_control_bar.dart';
import '../widgets/call_debug_panel.dart';
import '../widgets/draggable_pip_view.dart';
import '../widgets/group_video_grid.dart';
import '../widgets/incoming_call_banner.dart';
import '../widgets/screen_share_viewer.dart';
import 'call_pre_stage_page.dart';

class CallRoomUiPage extends ConsumerWidget {
  const CallRoomUiPage({super.key, this.showDebugPanel = true});

  final bool showDebugPanel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(callControllerProvider);
    final controller = ref.read(callControllerProvider.notifier);

    return Scaffold(
      backgroundColor: const Color(0xFF07090F),
      body: Stack(
        children: [
          if (state.callState == CallState.incoming &&
              state.incomingPresentation != IncomingPresentation.topBanner)
            const CallPreStagePage()
          else if (state.callState == CallState.calling ||
              state.callState == CallState.ended)
            const CallPreStagePage()
          else if (state.callState == CallState.active) ...[
            GestureDetector(
              onTap: controller.toggleImmersive,
              child: state.isScreenSharing
                  ? ScreenShareViewer(
                      sharerName: state.peer.name,
                      onStop: controller.toggleScreenSharing,
                    )
                  : state.isGroupCall
                      ? const GroupVideoGrid()
                      : Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CallAvatar(
                                name: state.peer.name,
                                avatarUrl: state.peer.avatarUrl,
                                size: 104,
                                isSpeaking:
                                    state.peer.isSpeaking && !state.isRemoteMuted,
                                isMuted: state.isRemoteMuted,
                                showMuteBadge: true,
                              ),
                              const SizedBox(height: 14),
                              Text(
                                state.peer.name,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                state.formattedDuration,
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
            ),
            if (!state.isGroupCall && !state.isAudioOnly)
              DraggablePipView(
                child: Center(
                  child: CallAvatar(
                    name: state.selfUser.name,
                    avatarUrl: state.selfUser.avatarUrl,
                    size: 44,
                    isMuted: state.isMuted,
                    showMuteBadge: true,
                  ),
                ),
              ),
            if (state.isWeakNetwork)
              SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Container(
                    margin: const EdgeInsets.only(top: 52),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Text(
                      '当前网络较弱，已自动降低清晰度',
                      style: TextStyle(color: Colors.amberAccent, fontSize: 12),
                    ),
                  ),
                ),
              ),
            const CallControlBar(),
          ],
          if (state.callState == CallState.incoming &&
              state.incomingPresentation == IncomingPresentation.topBanner)
            const IncomingCallBanner(),
          if (showDebugPanel) const CallDebugPanel(),
        ],
      ),
    );
  }
}
