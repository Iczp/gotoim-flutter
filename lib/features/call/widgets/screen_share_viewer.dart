import 'package:flutter/material.dart';

class ScreenShareViewer extends StatelessWidget {
  const ScreenShareViewer({
    super.key,
    required this.sharerName,
    required this.onStop,
  });

  final String sharerName;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        InteractiveViewer(
          minScale: 0.8,
          maxScale: 4.0,
          child: Container(
            width: double.infinity,
            height: double.infinity,
            color: const Color(0xFF0A0D14),
            alignment: Alignment.center,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.screen_share, size: 56, color: Color(0xFF34D399)),
                const SizedBox(height: 12),
                Text(
                  '$sharerName 正在共享屏幕 (支持双指缩放)',
                  style: const TextStyle(color: Colors.white70, fontSize: 14),
                ),
              ],
            ),
          ),
        ),
        SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Container(
              margin: const EdgeInsets.only(top: 52),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF10B981).withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFF34D399).withValues(alpha: 0.5)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '屏幕共享中',
                    style: TextStyle(color: Colors.white, fontSize: 12),
                  ),
                  const SizedBox(width: 10),
                  GestureDetector(
                    onTap: onStop,
                    child: const Text(
                      '退出观看',
                      style: TextStyle(color: Colors.redAccent, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
