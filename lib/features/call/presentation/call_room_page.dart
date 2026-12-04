import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../core/network/api_exception.dart';
import '../data/call_models.dart';

import 'call_prototype_widgets.dart';

class _RecordingIndicator extends StatelessWidget {
  const _RecordingIndicator();

  @override
  Widget build(BuildContext context) => const DecoratedBox(
    decoration: BoxDecoration(color: Colors.black87),
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Text(
        '● 录制中',
        style: TextStyle(
          color: Colors.redAccent,
          fontSize: 10,
          decoration: TextDecoration.none,
        ),
      ),
    ),
  );
}

class CallRoomPage extends StatefulWidget {
  const CallRoomPage({
    super.key,
    required this.joinResult,
    required this.onHangup,
    required this.heartbeat,
    required this.refreshCredentials,
    required this.ended,
    required this.onClose,
    this.onInviteMore,
    this.onRecordingConsent,
    this.recordingUpdates,
    this.audioOnly = false,
    this.peerName = '对方',
    this.peerAvatarUrl,
  });

  final CallJoinResultDto joinResult;
  final Future<void> Function() onHangup;
  final Future<CallHeartbeatResultDto> Function() heartbeat;
  final Future<CallJoinResultDto> Function() refreshCredentials;
  final Stream<Object?> ended;
  final Stream<CallHeartbeatResultDto>? recordingUpdates;
  final VoidCallback onClose;
  final bool audioOnly;
  final Future<bool> Function(BuildContext)? onInviteMore;
  final Future<int?> Function(
    int epoch,
    String notice,
    String request,
    int decision,
  )?
  onRecordingConsent;
  final String peerName;
  final String? peerAvatarUrl;

  @override
  State<CallRoomPage> createState() => _CallRoomPageState();
}

class _CallRoomPageState extends State<CallRoomPage> {
  Room? _room;
  bool _muted = false;
  bool _cameraOff = false;
  bool _screenSharing = false;
  bool _screenSharePending = false;
  String? _screenShareNotice;
  bool _ending = false;
  bool _endingLocally = false;
  bool _closed = false;
  bool _invitingMore = false;
  bool _minimized = false;
  Offset? _floatingPosition;
  bool _systemPip = false;
  static const _pipChannel = MethodChannel('com.gotoim.call_pip');
  bool get _supportsSystemPip =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool _selfOnMain = false;
  bool _speakerView = false;
  bool _drawerOpen = false;
  bool _sharePickerOpen = false;
  String? _pinnedMember;
  DateTime? _connectedAt;
  Timer? _elapsedTimer;
  String _stageChoice = 'auto';
  bool _connecting = false;
  bool _syncing = false;
  int _heartbeatFailures = 0;
  DateTime? _nextHeartbeatAt;
  late int _roomEpoch;
  Timer? _heartbeat;
  StreamSubscription<Object?>? _ended;
  StreamSubscription<CallHeartbeatResultDto>? _recordingUpdates;
  String _status = '正在连接...';
  String? _recordingNoticeVersion;
  String? _recordingTrigger;
  int? _recordingStatus;
  String? _recordingStateVersion;
  int? _recordingDecision;
  ({int decision, String id})? _recordingRequest;
  bool _recordingSending = false;
  bool _recordingPublicationPaused = false;
  String? _recordingFeedback;

  @override
  void initState() {
    super.initState();
    _roomEpoch = widget.joinResult.roomEpoch;
    _recordingNoticeVersion = widget.joinResult.recordingNoticeVersion;
    _recordingTrigger = widget.joinResult.recordingTrigger;
    _cameraOff = widget.audioOnly;
    if (_supportsSystemPip) _pipChannel.setMethodCallHandler(_onPipCall);
    _ended = widget.ended.listen((_) => _closeEnded());
    _recordingUpdates = widget.recordingUpdates?.listen(_applyRecordingState);
    _heartbeat = Timer.periodic(
      const Duration(seconds: 4),
      (_) => unawaited(_reconcile()),
    );
    unawaited(_connect(widget.joinResult));
  }

