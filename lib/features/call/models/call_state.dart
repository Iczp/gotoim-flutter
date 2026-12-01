enum CallState {
  idle,
  incoming,
  calling,
  active,
  minimized,
  ended,
}

enum CallKind {
  oneToOneVideo,
  oneToOneAudio,
  groupVideo,
  groupAudio,
}

enum IncomingPresentation {
  fullScreen,
  topBanner,
  groupInvite,
}

enum CallEndReason {
  noAnswer,
  busy,
  rejected,
  networkError,
}

enum CallViewMode {
  grid,
  speaker,
}

class CallParticipant {
  const CallParticipant({
    required this.id,
    required this.name,
    this.avatarUrl,
    this.isMuted = false,
    this.isCameraOff = false,
    this.isSpeaking = false,
    this.isHost = false,
    this.isPinned = false,
    this.isJoined = true,
  });

  final String id;
  final String name;
  final String? avatarUrl;
  final bool isMuted;
  final bool isCameraOff;
  final bool isSpeaking;
  final bool isHost;
  final bool isPinned;
  final bool isJoined;

  CallParticipant copyWith({
    String? id,
    String? name,
    String? avatarUrl,
    bool? isMuted,
    bool? isCameraOff,
    bool? isSpeaking,
    bool? isHost,
    bool? isPinned,
    bool? isJoined,
  }) {
    return CallParticipant(
      id: id ?? this.id,
      name: name ?? this.name,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      isMuted: isMuted ?? this.isMuted,
      isCameraOff: isCameraOff ?? this.isCameraOff,
      isSpeaking: isSpeaking ?? this.isSpeaking,
      isHost: isHost ?? this.isHost,
      isPinned: isPinned ?? this.isPinned,
      isJoined: isJoined ?? this.isJoined,
    );
  }
}

class CallUiState {
  const CallUiState({
    this.callState = CallState.idle,
    this.callKind = CallKind.oneToOneVideo,
    this.incomingPresentation = IncomingPresentation.fullScreen,
    this.endReason = CallEndReason.noAnswer,
    this.viewMode = CallViewMode.grid,
    this.durationSeconds = 0,
    this.isMuted = false,
    this.isRemoteMuted = false,
    this.isSpeaking = true,
    this.isCameraOff = false,
    this.isScreenSharing = false,
    this.isWeakNetwork = false,
    this.isRingtoneMuted = false,
    this.isImmersive = false,
    this.groupName = '产品研发核心群',
    required this.peer,
    required this.selfUser,
    this.participants = const [],
  });

  final CallState callState;
  final CallKind callKind;
  final IncomingPresentation incomingPresentation;
  final CallEndReason endReason;
  final CallViewMode viewMode;
  final int durationSeconds;
  final bool isMuted;
  final bool isRemoteMuted;
  final bool isSpeaking;
  final bool isCameraOff;
  final bool isScreenSharing;
  final bool isWeakNetwork;
  final bool isRingtoneMuted;
  final bool isImmersive;
  final String groupName;
  final CallParticipant peer;
  final CallParticipant selfUser;
  final List<CallParticipant> participants;

  bool get isGroupCall =>
      callKind == CallKind.groupVideo || callKind == CallKind.groupAudio;

  bool get isAudioOnly =>
      callKind == CallKind.oneToOneAudio || callKind == CallKind.groupAudio;

  String get formattedDuration {
    final mins = (durationSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (durationSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  CallParticipant get pinnedParticipant {
    for (final p in participants) {
      if (p.isPinned) return p;
    }
    return participants.isNotEmpty ? participants.first : peer;
  }

  CallUiState copyWith({
    CallState? callState,
    CallKind? callKind,
    IncomingPresentation? incomingPresentation,
    CallEndReason? endReason,
    CallViewMode? viewMode,
    int? durationSeconds,
    bool? isMuted,
    bool? isRemoteMuted,
    bool? isSpeaking,
    bool? isCameraOff,
    bool? isScreenSharing,
    bool? isWeakNetwork,
    bool? isRingtoneMuted,
    bool? isImmersive,
    String? groupName,
    CallParticipant? peer,
    CallParticipant? selfUser,
    List<CallParticipant>? participants,
  }) {
    return CallUiState(
      callState: callState ?? this.callState,
      callKind: callKind ?? this.callKind,
      incomingPresentation: incomingPresentation ?? this.incomingPresentation,
      endReason: endReason ?? this.endReason,
      viewMode: viewMode ?? this.viewMode,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      isMuted: isMuted ?? this.isMuted,
      isRemoteMuted: isRemoteMuted ?? this.isRemoteMuted,
      isSpeaking: isSpeaking ?? this.isSpeaking,
      isCameraOff: isCameraOff ?? this.isCameraOff,
      isScreenSharing: isScreenSharing ?? this.isScreenSharing,
      isWeakNetwork: isWeakNetwork ?? this.isWeakNetwork,
      isRingtoneMuted: isRingtoneMuted ?? this.isRingtoneMuted,
      isImmersive: isImmersive ?? this.isImmersive,
      groupName: groupName ?? this.groupName,
      peer: peer ?? this.peer,
      selfUser: selfUser ?? this.selfUser,
      participants: participants ?? this.participants,
    );
  }
}
