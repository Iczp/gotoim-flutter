import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../data/call_api.dart';

class SharedCallRecordingButton extends ConsumerWidget {
  const SharedCallRecordingButton({
    required this.shareId,
    required this.sessionUnitId,
    required this.apiBaseUrl,
    super.key,
  });
  final String shareId;
  final String sessionUnitId;
  final String apiBaseUrl;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton.icon(
    icon: const Icon(Icons.video_library_outlined),
    label: const Text('查看分享的通话录制'),
    onPressed: () => showDialog<void>(
      context: context,
      builder: (_) => _SharedPlayer(
        shareId: shareId,
        sessionUnitId: sessionUnitId,
        apiBaseUrl: apiBaseUrl,
      ),
    ),
  );
}

class _SharedPlayer extends ConsumerStatefulWidget {
  const _SharedPlayer({
    required this.shareId,
    required this.sessionUnitId,
    required this.apiBaseUrl,
  });
  final String shareId;
  final String sessionUnitId;
  final String apiBaseUrl;
  @override
  ConsumerState<_SharedPlayer> createState() => _SharedPlayerState();
}

class _SharedPlayerState extends ConsumerState<_SharedPlayer> {
  VideoPlayerController? _controller;
  bool _failed = false;
  bool _audioOnly = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load([Duration position = Duration.zero]) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    VideoPlayerController? next;
    try {
      final (access, token) = await ref
          .read(callApiProvider)
          .sharedRecordingAccess(widget.shareId, widget.sessionUnitId);
      final uri = Uri.parse(widget.apiBaseUrl)
          .resolve('/api/chat/call/recording-share/${widget.shareId}/content')
          .replace(queryParameters: {'sessionUnitId': widget.sessionUnitId});
      next = VideoPlayerController.networkUrl(
        uri,
        httpHeaders: {'Authorization': 'Bearer $token'},
      );
      await next.initialize();
      if (position > Duration.zero) {
        await next.seekTo(
          position > next.value.duration ? next.value.duration : position,
        );
      }
      if (!mounted) {
        await next.dispose();
        return;
      }
      final previous = _controller;
      setState(() {
        _controller = next;
        _audioOnly = access['mode'] == 2;
        _failed = false;
      });
      await previous?.dispose();
      await next.play();
    } catch (_) {
      await next?.dispose();
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('通话录制'),
    content: SizedBox(
      width: 560,
      child: _controller == null
          ? (_failed
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('录制不可用，授权可能已撤销或过期'),
                      TextButton(
                        onPressed: _loading ? null : _load,
                        child: const Text('重新验证授权'),
                      ),
                    ],
                  )
                : const LinearProgressIndicator())
          : ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: _controller!,
              builder: (context, value, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!_audioOnly)
                    AspectRatio(
                      aspectRatio: value.aspectRatio,
                      child: VideoPlayer(_controller!),
                    ),
                  if (value.hasError) const Text('播放中断，授权可能已撤销或过期'),
                  if (value.hasError)
                    TextButton(
                      onPressed: _loading ? null : () => _load(value.position),
                      child: const Text('重新验证授权'),
                    ),
                  if (_loading) const LinearProgressIndicator(),
                  VideoProgressIndicator(_controller!, allowScrubbing: true),
                  IconButton(
                    onPressed: () => value.isPlaying
                        ? _controller!.pause()
                        : _controller!.play(),
                    icon: Icon(
                      value.isPlaying ? Icons.pause : Icons.play_arrow,
                    ),
                  ),
                ],
              ),
            ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('关闭'),
      ),
    ],
  );
}