  Future<void> _reconcile() async {
    if (!mounted ||
        _closed ||
        _ending ||
        _syncing ||
        _connecting ||
        (_nextHeartbeatAt != null &&
            DateTime.now().isBefore(_nextHeartbeatAt!))) {
      return;
    }
    _syncing = true;
    try {
      final state = await widget.heartbeat();
      if (!mounted || _closed || _ending) return;
      final recovered = _heartbeatFailures > 0;
      _heartbeatFailures = 0;
      _nextHeartbeatAt = null;
      if (recovered && _room != null) _onRoomChanged();
      _applyRecordingState(state);
      if (state.state == 4) {
        _closeEnded();
      } else if (!_endingLocally &&
          (state.roomEpoch > _roomEpoch ||
              _room?.connectionState == ConnectionState.disconnected ||
              _room == null)) {
        setState(() => _status = '正在重连');
        final credentials = await widget.refreshCredentials();
        if (mounted && !_closed && !_endingLocally) await _connect(credentials);
      }
    } catch (_) {
      _heartbeatFailures++;
      final seconds = 4 * (1 << (_heartbeatFailures - 1).clamp(0, 3));
      _nextHeartbeatAt = DateTime.now().add(Duration(seconds: seconds));
      if (mounted && !_closed && !_endingLocally && _heartbeatFailures >= 2) {
        setState(() => _status = '网络不稳定，正在重新连接…');
      }
    } finally {
      _syncing = false;
    }
  }

  void _applyRecordingState(CallHeartbeatResultDto state) {
    final version = state.recordingStateVersion;
    if (!mounted ||
        _closed ||
        state.roomEpoch != _roomEpoch ||
        version == null ||
        version.compareTo(_recordingStateVersion ?? '') <= 0) {
      return;
    }
    setState(() {
      _recordingStatus = state.recordingStatus;
      _recordingTrigger = state.recordingTrigger ?? _recordingTrigger;
      _recordingStateVersion = version;
      if (_recordingStatus != null) _recordingFeedback = null;
      if ((_recordingStatus ?? 0) >= 5) _recordingPublicationPaused = false;
    });
  }

  Future<void> _onPipCall(MethodCall call) async {
    if (!mounted || call.method != 'modeChanged') return;
    final inPip = call.arguments == true;
    if (!inPip && _closed) {
      widget.onClose();
      return;
    }
    setState(() => _systemPip = inPip);
  }

  Future<void> _setSystemPipActive(bool active) async {
    if (!_supportsSystemPip) return;
    try {
      await _pipChannel.invokeMethod<void>('setActive', {
        'active': active,
        'video': widget.joinResult.mediaType == 2,
      });
    } on PlatformException catch (error) {
      debugPrint('[RTC] picture-in-picture failed: ${error.code}');
    } on MissingPluginException {
      // The application window still supports its in-app floating view.
    }
  }

  void _closeEnded() {
    if (!mounted || _closed) return;
    _closed = true;
    unawaited(_setSystemPipActive(false));
    if (_systemPip) {
      _heartbeat?.cancel();
      final room = _room;
      room?.removeListener(_onRoomChanged);
      setState(() {
        _room = null;
        _status = '通话已结束';
      });
      unawaited(_releaseMedia(room));
      return;
    }
    widget.onClose();
  }

  Future<void> _connect(CallJoinResultDto credentials) async {
    _connecting = true;
    await [
      Permission.microphone,
      if (credentials.mediaType == 2 && !widget.audioOnly) Permission.camera,
    ].request();
    if (!mounted || _closed || _endingLocally) {
      _connecting = false;
      return;
    }
    final previous = _room;
    _room = null;
    previous?.removeListener(_onRoomChanged);
    if (previous != null) await _releaseMedia(previous);

    final room = Room(
      roomOptions: const RoomOptions(adaptiveStream: true, dynacast: true),
    );
    room.addListener(_onRoomChanged);

    final policy = credentials.iceTransportPolicy == 'relay' ? 'relay' : 'all';

    try {
      await room.connect(
        credentials.rtcUrl,
        credentials.token,
        connectOptions: ConnectOptions(
          rtcConfiguration: RTCConfiguration(
            iceTransportPolicy: policy == 'relay'
                ? RTCIceTransportPolicy.relay
                : RTCIceTransportPolicy.all,
          ),
        ),
        fastConnectOptions: FastConnectOptions(
          microphone: TrackOption(
            enabled:
                !_recordingPublicationPaused ||
                credentials.roomEpoch != _roomEpoch,
          ),
          camera: TrackOption(
            enabled:
                credentials.mediaType == 2 &&
                !widget.audioOnly &&
                (!_recordingPublicationPaused ||
                    credentials.roomEpoch != _roomEpoch),
          ),
        ),
      );

      if (!mounted || _closed || _endingLocally) {
        await room.dispose();
        return;
      }
      setState(() {
        _room = room;
        if (_roomEpoch != credentials.roomEpoch) {
          _recordingDecision = null;
          _recordingRequest = null;
          _recordingStatus = null;
          _recordingStateVersion = null;
          _recordingPublicationPaused = false;
        }
        _roomEpoch = credentials.roomEpoch;
        _recordingNoticeVersion = credentials.recordingNoticeVersion;
        _recordingTrigger = credentials.recordingTrigger;
      });
      _onRoomChanged();
      unawaited(_setSystemPipActive(true));
      debugPrint(
        '[RTC] media connected callId=${credentials.callId} epoch=${credentials.roomEpoch}',
      );
    } catch (error) {
      await room.dispose();
      debugPrint('[RTC] media connect failed: $error');
      if (mounted && !_closed && !_endingLocally) {
        setState(() => _status = '媒体连接失败：$error');
      }
    } finally {
      _connecting = false;
    }
  }

