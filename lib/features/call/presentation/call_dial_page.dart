import 'package:flutter/material.dart';

import '../data/call_models.dart';
import 'call_prototype_widgets.dart';

class CallDialPage extends StatefulWidget {
  const CallDialPage({
    required this.peerName,
    required this.mediaType,
    required this.invite,
    required this.onJoined,
    required this.onCancelAfterJoined,
    required this.onError,
    this.peerAvatarUrl,
    super.key,
  });

  final String peerName;
  final String? peerAvatarUrl;
  final int mediaType;
  final Future<CallJoinResultDto> Function() invite;
  final Future<void> Function(CallJoinResultDto result) onJoined;
  final Future<void> Function(CallJoinResultDto result) onCancelAfterJoined;
  final void Function(Object error) onError;

  @override
  State<CallDialPage> createState() => _CallDialPageState();
}

class _CallDialPageState extends State<CallDialPage> {
  bool _cancelled = false;
  String _status = '正在呼叫…';
  CallJoinResultDto? _result;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final result = await widget.invite();
      _result = result;
      if (!mounted) return;
      if (_cancelled) {
        setState(() => _status = '正在取消…');
        await widget.onCancelAfterJoined(result);
        if (mounted) Navigator.of(context).pop();
        return;
      }
      await widget.onJoined(result);
    } catch (error) {
      if (!mounted) return;
      widget.onError(error);
      Navigator.of(context).pop();
    }
  }

  void _cancel() {
    if (_cancelled) return;
    setState(() {
      _cancelled = true;
      _status = _result == null ? '正在取消…' : '正在挂断…';
    });
    final result = _result;
    if (result != null) {
      widget.onCancelAfterJoined(result).then((_) {
        if (mounted) Navigator.of(context).pop();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF090B10),
      body: DecoratedBox(
        decoration: callBackground,
        child: SafeArea(
          child: SizedBox.expand(
            child: Column(
              children: [
                const Spacer(),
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
                Text(
                  '${widget.mediaType == 2 ? '视频通话' : '语音通话'} · $_status',
                  style: const TextStyle(color: Colors.white70),
                ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.only(bottom: 26),
                  child: CallGlass(
                    radius: 40,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFF43F5E),
                      ),
                      onPressed: _cancelled ? null : _cancel,
                      icon: const Icon(Icons.call_end),
                      label: const Text('取消呼叫'),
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
}
