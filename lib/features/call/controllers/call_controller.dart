import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/call_state.dart';

class CallController extends Notifier<CallUiState> {
  Timer? _timer;

  @override
  CallUiState build() {
    ref.onDispose(() => _timer?.cancel());
    return const CallUiState(
      peer: CallParticipant(
        id: 'peer-1001',
        name: '林知夏',
        avatarUrl: 'https://api.dicebear.com/9.x/avataaars/png?seed=LinZhixia',
        isSpeaking: true,
      ),
      selfUser: CallParticipant(
        id: 'self-001',
        name: '我',
        avatarUrl: 'https://api.dicebear.com/9.x/avataaars/png?seed=MeUser',
      ),
      participants: [
        CallParticipant(
          id: 'g-1',
          name: '林知夏',
          avatarUrl: 'https://api.dicebear.com/9.x/avataaars/png?seed=LinZhixia',
          isSpeaking: true,
          isHost: true,
          isPinned: true,
        ),
        CallParticipant(
          id: 'g-2',
          name: '陈默',
          avatarUrl: 'https://api.dicebear.com/9.x/avataaars/png?seed=ChenMo',
          isMuted: true,
        ),
        CallParticipant(
          id: 'g-3',
          name: '苏晚晴',
          avatarUrl: 'https://api.dicebear.com/9.x/avataaars/png?seed=SuWanqing',
          isCameraOff: true,
        ),
        CallParticipant(
          id: 'g-4',
          name: '顾远航',
          avatarUrl: 'https://api.dicebear.com/9.x/avataaars/png?seed=GuYuanhang',
          isJoined: false,
        ),
      ],
    );
  }

  void _startTimer() {
    _timer?.cancel();
    state = state.copyWith(durationSeconds: 0);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      state = state.copyWith(durationSeconds: state.durationSeconds + 1);
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void acceptCall({bool asAudioOnly = false}) {
    final nextKind = asAudioOnly
        ? (state.isGroupCall ? CallKind.groupAudio : CallKind.oneToOneAudio)
        : state.callKind;
    state = state.copyWith(
      callState: CallState.active,
      callKind: nextKind,
      isCameraOff: asAudioOnly ? true : state.isCameraOff,
    );
    _startTimer();
  }

  void rejectCall() {
    _stopTimer();
    state = state.copyWith(
      callState: CallState.ended,
      endReason: CallEndReason.rejected,
    );
  }

  void hangup() {
    _stopTimer();
    state = state.copyWith(
      callState: CallState.idle,
      isScreenSharing: false,
    );
  }

  void redial() {
    state = state.copyWith(callState: CallState.calling);
    _startTimer();
  }

  void minimize() {
    if (state.callState == CallState.active ||
        state.callState == CallState.calling) {
      state = state.copyWith(callState: CallState.minimized);
    }
  }

  void restore() {
    if (state.callState == CallState.minimized) {
      state = state.copyWith(callState: CallState.active);
    }
  }

  void toggleMute() {
    state = state.copyWith(isMuted: !state.isMuted);
  }

  void toggleCamera() {
    state = state.copyWith(isCameraOff: !state.isCameraOff);
  }

  void toggleRingtoneMute() {
    state = state.copyWith(isRingtoneMuted: !state.isRingtoneMuted);
  }

  void toggleWeakNetwork() {
    state = state.copyWith(isWeakNetwork: !state.isWeakNetwork);
  }

  void toggleScreenSharing() {
    state = state.copyWith(isScreenSharing: !state.isScreenSharing);
  }

  void toggleImmersive() {
    if (state.callState == CallState.active && !state.isAudioOnly) {
      state = state.copyWith(isImmersive: !state.isImmersive);
    }
  }

  void setViewMode(CallViewMode mode) {
    state = state.copyWith(viewMode: mode);
  }

  void pinParticipant(String id) {
    final updated = state.participants
        .map((p) => p.copyWith(isPinned: p.id == id))
        .toList();
    state = state.copyWith(
      participants: updated,
      viewMode: CallViewMode.speaker,
    );
  }

  void setMockState(
    CallState nextState, {
    CallKind? kind,
    IncomingPresentation? incomingPresentation,
    CallEndReason? endReason,
  }) {
    state = state.copyWith(
      callState: nextState,
      callKind: kind ?? state.callKind,
      incomingPresentation:
          incomingPresentation ?? state.incomingPresentation,
      endReason: endReason ?? state.endReason,
    );
    if (nextState == CallState.active || nextState == CallState.calling) {
      _startTimer();
    } else {
      _stopTimer();
    }
  }
}

final callControllerProvider =
    NotifierProvider<CallController, CallUiState>(CallController.new);
