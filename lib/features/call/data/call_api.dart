import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/application_providers.dart';
import '../../../core/network/api_client.dart';
import '../../auth/application/auth_controller.dart';

import 'call_models.dart';

final callApiProvider = Provider<CallApi>(
  (ref) => CallApi(
    ref.watch(apiClientProvider),
    readAccessToken: ref.read(tokenStorageProvider).readAccessToken,
  ),
);

class CallApi {
  CallApi(this._client, {this.readAccessToken});

  final ApiClient _client;
  final Future<String?> Function()? readAccessToken;

  Future<Map<String, dynamic>> active([String? sessionId]) => _client.get(
    '/api/chat/call/active',
    query: {if (sessionId != null) 'sessionId': sessionId},
  );

  Future<CallJoinResultDto> invite({
    required String requestId,
    required String sessionId,
    required String senderSessionUnitId,
    required int callMode,
    required int mediaType,
    required List<String> targetSessionUnitIds,
    String? callId,
  }) async {
    final resp = await _client.post<Map<String, dynamic>>(
      '/api/chat/call/invite',
      data: {
        'requestId': requestId,
        'sessionId': sessionId,
        'senderSessionUnitId': senderSessionUnitId,
        'callMode': callMode,
        'mediaType': mediaType,
        'targetSessionUnitIds': targetSessionUnitIds,
        if (callId != null) 'callId': callId,
      },
    );
    return CallJoinResultDto.fromJson(resp);
  }

  Future<CallJoinResultDto> accept({
    required String requestId,
    required String callId,
    required String sessionUnitId,
    required int inviteRound,
  }) async {
    final resp = await _client.post<Map<String, dynamic>>(
      '/api/chat/call/accept',
      data: {
        'requestId': requestId,
        'callId': callId,
        'sessionUnitId': sessionUnitId,
        'inviteRound': inviteRound,
      },
    );
    return CallJoinResultDto.fromJson(resp);
  }

  Future<void> reject({
    required String requestId,
    required String callId,
    required String sessionUnitId,
    required int inviteRound,
    String? reason,
  }) async {
    await _client.post<void>(
      '/api/chat/call/reject',
      data: {
        'requestId': requestId,
        'callId': callId,
        'sessionUnitId': sessionUnitId,
        'inviteRound': inviteRound,
        if (reason != null) 'reason': reason,
      },
    );
  }

  Future<void> hangup({
    required String requestId,
    required String callId,
    required String sessionUnitId,
  }) async {
    await _client.post<void>(
      '/api/chat/call/hangup',
      data: {
        'requestId': requestId,
        'callId': callId,
        'sessionUnitId': sessionUnitId,
      },
    );
  }

  Future<CallHeartbeatResultDto> heartbeat({
    required String callId,
    required String sessionUnitId,
  }) async {
    final resp = await _client.post<Map<String, dynamic>>(
      '/api/chat/call/heartbeat',
      data: {'callId': callId, 'sessionUnitId': sessionUnitId},
    );
    return CallHeartbeatResultDto.fromJson(resp);
  }

  Future<CallJoinResultDto> refreshToken({
    required String callId,
    required String sessionUnitId,
  }) async {
    final resp = await _client.post<Map<String, dynamic>>(
      '/api/chat/call/refresh-token',
      data: {'callId': callId, 'sessionUnitId': sessionUnitId},
    );
    return CallJoinResultDto.fromJson(resp);
  }

  Future<int?> setRecordingConsent({
    required String callId,
    required String sessionUnitId,
    required int roomEpoch,
    required String noticeVersion,
    required String requestId,
    required int decision,
  }) async {
    final response = await _client.post<Map<String, dynamic>>(
      '/api/chat/call/set-recording-consent',
      data: {
        'callId': callId,
        'sessionUnitId': sessionUnitId,
        'roomEpoch': roomEpoch,
        'noticeVersion': noticeVersion,
        'requestId': requestId,
        'decision': decision,
      },
    );
    return (response['status'] as num?)?.toInt();
  }

  Future<List<Map<String, dynamic>>> recordings(
    String callId,
    String unit,
  ) async {
    final data = await _client.get<List<dynamic>>(
      '/api/chat/call/recordings/${Uri.encodeComponent(unit)}',
      query: {'callIds': callId},
    );
    return data.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  Future<Map<String, dynamic>> recordingPlayback(String id, String unit) =>
      _client.get<Map<String, dynamic>>(
        '/api/chat/call/recording-playback',
        query: {'recordingId': id, 'sessionUnitId': unit},
      );

  Future<(Map<String, dynamic>, String)> sharedRecordingAccess(
    String id,
    String unit,
  ) async {
    final access = await _client.get<Map<String, dynamic>>(
      '/api/chat/call/share-access',
      query: {'shareId': id, 'sessionUnitId': unit},
    );
    final token = await readAccessToken?.call();
    if (token == null || token.isEmpty) throw StateError('Not authenticated');
    return (access, token);
  }
}
