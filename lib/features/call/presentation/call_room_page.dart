import 'dart:async';

import 'package:flutter/material.dart' hide ConnectionState;
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../core/network/api_exception.dart';
import '../data/call_models.dart';

class CallRoomPage extends StatefulWidget {
  const CallRoomPage({
    super.key,
    required this.joinResult,
    required this.onHangup,
    required this.heartbeat,
    required this.refreshCredentials,
    required this.ended,
  });

  final CallJoinResultDto joinResult;
  final Future<void> Function() onHangup;
  final Future<CallHeartbeatResultDto> Function() heartbeat;
  final Future<CallJoinResultDto> Function() refreshCredentials;
  final Stream<Object?> ended;

  @override
  State<CallRoomPage> createState() => _CallRoomPageState();
}

class _CallRoomPageState extends State<CallRoomPage> {
  Room? _room;
  bool _muted = false;
  bool _cameraOff = false;
  bool _screenSharing = false;
  bool _ending = false;
  bool _connecting = false;
  bool _syncing = false;
  late int _roomEpoch;
  Timer? _heartbeat;
  StreamSubscription<Object?>? _ended;
  String _status = '正在连接...';

  @override
  void initState() {
    super.initState();
    _roomEpoch = widget.joinResult.roomEpoch;
    _ended = widget.ended.listen((_) => _closeEnded());
    _heartbeat = Timer.periodic(
      const Duration(seconds: 4),
      (_) => unawaited(_reconcile()),
    );
    unawaited(_connect(widget.joinResult));
  }

  Future<void> _reconcile() async {
    if (!mounted || _ending || _syncing || _connecting) return;
    _syncing = true;
    try {
      final state = await widget.heartbeat();
      if (!mounted || _ending) return;
      if (state.state == 4) {
        _closeEnded();
      } else if (state.roomEpoch > _roomEpoch ||
          _room?.connectionState == ConnectionState.disconnected ||
          _room == null) {
        setState(() => _status = '正在重连');
        final credentials = await widget.refreshCredentials();
        if (mounted && !_ending) await _connect(credentials);
      }
    } catch (_) {
      // Transient network errors are retried on the next heartbeat.
    } finally {
      _syncing = false;
    }
  }

  void _closeEnded() {
    if (!mounted || _ending) return;
    _ending = true;
    Navigator.of(context).pop();
  }

  Future<void> _connect(CallJoinResultDto credentials) async {
    _connecting = true;
    await [
      Permission.microphone,
      if (credentials.mediaType == 2) Permission.camera,
    ].request();
    final previous = _room;
    _room = null;
    previous?.removeListener(_onRoomChanged);
    await previous?.dispose();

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
            iceTransportPolicy:
                policy == 'relay'
                    ? RTCIceTransportPolicy.relay
                    : RTCIceTransportPolicy.all,
          ),
        ),
        fastConnectOptions: FastConnectOptions(
          microphone: const TrackOption(enabled: true),
          camera: TrackOption(enabled: credentials.mediaType == 2),
        ),
      );

      if (!mounted) {
        await room.dispose();
        return;
      }
      setState(() {
        _room = room;
        _roomEpoch = credentials.roomEpoch;
      });
      _onRoomChanged();
      debugPrint('[RTC] media connected callId=${credentials.callId} epoch=${credentials.roomEpoch}');
    } catch (_) {
      await room.dispose();
      if (mounted) setState(() => _status = '媒体连接失败，正在重试');
    } finally {
      _connecting = false;
    }
  }

  void _onRoomChanged() {
    if (mounted && _room != null) {
      setState(() {
        _status = switch (_room!.connectionState) {
          ConnectionState.reconnecting => '正在重连',
          ConnectionState.disconnected => '媒体连接已断开',
          _ => _room!.remoteParticipants.isEmpty ? '等待对方入房' : '通话中',
        };
      });
    }
  }

  Future<void> _toggleMute() async {
    final room = _room;
    if (room == null) return;
    _muted = !_muted;
    await room.localParticipant?.setMicrophoneEnabled(!_muted);
    setState(() {});
  }

  Future<void> _toggleCamera() async {
    final room = _room;
    if (room == null) return;
    _cameraOff = !_cameraOff;
    await room.localParticipant?.setCameraEnabled(!_cameraOff);
    setState(() {});
  }

  Future<void> _toggleScreenShare() async {
    final room = _room;
    if (room == null) return;
    _screenSharing = !_screenSharing;
    await room.localParticipant?.setScreenShareEnabled(_screenSharing);
    setState(() {});
  }

  Future<void> _hangup() async {
    if (_ending) return;
    setState(() => _ending = true);
    try {
      await widget.onHangup();
      debugPrint('[RTC] server confirmed end callId=${widget.joinResult.callId}');
    } catch (error) {
      final failure = error is ApiException ? error : null;
      debugPrint('[RTC] hangup request failed callId=${widget.joinResult.callId} '
          'status=${failure?.statusCode} code=${failure?.code}');
      if (!mounted) return;
      setState(() => _ending = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('挂断失败，请重试')));
      return;
    }
    try {
      await _room?.disconnect();
    } catch (_) {
      debugPrint('[RTC] local disconnect failed after server confirmed end '
          'callId=${widget.joinResult.callId}');
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _heartbeat?.cancel();
    unawaited(_ended?.cancel());
    _room?.removeListener(_onRoomChanged);
    _room?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remoteParticipants = _room?.remoteParticipants.values.toList() ?? [];
    VideoTrack? remoteVideo;
    for (final p in remoteParticipants) {
      for (final pub in p.videoTrackPublications) {
        if (pub.subscribed && pub.track is VideoTrack) {
          remoteVideo = pub.track as VideoTrack;
          break;
        }
      }
      if (remoteVideo != null) break;
    }

    VideoTrack? localVideo;
    for (final pub
        in _room?.localParticipant?.videoTrackPublications ??
            const <LocalTrackPublication<LocalVideoTrack>>[]) {
      if (pub.track is VideoTrack) {
        localVideo = pub.track as VideoTrack;
        break;
      }
    }

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black87,
        foregroundColor: Colors.white,
        title: Text(_status, style: const TextStyle(fontSize: 15)),
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child:
                remoteVideo != null
                    ? VideoTrackRenderer(remoteVideo)
                    : const Center(
                      child: Text(
                        '等待对方画面...',
                        style: TextStyle(color: Colors.white70),
                      ),
                    ),
          ),
          if (localVideo != null)
            Positioned(
              right: 16,
              bottom: 100,
              width: 110,
              height: 160,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: VideoTrackRenderer(localVideo),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 24,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                IconButton(
                  onPressed: _toggleMute,
                  icon: Icon(
                    _muted ? Icons.mic_off : Icons.mic,
                    color: Colors.white,
                  ),
                ),
                IconButton(
                  onPressed: _toggleCamera,
                  icon: Icon(
                    _cameraOff ? Icons.videocam_off : Icons.videocam,
                    color: Colors.white,
                  ),
                ),
                IconButton(
                  onPressed: _toggleScreenShare,
                  icon: Icon(
                    _screenSharing
                        ? Icons.stop_screen_share
                        : Icons.screen_share,
                    color: Colors.white,
                  ),
                ),
                FloatingActionButton(
                  backgroundColor: Colors.red,
                  onPressed: _ending ? null : _hangup,
                  child: const Icon(Icons.call_end, color: Colors.white),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
