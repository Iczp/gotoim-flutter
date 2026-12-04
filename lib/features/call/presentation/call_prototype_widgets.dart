import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:livekit_client/livekit_client.dart';

const callBackground = BoxDecoration(
  color: Color(0xFF090B10),
  gradient: RadialGradient(
    center: Alignment(-0.7, -0.85),
    radius: 1.05,
    colors: [Color(0xFF29264F), Color(0xFF151725), Color(0xFF090B10)],
  ),
);

class CallGlass extends StatelessWidget {
  const CallGlass({
    required this.child,
    this.radius = 18,
    this.padding = const EdgeInsets.all(10),
    super.key,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: border,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xC012141A),
            borderRadius: border,
            border: Border.all(color: Colors.white12),
          ),
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

class CallAvatar extends StatelessWidget {
  const CallAvatar(this.name, {this.url, this.size = 64, super.key});

  final String name;
  final String? url;
  final double size;

  @override
  Widget build(BuildContext context) => ClipOval(
    child: Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF6366F1), Color(0xFFA855F7), Color(0xFFBE185D)],
        ),
      ),
      child: url?.isNotEmpty == true
          ? CachedNetworkImage(
              imageUrl: url!,
              width: size,
              height: size,
              fit: BoxFit.cover,
              placeholder: (_, _) => _initial(),
              errorWidget: (_, _, _) => _initial(),
            )
          : _initial(),
    ),
  );

  Widget _initial() => Center(
    child: Text(
      name.characters.firstOrNull ?? '通',
      style: TextStyle(
        color: Colors.white,
        fontSize: size * .36,
        fontWeight: FontWeight.w700,
        decoration: TextDecoration.none,
      ),
    ),
  );
}

class CallMemberTile {
  const CallMemberTile({
    required this.id,
    required this.name,
    required this.mic,
    required this.camera,
    required this.level,
    this.video,
  });
  final String id;
  final String name;
  final bool mic;
  final bool camera;
  final double level;
  final VideoTrack? video;
}

class CallMemberBadge extends StatelessWidget {
  const CallMemberBadge(this.member, {super.key});
  final CallMemberTile member;

