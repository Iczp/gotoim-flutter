import 'package:flutter/material.dart';

class DraggablePipView extends StatefulWidget {
  const DraggablePipView({
    super.key,
    required this.child,
    this.width = 112,
    this.height = 160,
  });

  final Widget child;
  final double width;
  final double height;

  @override
  State<DraggablePipView> createState() => _DraggablePipViewState();
}

class _DraggablePipViewState extends State<DraggablePipView> {
  double _left = 16;
  double _top = 96;
  bool _initialized = false;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (!_initialized) {
      _left = size.width - widget.width - 16;
      _top = 96;
      _initialized = true;
    }

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      left: _left,
      top: _top,
      child: GestureDetector(
        onPanUpdate: (details) {
          setState(() {
            _left = (_left + details.delta.dx)
                .clamp(12.0, size.width - widget.width - 12.0);
            _top = (_top + details.delta.dy)
                .clamp(60.0, size.height - widget.height - 120.0);
          });
        },
        onPanEnd: (_) {
          final snapLeft = _left + widget.width / 2 < size.width / 2;
          final snapTop = _top + widget.height / 2 < size.height / 2;
          setState(() {
            _left = snapLeft ? 16.0 : size.width - widget.width - 16.0;
            _top = snapTop ? 96.0 : size.height - widget.height - 130.0;
          });
        },
        child: Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            color: const Color(0xFF151824),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.5),
                blurRadius: 18,
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: widget.child,
        ),
      ),
    );
  }
}
