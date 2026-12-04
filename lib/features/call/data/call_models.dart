class CallJoinResultDto {
  const CallJoinResultDto({
    required this.callId,
    required this.sessionId,
    required this.stateVersion,
    required this.callMode,
    required this.mediaType,
    required this.roomName,
    required this.roomEpoch,
    required this.rtcUrl,
    required this.token,
    required this.iceTransportPolicy,
    this.expireAt,
    this.recordingNoticeVersion,
    this.recordingTrigger,
  });

  final String callId;
  final String sessionId;
  final String stateVersion;
  final int callMode;
  final int mediaType;
  final String roomName;
  final int roomEpoch;
  final String rtcUrl;
  final String token;
  final String iceTransportPolicy;
  final int? expireAt;
  final String? recordingNoticeVersion;
  final String? recordingTrigger;

  factory CallJoinResultDto.fromJson(Map<String, dynamic> json) {
    return CallJoinResultDto(
      callId: json['callId']?.toString() ?? '',
      sessionId: json['sessionId']?.toString() ?? '',
      stateVersion: json['stateVersion']?.toString() ?? '0',
      callMode: (json['callMode'] as num?)?.toInt() ?? 1,
      mediaType: (json['mediaType'] as num?)?.toInt() ?? 2,
      roomName: json['roomName']?.toString() ?? '',
      roomEpoch: (json['roomEpoch'] as num?)?.toInt() ?? 1,
      rtcUrl: json['rtcUrl']?.toString() ?? '',
      token: json['token']?.toString() ?? '',
      iceTransportPolicy: json['iceTransportPolicy']?.toString() ?? 'all',
      expireAt: (json['expireAt'] as num?)?.toInt(),
      recordingNoticeVersion: json['recordingNoticeVersion'] as String?,
      recordingTrigger: json['recordingTrigger'] as String?,
    );
  }
}

class CallHeartbeatResultDto {
  const CallHeartbeatResultDto({
    required this.serverTime,
    required this.stateVersion,
    required this.roomEpoch,
    required this.state,
    this.recordingStatus,
    this.recordingStateVersion,
    this.recordingTrigger,
  });

  final int serverTime;
  final String stateVersion;
  final int roomEpoch;
  final int state;
  final int? recordingStatus;
  final String? recordingStateVersion;
  final String? recordingTrigger;

  factory CallHeartbeatResultDto.fromJson(Map<String, dynamic> json) {
    return CallHeartbeatResultDto(
      serverTime: (json['serverTime'] as num?)?.toInt() ?? 0,
      stateVersion: json['stateVersion']?.toString() ?? '0',
      roomEpoch: (json['roomEpoch'] as num?)?.toInt() ?? 1,
      state: (json['state'] as num?)?.toInt() ?? 1,
      recordingStatus: (json['recordingStatus'] as num?)?.toInt(),
      recordingStateVersion: json['recordingStateVersion'] as String?,
      recordingTrigger: json['recordingTrigger'] as String?,
    );
  }
}

String callRecordingStatusLabel(int? status) => switch (status) {
  1 || 2 => '正在准备录制',
  3 => '录制中',
  4 => '正在停止录制',
  5 => '可播放',
  6 => '已取消录制',
  7 => '录制失败',
  8 => '录制已过期',
  _ => '',
};