  @override
  Widget build(BuildContext context) {
    final level = (member.level * 4).clamp(0.0, 1.0);
    return CallGlass(
      radius: 9,
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              member.name,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ),
          const SizedBox(width: 5),
          Semantics(
            label: member.mic ? '麦克风开启' : '麦克风关闭',
            child: Icon(
              member.mic ? Icons.mic : Icons.mic_off,
              size: 13,
              color: member.mic ? Colors.white : Colors.redAccent,
            ),
          ),
          const SizedBox(width: 4),
          Semantics(
            label: member.camera ? '摄像头开启' : '摄像头关闭',
            child: Icon(
              member.camera ? Icons.videocam : Icons.videocam_off,
              size: 13,
              color: member.camera ? Colors.white : Colors.redAccent,
            ),
          ),
          const SizedBox(width: 4),
          Semantics(
            label: level > 0 ? '正在说话' : '未说话',
            child: SizedBox(
              height: 17,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final weight in [4.0, 7.0, 11.0, 14.0, 10.0, 7.0, 4.0])
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      width: 2,
                      height: 3 + weight * level,
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      decoration: BoxDecoration(
                        color: level > 0
                            ? const Color(0xFF34D399)
                            : Colors.white38,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class VideoCallStage extends StatelessWidget {
  const VideoCallStage({
    required this.members,
    required this.group,
    required this.speakerView,
    required this.calling,
    required this.primary,
    required this.share,
    required this.onPin,
    required this.fallback,
    super.key,
  });
  final List<CallMemberTile> members;
  final bool group;
  final bool speakerView;
  final bool calling;
  final VideoTrack? primary;
  final VideoTrack? share;
  final ValueChanged<String> onPin;
  final Widget fallback;

  Widget _tile(
    CallMemberTile member, {
    bool desktopStrip = false,
  }) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () => onPin(member.id),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF171928),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: member.level > 0 ? const Color(0xFF34D399) : Colors.white12,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (member.video case final track?)
              VideoTrackRenderer(track, key: ValueKey(track))
            else
              Center(
                child: CallAvatar(member.name, size: desktopStrip ? 32 : 54),
              ),
            Positioned(
              left: 5,
              right: 5,
              bottom: 5,
              child: Align(
                alignment: Alignment.bottomLeft,
                child: CallMemberBadge(member),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (calling && share == null) return fallback;
    if (share case final track?) {
      return LayoutBuilder(
        builder: (context, limits) {
          final wide = limits.maxWidth >= 690;
          final strip = SizedBox(
            width: wide ? 152 : null,
            height: wide ? null : 90,
            child: ListView.separated(
              scrollDirection: wide ? Axis.vertical : Axis.horizontal,
              itemCount: members.length,
              separatorBuilder: (_, _) =>
                  SizedBox(width: wide ? 0 : 8, height: wide ? 8 : 0),
              itemBuilder: (_, index) => SizedBox(
                width: 146,
                height: 85,
                child: _tile(members[index], desktopStrip: true),
              ),
            ),
          );
          final canvas = Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: ColoredBox(
                color: const Color(0xFF05070B),
                child: VideoTrackRenderer(
                  track,
                  key: ValueKey(track),
                  fit: VideoViewFit.contain,
                ),
              ),
            ),
          );
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 58, 12, 144),
            child: wide
                ? Row(children: [canvas, const SizedBox(width: 8), strip])
                : Column(children: [strip, const SizedBox(height: 8), canvas]),
          );
        },
      );
    }
    if (!group || members.isEmpty) {
      return primary == null
          ? fallback
          : VideoTrackRenderer(primary!, key: ValueKey(primary));
    }
    if (speakerView) {
      final speaker = members.first;
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 60, 12, 138),
        child: Column(
          children: [
            Expanded(child: _tile(speaker)),
            if (members.length > 1) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 90,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: members.length - 1,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, index) =>
                      SizedBox(width: 138, child: _tile(members[index + 1])),
                ),
              ),
            ],
          ],
        ),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 60, 12, 138),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: MediaQuery.sizeOf(context).width >= 690 ? 3 : 2,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 1.22,
      ),
      itemCount: members.length,
      itemBuilder: (_, index) => _tile(members[index]),
    );
  }
}

class ControlToolbar extends StatelessWidget {
  const ControlToolbar({
    required this.muted,
    required this.cameraOff,
    required this.sharing,
    required this.onMic,
    required this.onCamera,
    required this.onShare,
    required this.onHangup,
    this.onLayout,
    this.onMembers,
    super.key,
  });
  final bool muted, cameraOff, sharing;
  final VoidCallback? onMic, onCamera, onShare, onHangup, onLayout, onMembers;

  Widget _button(
    String label,
    IconData icon,
    VoidCallback? action, {
    Color? color,
  }) => IconButton(
    tooltip: label,
    onPressed: action,
    icon: Icon(icon, color: Colors.white),
    style: IconButton.styleFrom(
      backgroundColor: color ?? Colors.white12,
      minimumSize: const Size(40, 40),
      padding: const EdgeInsets.all(8),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );

  @override
  Widget build(BuildContext context) => CallGlass(
    radius: 40,
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
    child: Wrap(
      spacing: 5,
      runSpacing: 6,
      alignment: WrapAlignment.center,
      children: [
        _button(
          muted ? '取消静音' : '静音',
          muted ? Icons.mic_off : Icons.mic,
          onMic,
          color: muted ? const Color(0xFF80263F) : null,
        ),
        if (onCamera != null)
          _button(
            cameraOff ? '打开摄像头' : '关闭摄像头',
            cameraOff ? Icons.videocam_off : Icons.videocam,
            onCamera,
          ),
        _button(
          sharing ? '屏幕共享选项' : '共享屏幕',
          Icons.screen_share,
          onShare,
          color: sharing ? const Color(0xFF10A878) : null,
        ),
        if (onLayout != null)
          _button('切换宫格或演讲者视图', Icons.grid_view_rounded, onLayout),
        if (onMembers != null)
          _button('通话成员', Icons.groups_outlined, onMembers),
        _button('挂断', Icons.call_end, onHangup, color: const Color(0xFFF43F5E)),
      ],
    ),
  );
}

class ParticipantsDrawer extends StatelessWidget {
  const ParticipantsDrawer({
    required this.members,
    required this.onClose,
    this.onInvite,
    super.key,
  });
  final List<CallMemberTile> members;
  final VoidCallback onClose;
  final VoidCallback? onInvite;

