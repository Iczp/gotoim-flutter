import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

class CallAvatar extends StatefulWidget {
  const CallAvatar({
    super.key,
    required this.name,
    this.avatarUrl,
    this.size = 72,
    this.isSpeaking = false,
    this.isMuted = false,
    this.showMuteBadge = false,
  });

  final String name;
  final String? avatarUrl;
  final double size;
  final bool isSpeaking;
  final bool isMuted;
  final bool showMuteBadge;

  @override
  State<CallAvatar> createState() => _CallAvatarState();
}

class _CallAvatarState extends State<CallAvatar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rippleController;

  @override
  void initState() {
    super.initState();
    _rippleController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    );
    if (widget.isSpeaking) {
      _rippleController.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant CallAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isSpeaking && !_rippleController.isAnimating) {
      _rippleController.repeat();
    } else if (!widget.isSpeaking && _rippleController.isAnimating) {
      _rippleController.stop();
      _rippleController.reset();
    }
  }

  @override
  void dispose() {
    _rippleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.avatarUrl?.trim() ?? '';
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          if (widget.isSpeaking)
            Positioned.fill(
              child: CustomPaint(
                painter: _SonarRipplePainter(animation: _rippleController),
              ),
            ),
          ClipOval(
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: url.isNotEmpty
                  ? CachedNetworkImage(
                      imageUrl: url,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => Container(
                        color: Colors.white.withValues(alpha: 0.08),
                      ),
                      errorWidget: (_, __, ___) => _FallbackAvatar(),
                    )
                  : _FallbackAvatar(),
            ),
          ),
          if (widget.showMuteBadge && widget.isMuted)
            Positioned(
              right: -2,
              bottom: -2,
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: Colors.redAccent,
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xFF0B0E17), width: 2),
                ),
                child: const Icon(Icons.mic_off, size: 12, color: Colors.white),
              ),
            ),
        ],
      ),
    );
  }
}

class _FallbackAvatar extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF1E2433),
      alignment: Alignment.center,
      child: const Icon(Icons.person, color: Colors.white54),
    );
  }
}

class _SonarRipplePainter extends CustomPainter {
  _SonarRipplePainter({required this.animation}) : super(repaint: animation);

  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseRadius = size.width / 2;
    for (int i = 0; i < 3; i++) {
      final progress = (animation.value + i / 3) % 1.0;
      final radius = baseRadius + progress * (baseRadius * 0.65);
      final opacity = (1.0 - progress) * 0.55;
      final paint = Paint()
        ..color = const Color(0xFF34D399).withValues(alpha: opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6;
      canvas.drawCircle(center, radius, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SonarRipplePainter oldDelegate) => false;
}