  String get _elapsed {
    final start = _connectedAt;
    if (start == null) return '00:00';
    final seconds = DateTime.now().difference(start).inSeconds;
    return '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  Widget _buildDialer() => DecoratedBox(
    decoration: callBackground,
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CallGlass(
            radius: 80,
            padding: const EdgeInsets.all(12),
            child: CallAvatar(
              widget.peerName,
              url: widget.peerAvatarUrl,
              size: 100,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            widget.peerName,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 23,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(_status, style: const TextStyle(color: Colors.white70)),
        ],
      ),
    ),
  );

  void _onRoomChanged() {
    if (mounted && _room != null) {
      if (_connectedAt == null && _room!.remoteParticipants.isNotEmpty) {
        _connectedAt = DateTime.now();
        _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted && !_closed) setState(() {});
        });
      }
      if (_screenSharing &&
          !_screenSharePending &&
          _room!.localParticipant?.isScreenShareEnabled() != true) {
        _screenSharing = false;
        unawaited(_stopProjectionService());
      }
      setState(() {
        _status = switch (_room!.connectionState) {
          ConnectionState.reconnecting => '正在重连',
          ConnectionState.disconnected => '媒体连接已断开',
          _ =>
            _room!.remoteParticipants.isEmpty
                ? (_connectedAt == null ? '正在等待对方连接…' : '对方连接中断，等待重新连接…')
                : '通话中',
        };
      });
    }
  }

  Future<void> _toggleMute() async {
    final room = _room;
    if (room == null || _recordingPublicationPaused) return;
    _muted = !_muted;
    await room.localParticipant?.setMicrophoneEnabled(!_muted);
    setState(() {});
  }

  Future<void> _setRecordingConsent(int decision) async {
    final callback = widget.onRecordingConsent;
    final notice = _recordingNoticeVersion;
    final epoch = _roomEpoch;
    if (_recordingSending || callback == null || notice == null) return;
    final previous = _recordingRequest;
    final request = previous?.decision == decision
        ? previous!.id
        : DateTime.now().microsecondsSinceEpoch.toString();
    setState(() {
      _recordingRequest = (decision: decision, id: request);
      _recordingSending = true;
      _recordingFeedback = null;
      if (decision == 3) _recordingPublicationPaused = true;
    });
    try {
      if (decision == 3) {
        final local = _room?.localParticipant;
        if (local != null) {
          await local.setMicrophoneEnabled(false);
          await local.setCameraEnabled(false);
          if (local.isScreenShareEnabled()) {
            await local.setScreenShareEnabled(false);
          }
          await _stopProjectionService();
        }
        if (!mounted || epoch != _roomEpoch) return;
        setState(() {
          _muted = true;
          _cameraOff = true;
          _screenSharing = false;
        });
      }
      final status = await callback(epoch, notice, request, decision);
      if (!mounted || epoch != _roomEpoch) return;
      setState(() {
        _recordingDecision = decision;
        _recordingStatus = status ?? _recordingStatus;
        _recordingFeedback = decision == 1 && status == null
            ? '已同意，等待对方同意'
            : null;
        if (decision == 3 && (status == null || status >= 5)) {
          _recordingPublicationPaused = false;
        }
      });
    } catch (_) {
      if (mounted && epoch == _roomEpoch) {
        setState(() => _recordingFeedback = '录制选择未确认，请重试');
      }
    } finally {
      if (mounted) setState(() => _recordingSending = false);
    }
  }

  Future<void> _toggleCamera() async {
    final room = _room;
    if (room == null || _recordingPublicationPaused) return;
    _cameraOff = !_cameraOff;
    await room.localParticipant?.setCameraEnabled(!_cameraOff);
    setState(() {});
  }

  Future<void> _toggleScreenShare({bool changeSource = false}) async {
    final room = _room;
    final participant = room?.localParticipant;
    if (participant == null ||
        _screenSharePending ||
        _endingLocally ||
        _recordingPublicationPaused) {
      return;
    }

    setState(() {
      _screenSharePending = true;
      _screenShareNotice = null;
    });
    var stopping = _screenSharing;
    var stage = stopping ? 'stop' : 'select-source';
    String? desktopSource;
    final desktop =
        !kIsWeb &&
        const {
          TargetPlatform.windows,
          TargetPlatform.macOS,
          TargetPlatform.linux,
        }.contains(defaultTargetPlatform);
    try {
      if (desktop && (!stopping || changeSource)) {
        final previous = _minimized;
        setState(() => _minimized = true);
        try {
          // ignore: experimental_member_use
          desktopSource = await ScreenSelectDialog.show(
            context,
            titleText: '选择要共享的内容',
            screenTabText: '整个屏幕',
            windowTabText: '应用窗口',
            cancelText: '取消',
            shareText: '确认共享',
          );
        } finally {
          if (mounted) setState(() => _minimized = previous);
        }
        if (!mounted ||
            _room != room ||
            _endingLocally ||
            _closed ||
            desktopSource == null)
          return;
      }
      if (stopping) {
        await participant.setScreenShareEnabled(false);
        _screenSharing = false;
        await _stopProjectionService();
        if (!changeSource) return;
        stopping = false;
      }
      if (_supportsSystemPip) {
        await _setSystemPipActive(false);
        stage = 'prepare-projection';
        final serviceReady = await _pipChannel
            .invokeMethod<bool>('startScreenShareService', {
              'beforeConsent': true,
            })
            .timeout(const Duration(seconds: 5));
        if (!mounted || _room != room || _endingLocally || _closed) return;
        stage = 'projection-consent';
        // The pinned LiveKit SDK exposes Android capture consent through this API.
        // ignore: experimental_member_use
        final granted = await Hardware.instance.requestCapturePermission();
        if (!mounted || _room != room || _endingLocally || _closed) return;
        if (!granted) {
          _screenShareNotice = '已取消屏幕共享';
          return;
        }
        if (serviceReady != true) {
          stage = 'start-projection';
          await _pipChannel
              .invokeMethod<bool>('startScreenShareService')
              .timeout(const Duration(seconds: 5));
        }
      }
      if (!mounted || _room != room || _endingLocally || _closed) return;
      stage = 'publish-screen';
      final publication = await participant.setScreenShareEnabled(
        true,
        screenShareCaptureOptions: desktopSource == null
            ? null
            : ScreenShareCaptureOptions(sourceId: desktopSource),
      );
      if (!mounted || _room != room || _endingLocally || _closed) {
        await participant.setScreenShareEnabled(false);
        return;
      }
      _screenSharing = publication != null;
      if (_screenSharing) _stageChoice = 'auto';
      if (!_screenSharing) {
        _screenShareNotice = '屏幕共享未启动，请检查系统权限';
        unawaited(_showScreenSharePermissionGuide());
      }
    } catch (error) {
      debugPrint(
        '[RTC] screen share failed callId=${widget.joinResult.callId} '
        'stage=$stage type=${error.runtimeType} '
        'code=${error is PlatformException ? error.code : "-"}',
      );
      _screenShareNotice = stopping ? '停止共享失败，请重试' : '屏幕共享未启动，请检查系统权限';
      if (!stopping) {
        unawaited(_showScreenSharePermissionGuide());
      }
    } finally {
      if (!_screenSharing) await _stopProjectionService();
      if (mounted && _room == room && !_endingLocally && !_closed) {
        if (_supportsSystemPip) unawaited(_setSystemPipActive(true));
        setState(() => _screenSharePending = false);
      } else {
        _screenSharePending = false;
      }
    }
  }

  Future<void> _showScreenSharePermissionGuide() async {
    if (!mounted || _endingLocally || _closed) return;
    final goSettings = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF151824),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          '需要屏幕共享权限',
          style: TextStyle(color: Colors.white, fontSize: 17),
        ),
        content: const Text(
          '屏幕共享未启动，请确认已授予应用“屏幕录制、通知与悬浮窗”等系统权限后重试。',
          style: TextStyle(color: Colors.white70, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消', style: TextStyle(color: Colors.white60)),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF6366F1),
            ),
            child: const Text('去系统设置'),
          ),
        ],
      ),
    );
    if (goSettings == true) {
      await openAppSettings();
    }
  }

  Future<void> _stopProjectionService() async {
    if (!_supportsSystemPip) return;
    try {
      await _pipChannel.invokeMethod<void>('stopScreenShareService');
    } on PlatformException catch (error) {
      debugPrint('[RTC] stop projection service failed: ${error.code}');
    } on MissingPluginException {
      // No Android screen projection channel is registered here.
    }
  }

  Future<void> _inviteMore() async {
    final invite = widget.onInviteMore;
    if (invite == null || _invitingMore || _endingLocally || _closed) return;
    final wasMinimized = _minimized;
    setState(() {
      _invitingMore = true;
      _minimized = true;
    });
    try {
      if (await invite(context) && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已发送邀请')));
      }
    } catch (error) {
      debugPrint('[RTC] group invite failed type=${error.runtimeType}');
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('邀请失败，请检查通话人数和成员状态')));
    } finally {
      if (mounted)
        setState(() {
          _invitingMore = false;
          _minimized = wasMinimized;
        });
    }
  }

  Future<void> _hangup() async {
    if (_ending || _closed) return;
    if (_endingLocally) {
      unawaited(widget.onHangup().catchError((_) {}));
      _closeEnded();
      return;
    }
    setState(() {
      _ending = true;
      _endingLocally = true;
      _status = '正在结束通话…';
    });
    unawaited(_setSystemPipActive(false));
    final room = _room;
    _room = null;
    room?.removeListener(_onRoomChanged);
    unawaited(_releaseMedia(room));
    try {
      await widget.onHangup();
      debugPrint(
        '[RTC] server confirmed end callId=${widget.joinResult.callId}',
      );
      _closeEnded();
    } catch (error) {
      final failure = error is ApiException ? error : null;
      if (failure?.code == 'Call:CallEnded') {
        _closeEnded();
        return;
      }
      debugPrint(
        '[RTC] hangup request failed callId=${widget.joinResult.callId} '
        'status=${failure?.statusCode} code=${failure?.code}',
      );
      if (!mounted || _closed) return;
      setState(() {
        _ending = false;
        _status = '已停止本机媒体，结束尚未确认。点击挂断可重试';
      });
    }
  }

  Future<void> _releaseMedia(Room? room) async {
    if (room == null) return;
    try {
      await room.disconnect();
    } catch (_) {
      debugPrint(
        '[RTC] local disconnect failed callId=${widget.joinResult.callId}',
      );
    } finally {
      try {
        await room.dispose();
      } catch (_) {
        debugPrint(
          '[RTC] room disposal failed callId=${widget.joinResult.callId}',
        );
      } finally {
        _screenSharing = false;
        await _stopProjectionService();
      }
    }
  }

  @override
  void dispose() {
    if (_supportsSystemPip) {
      _pipChannel.setMethodCallHandler(null);
      unawaited(_setSystemPipActive(false));
      unawaited(_stopProjectionService());
    }
    _heartbeat?.cancel();
    _elapsedTimer?.cancel();
    unawaited(_ended?.cancel());
    unawaited(_recordingUpdates?.cancel());
    _room?.removeListener(_onRoomChanged);
    _room?.dispose();
    super.dispose();
  }

  CallMemberTile _member(Participant participant, bool onlyPeer) {
    final mic = participant.isMicrophoneEnabled();
    final camera = participant.getTrackPublicationBySource(TrackSource.camera);
    final name = participant is LocalParticipant
        ? '我'
        : participant.name.trim().isNotEmpty
        ? participant.name
        : onlyPeer && widget.joinResult.callMode == 1
        ? widget.peerName
        : '成员 ${participant.identity.split(':').first}';
    return CallMemberTile(
      id: participant.identity,
      name: name,
      mic: mic,
      camera: participant.isCameraEnabled(),
      level: mic && participant.isSpeaking ? participant.audioLevel : 0,
      video: camera?.muted == false && camera?.track is VideoTrack
          ? camera!.track as VideoTrack
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final remoteParticipants = _room?.remoteParticipants.values.toList() ?? [];
    VideoTrack? remoteVideo;
    VideoTrack? remoteScreen;
    for (final p in remoteParticipants) {
      for (final pub in p.videoTrackPublications) {
        if (pub.subscribed && !pub.muted && pub.track is VideoTrack) {
          if (pub.source == TrackSource.screenShareVideo) {
            remoteScreen ??= pub.track as VideoTrack;
          } else {
            remoteVideo ??= pub.track as VideoTrack;
          }
        }
      }
      if (remoteVideo != null && remoteScreen != null) break;
    }

    final local = _room?.localParticipant;
    final cameraTrack = local?.getTrackPublicationBySource(TrackSource.camera);
    final screenTrack = local?.getTrackPublicationBySource(
      TrackSource.screenShareVideo,
    );
    final localVideo =
        cameraTrack?.muted == false && cameraTrack?.track is VideoTrack
        ? cameraTrack!.track as VideoTrack
        : null;
    final localScreen =
        screenTrack?.muted == false && screenTrack?.track is VideoTrack
        ? screenTrack!.track as VideoTrack
        : null;
    final cameraMain = _selfOnMain
        ? localVideo ?? remoteVideo
        : remoteVideo ?? localVideo;
    final effectiveStage = switch (_stageChoice) {
      'camera' => 'camera',
      'local' when localScreen != null => 'local',
      'remote' when remoteScreen != null => 'remote',
      _ when localScreen != null => 'local',
      _ when remoteScreen != null => 'remote',
      _ => 'camera',
    };
    final isVideo =
        widget.joinResult.mediaType == 2 ||
        remoteScreen != null ||
        localScreen != null;
    final mainVideo = switch (effectiveStage) {
      'local' => localScreen,
      'remote' => remoteScreen,
      _ => cameraMain,
    };
    final insetVideo =
        effectiveStage == 'camera' && localVideo != null && remoteVideo != null
        ? (_selfOnMain ? remoteVideo : localVideo)
        : null;
    if (_systemPip) {
      return Positioned.fill(
        child: ColoredBox(
          color: Colors.black,
          child: Stack(
            children: [
              Positioned.fill(
                child: mainVideo != null && !_closed
                    ? VideoTrackRenderer(mainVideo, key: ValueKey(mainVideo))
                    : Center(
                        child: Text(
                          '${widget.peerName} · $_status',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ),
              ),
              if (_recordingStatus == 3)
                const Positioned(top: 4, left: 4, child: _RecordingIndicator()),
            ],
          ),
        ),
      );
    }
    if (_minimized) {
      final size = MediaQuery.sizeOf(context);
      final safe = MediaQuery.paddingOf(context);
      final width = isVideo ? 142.0 : 188.0;
      final height = isVideo ? 176.0 : 78.0;
      final minX = safe.left + 12;
      final minY = safe.top + 12;
      final maxX = (size.width - safe.right - width - 12).clamp(
        minX,
        double.infinity,
      );
      final maxY = (size.height - safe.bottom - height - 12).clamp(
        minY,
        double.infinity,
      );
      Offset clamp(Offset point) => Offset(
        point.dx.clamp(minX, maxX).toDouble(),
        point.dy.clamp(minY, maxY).toDouble(),
      );
      final position = clamp(
        _floatingPosition ?? Offset(maxX.toDouble(), minY),
      );
      return Positioned(
        top: position.dy,
        left: position.dx,
        width: width,
        height: height,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (event) {
            setState(
              () => _floatingPosition = clamp(
                (_floatingPosition ?? position) + event.delta,
              ),
            );
          },
          child: Material(
            color: const Color(0xFF20232B),
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            elevation: 8,
            child: InkWell(
              onTap: () => setState(() => _minimized = false),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (mainVideo != null)
                    IgnorePointer(
                      child: VideoTrackRenderer(
                        mainVideo,
                        key: ValueKey(mainVideo),
                      ),
                    )
                  else
                    Center(
                      child: CallAvatar(
                        widget.peerName,
                        url: widget.peerAvatarUrl,
                        size: 35,
                      ),
                    ),
                  if (_recordingStatus == 3)
                    const Positioned(
                      top: 6,
                      right: 28,
                      child: _RecordingIndicator(),
                    ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      color: Colors.black54,
                      child: Text(
                        '${widget.peerName} · $_status',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 6,
                    left: 6,
                    child: CallGlass(
                      radius: 12,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      child: Text(
                        '● $_elapsed',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                        ),
                      ),
                    ),
                  ),
                  const Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: EdgeInsets.all(5),
                      child: Icon(
                        Icons.open_in_full,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final group = widget.joinResult.callMode == 2;
    final selectedShare = effectiveStage == 'camera' ? null : mainVideo;
    final members = [
      if (local != null) _member(local, false),
      for (final participant in remoteParticipants)
        _member(participant, remoteParticipants.length == 1),
    ];
    if (_speakerView && group) {
      members.sort((a, b) {
        if (a.id == _pinnedMember) return -1;
        if (b.id == _pinnedMember) return 1;
        return b.level.compareTo(a.level);
      });
    }
    return Positioned.fill(
      child: Scaffold(
        backgroundColor: const Color(0xFF090B10),
        body: DecoratedBox(
          decoration: callBackground,
          child: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                VideoCallStage(
                  members: members,
                  group: group,
                  speakerView: _speakerView,
                  calling: _connectedAt == null,
                  primary: mainVideo,
                  share: selectedShare,
                  fallback: _buildDialer(),
                  onPin: (id) => setState(() {
                    _pinnedMember = id;
                    _speakerView = true;
                  }),
                ),
                if (_recordingTrigger == 'Automatic' ||
                    (_recordingNoticeVersion != null &&
                        widget.onRecordingConsent != null))
                  Positioned(
                    top: 64,
                    left: 12,
                    right: 12,
                    child: CallGlass(
                      radius: 14,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        children: [
                          Text(
                            _recordingStatus != null
                                ? callRecordingStatusLabel(_recordingStatus)
                                : _recordingFeedback ??
                                      (_recordingTrigger == 'Automatic'
                                          ? '本次通话接通后自动录制'
                                          : '双方同意后可录制本次通话'),
                            style: TextStyle(
                              color: _recordingStatus == 3
                                  ? Colors.redAccent
                                  : Colors.white,
                            ),
                          ),
                          if (_recordingFeedback != null &&
                              _recordingStatus != null)
                            Text(
                              _recordingFeedback!,
                              style: const TextStyle(color: Colors.white),
                            ),
                          if (_recordingTrigger != 'Automatic' &&
                              _recordingDecision == null) ...[
                            TextButton(
                              onPressed: _recordingSending
                                  ? null
                                  : () => _setRecordingConsent(1),
                              child: const Text('同意录制'),
                            ),
                            TextButton(
                              onPressed: _recordingSending
                                  ? null
                                  : () => _setRecordingConsent(2),
                              child: const Text('拒绝'),
                            ),
                          ] else if (_recordingTrigger != 'Automatic' &&
                              _recordingDecision == 1 &&
                              (_recordingStatus ?? 0) < 5)
                            TextButton(
                              onPressed: _recordingSending
                                  ? null
                                  : () => _setRecordingConsent(3),
                              child: const Text('撤回同意'),
                            ),
                        ],
                      ),
                    ),
                  ),
                Positioned(
                  top: 8,
                  left: 11,
                  right: 11,
                  child: Row(
                    children: [
                      CallGlass(
                        radius: 30,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.circle,
                              size: 8,
                              color: Color(0xFF34D399),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _connectedAt != null
                                  ? _elapsed
                                  : (isVideo ? '视频通话' : '语音通话'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      CallGlass(
                        radius: 28,
                        padding: EdgeInsets.zero,
                        child: IconButton(
                          tooltip: '缩小通话窗口',
                          onPressed: () => setState(() => _minimized = true),
                          icon: const Icon(
                            Icons.picture_in_picture_alt,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (localScreen != null ||
                    remoteScreen != null ||
                    _screenSharing)
                  Positioned(
                    top: 54,
                    left: 10,
                    right: 10,
                    child: Center(
                      child: CallGlass(
                        radius: 18,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        child: Wrap(
                          spacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (_screenSharing)
                              const Text(
                                '你正在共享屏幕',
                                style: TextStyle(
                                  color: Color(0xFF34D399),
                                  fontSize: 11,
                                ),
                              ),
                            for (final option in [
                              ('camera', '摄像头'),
                              if (localScreen != null) ('local', '我的共享'),
                              if (remoteScreen != null) ('remote', '对方共享'),
                            ])
                              TextButton(
                                onPressed: () =>
                                    setState(() => _stageChoice = option.$1),
                                child: Text(
                                  option.$2,
                                  style: TextStyle(
                                    color: effectiveStage == option.$1
                                        ? const Color(0xFFA5B4FC)
                                        : Colors.white70,
                                  ),
                                ),
                              ),
                            if (_screenSharing)
                              TextButton(
                                onPressed: () =>
                                    setState(() => _sharePickerOpen = true),
                                child: const Text('切换共享'),
                              ),
                            if (_screenSharing)
                              TextButton(
                                onPressed: _screenSharePending
                                    ? null
                                    : _toggleScreenShare,
                                child: const Text('停止共享'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (!group &&
                    selectedShare == null &&
                    members.isNotEmpty &&
                    _connectedAt != null)
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 76,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final member in members)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: CallMemberBadge(member),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (insetVideo != null && !group)
                  Positioned(
                    right: 14,
                    bottom: 120,
                    width: 105,
                    height: 145,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Semantics(
                        button: true,
                        label: '交换主副画面',
                        child: GestureDetector(
                          onTap: () =>
                              setState(() => _selfOnMain = !_selfOnMain),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              IgnorePointer(
                                child: VideoTrackRenderer(
                                  insetVideo,
                                  key: ValueKey(insetVideo),
                                ),
                              ),
                              const Align(
                                alignment: Alignment.bottomRight,
                                child: Padding(
                                  padding: EdgeInsets.all(7),
                                  child: Icon(
                                    Icons.swap_horiz,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_screenShareNotice != null || _endingLocally)
                  Positioned(
                    bottom: 111,
                    left: 16,
                    right: 16,
                    child: Center(
                      child: CallGlass(
                        child: Text(
                          _screenShareNotice ?? _status,
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  bottom: 12,
                  left: 10,
                  right: 10,
                  child: Center(
                    child: ControlToolbar(
                      muted: _muted,
                      cameraOff: _cameraOff,
                      sharing: _screenSharing,
                      onMic: _endingLocally ? null : _toggleMute,
                      onCamera:
                          widget.joinResult.mediaType == 2 && !_endingLocally
                          ? _toggleCamera
                          : null,
                      onShare: _screenSharePending || _endingLocally
                          ? null
                          : () => setState(() => _sharePickerOpen = true),
                      onHangup: _ending ? null : _hangup,
                      onLayout: group
                          ? () => setState(() {
                              _speakerView = !_speakerView;
                              _pinnedMember = null;
                            })
                          : null,
                      onMembers: group
                          ? () => setState(() => _drawerOpen = !_drawerOpen)
                          : null,
                    ),
                  ),
                ),
                if (_drawerOpen)
                  Positioned(
                    top: 55,
                    right: 10,
                    bottom: 73,
                    width: 260,
                    child: ParticipantsDrawer(
                      members: members,
                      onClose: () => setState(() => _drawerOpen = false),
                      onInvite: widget.onInviteMore == null || _invitingMore
                          ? null
                          : () {
                              setState(() => _drawerOpen = false);
                              unawaited(_inviteMore());
                            },
                    ),
                  ),
                if (_sharePickerOpen)
                  ScreenShareModal(
                    sharing: _screenSharing,
                    onClose: () => setState(() => _sharePickerOpen = false),
                    onConfirm: () {
                      setState(() => _sharePickerOpen = false);
                      unawaited(
                        _toggleScreenShare(changeSource: _screenSharing),
                      );
                    },
                    onStop: () {
                      setState(() => _sharePickerOpen = false);
                      unawaited(_toggleScreenShare());
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
