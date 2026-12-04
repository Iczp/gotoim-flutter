import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../data/call_api.dart';
import '../data/call_models.dart';

class CallRecordingHistoryButton extends ConsumerWidget {
  const CallRecordingHistoryButton({
    required this.callId,
    required this.sessionUnitId,
    super.key,
  });

  final String callId;
  final String sessionUnitId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton.icon(
    icon: const Icon(Icons.video_library_outlined, size: 16),
    label: const Text('通话录制'),
    onPressed: () {
      final api = ref.read(callApiProvider);
      final recordings = api.recordings(callId, sessionUnitId);
      unawaited(
        showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('通话录制'),
            content: SizedBox(
              width: 360,
              child: FutureBuilder(
                future: recordings,
                builder: (context, snapshot) {
                  if (snapshot.hasError) return const Text('无法读取录制状态');
                  if (!snapshot.hasData) return const LinearProgressIndicator();
                  final items = snapshot.data!;
                  if (items.isEmpty) {
                    return const Text('暂无可供你查看的录制。自动录制由管理员管理，授权后可通过分享消息查看。');
                  }
                  return ListView(
                    shrinkWrap: true,
                    children: [
                      for (final item in items)
                        ListTile(
                          title: Text(item['mode'] == 2 ? '通话录音' : '通话录像'),
                          subtitle: Text(
                            callRecordingStatusLabel(
                              (item['status'] as num?)?.toInt(),
                            ),
                          ),
                          trailing: item['status'] == 5
                              ? const Icon(Icons.play_arrow)
                              : null,
                          onTap: item['status'] != 5
                              ? null
                              : () => showDialog<void>(
                                  context: context,
                                  builder: (_) => _RecordingPlayer(
                                    audioOnly: item['mode'] == 2,
                                    authorize: () => api.recordingPlayback(
                                      item['id'].toString(),
                                      sessionUnitId,
                                    ),
                                  ),
                                ),
                        ),
                    ],
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('关闭'),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _RecordingPlayer extends StatefulWidget {
  const _RecordingPlayer({required this.authorize, required this.audioOnly});

  final Future<Map<String, dynamic>> Function() authorize;
  final bool audioOnly;

  @override
  State<_RecordingPlayer> createState() => _RecordingPlayerState();
}

class _RecordingPlayerState extends State<_RecordingPlayer> {
  VideoPlayerController? _player;
  DateTime? _expires;
  bool _loading = false;
  bool _failed = false;
  Timer? _renewal;

  @override
  void initState() {
    super.initState();
    unawaited(_load(Duration.zero, play: true));
    _renewal = Timer.periodic(const Duration(seconds: 10), (_) {
      final value = _player?.value;
      if (value?.isPlaying == true && _needsRenewal) {
        unawaited(_load(value!.position, play: true));
      }
    });
  }

  bool get _needsRenewal =>
      _expires == null ||
      _expires!.difference(DateTime.now()) < const Duration(seconds: 15);

  Future<void> _load(Duration position, {required bool play}) async {
    if (!mounted || _loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    VideoPlayerController? candidate;
    try {
      final signed = await widget.authorize();
      final uri = Uri.parse(signed['url'] as String);
      if (!uri.hasAuthority ||
          (uri.scheme != 'https' && uri.scheme != 'http')) {
        throw const FormatException('Unsupported playback URL');
      }
      final expires = DateTime.parse(signed['expiresAtUtc'] as String);
      final next = VideoPlayerController.networkUrl(uri);
      candidate = next;
      await next.initialize();
      await next.seekTo(
        position > next.value.duration ? next.value.duration : position,
      );
      if (!mounted) return;
      final old = _player;
      await old?.pause();
      if (!mounted) return;
      setState(() {
        _player = next;
        _expires = expires;
      });
      candidate = null;
      await old?.dispose();
      if (play && mounted) await next.play();
    } catch (_) {
      if (mounted) {
        await _player?.pause();
        if (mounted) setState(() => _failed = true);
      }
    } finally {
      await candidate?.dispose();
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _renewal?.cancel();
    unawaited(_player?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    return AlertDialog(
      title: Text(widget.audioOnly ? '通话录音' : '通话录像'),
      content: SizedBox(
        width: 560,
        child: player == null
            ? (_failed
                  ? const Text('录制暂时无法播放')
                  : const LinearProgressIndicator())
            : ValueListenableBuilder<VideoPlayerValue>(
                valueListenable: player,
                builder: (context, value, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!widget.audioOnly)
                      AspectRatio(
                        aspectRatio: value.aspectRatio,
                        child: VideoPlayer(player),
                      ),
                    if (_failed || value.hasError) const Text('播放中断，可重新获取播放授权'),
                    Slider(
                      value: value.position.inMilliseconds
                          .clamp(0, value.duration.inMilliseconds)
                          .toDouble(),
                      max: value.duration.inMilliseconds
                          .clamp(1, double.infinity)
                          .toDouble(),
                      onChanged: _loading
                          ? null
                          : (milliseconds) {
                              final position = Duration(
                                milliseconds: milliseconds.round(),
                              );
                              if (_needsRenewal || value.hasError) {
                                unawaited(
                                  _load(position, play: value.isPlaying),
                                );
                              } else {
                                unawaited(player.seekTo(position));
                              }
                            },
                    ),
                    IconButton(
                      tooltip: value.isPlaying ? '暂停' : '播放',
                      icon: Icon(
                        value.isPlaying ? Icons.pause : Icons.play_arrow,
                      ),
                      onPressed: _loading
                          ? null
                          : () {
                              if (value.isPlaying) {
                                unawaited(player.pause());
                              } else if (_needsRenewal || value.hasError) {
                                unawaited(_load(value.position, play: true));
                              } else {
                                unawaited(player.play());
                              }
                            },
                    ),
                  ],
                ),
              ),
      ),
      actions: [
        if (!_loading && (_failed || player?.value.hasError == true))
          TextButton(
            onPressed: () =>
                _load(player?.value.position ?? Duration.zero, play: true),
            child: const Text('重新获取授权'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