  @override
  Widget build(BuildContext context) => CallGlass(
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '通话成员（${members.length}）',
                style: const TextStyle(color: Colors.white),
              ),
            ),
            IconButton(
              onPressed: onClose,
              tooltip: '关闭成员列表',
              icon: const Icon(Icons.close, color: Colors.white),
            ),
          ],
        ),
        Expanded(
          child: ListView.separated(
            itemCount: members.length,
            separatorBuilder: (_, _) => const SizedBox(height: 7),
            itemBuilder: (_, index) => Row(
              children: [
                CallAvatar(members[index].name, size: 30),
                const SizedBox(width: 6),
                Flexible(child: CallMemberBadge(members[index])),
              ],
            ),
          ),
        ),
        if (onInvite != null)
          FilledButton.icon(
            onPressed: onInvite,
            icon: const Icon(Icons.person_add_alt),
            label: const Text('邀请群成员'),
          ),
      ],
    ),
  );
}

class ScreenShareModal extends StatelessWidget {
  const ScreenShareModal({
    required this.sharing,
    required this.onClose,
    required this.onConfirm,
    required this.onStop,
    super.key,
  });
  final bool sharing;
  final VoidCallback onClose, onConfirm, onStop;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      GestureDetector(
        onTap: onClose,
        child: const ColoredBox(color: Color(0xB8040610)),
      ),
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 390),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: CallGlass(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.screen_share, color: Color(0xFFA5B4FC)),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          '选择要共享的内容',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: onClose,
                        tooltip: '关闭',
                        icon: const Icon(Icons.close, color: Colors.white),
                      ),
                    ],
                  ),
                  const Padding(
                    padding: EdgeInsets.all(9),
                    child: Text(
                      '继续后在系统窗口中选择屏幕或应用窗口。',
                      style: TextStyle(color: Colors.white70),
                    ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      TextButton(onPressed: onClose, child: const Text('取消')),
                      if (sharing)
                        TextButton(
                          onPressed: onStop,
                          child: const Text('停止共享'),
                        ),
                      FilledButton(
                        onPressed: onConfirm,
                        child: Text(sharing ? '切换共享' : '开始共享'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

class IncomingCallToast extends StatelessWidget {
  const IncomingCallToast({
    required this.name,
    required this.subtitle,
    required this.video,
    required this.onReject,
    required this.onAnswer,
    this.avatarUrl,
    this.onAudioOnly,
    super.key,
  });
  final String name, subtitle;
  final String? avatarUrl;
  final bool video;
  final VoidCallback? onReject, onAnswer, onAudioOnly;

  @override
  Widget build(BuildContext context) => DefaultTextStyle(
    style: const TextStyle(
      color: Colors.white,
      fontSize: 14,
      fontWeight: FontWeight.normal,
      decoration: TextDecoration.none,
    ),
    child: Material(
      type: MaterialType.transparency,
      child: CallGlass(
        child: Row(
          children: [
            CallAvatar(name, url: avatarUrl, size: 42),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.none,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    decoration: TextDecoration.none,
                  ),
                ),
              ],
            ),
          ),
        TextButton(
          onPressed: onReject,
          style: TextButton.styleFrom(foregroundColor: const Color(0xFFFDA4AF)),
          child: const Text('拒接'),
        ),
        if (video && MediaQuery.sizeOf(context).width >= 500)
          TextButton(
            onPressed: onAudioOnly,
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            child: const Text('仅语音'),
          ),
        FilledButton(
          onPressed: onAnswer,
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF059669),
          ),
          child: const Text('接听'),
        ),
      ],
    ),
    ),
    ),
  );
}
