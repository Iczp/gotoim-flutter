import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/services/scan/unified_scan_dispatcher.dart';
import '../../../core/theme/app_theme_tokens.dart';
import '../../../core/widgets/app_badge.dart';
import '../../../core/widgets/desktop_dialog.dart';
import '../../contact/presentation/add_friend_page.dart';
import '../../group/presentation/create_group_page.dart';
import '../../search/presentation/search_page.dart';
import '../data/models/chat_owner.dart';
import 'chat_object_avatar.dart';

/// Header displaying the current chat identity / owner with actions on the trailing side.
class CurrentOwnerHeader extends ConsumerWidget {
  const CurrentOwnerHeader({
    required this.owner,
    required this.hasMultiple,
    required this.isConnecting,
    required this.onPressed,
    this.otherUnreadCount = 0,
    this.otherImmersedCount = 0,
    super.key,
  });

  final ChatOwner? owner;
  final bool hasMultiple;
  final bool isConnecting;
  final VoidCallback onPressed;

  /// 非当前身份的未读总和：> 0 时显示数字角标。
  final int otherUnreadCount;

  /// 非当前身份的免打扰未读总和：数字为 0 但此值 > 0 时显示小红点。
  final int otherImmersedCount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tokens = context.appTokens;
    final topPadding = MediaQuery.paddingOf(context).top;

    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: tokens.glassBlurSigma,
          sigmaY: tokens.glassBlurSigma,
        ),
        child: Container(
          padding: EdgeInsets.only(top: topPadding),
          decoration: BoxDecoration(
            color: tokens.glassSurfaceColor,
            border: Border(
              bottom: BorderSide(
                color: tokens.glassBorderColor,
                width: tokens.dividerThickness,
              ),
            ),
          ),
          child: SizedBox(
            height: 48,
            child: Material(
              color: Colors.transparent,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.pagePaddingHorizontal,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) => SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: constraints.hasBoundedWidth
                            ? constraints.maxWidth
                            : 0,
                      ),
                      child: Row(
                        // 使用 spaceBetween 将左侧身份区域与右侧操作按钮分散在左右两端
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // 左侧身份切换区域（包裹内容，精准点击）
                          InkWell(
                            onTap: onPressed,
                            borderRadius: BorderRadius.circular(24),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              child: Row(
                                mainAxisSize:
                                    MainAxisSize.min, // 紧凑包裹，只占用子项所需宽度
                                children: [
                                  // 当前身份头像
                                  ChatObjectAvatar(
                                    name: owner?.name ?? '-',
                                    imageUrl: owner?.imageUrl,
                                    radius: 18,
                                    chatObjectId: owner?.id,
                                  ),
                                  const SizedBox(width: 10),

                                  // 限制文本最大宽度，超过自动省略，且不强制撑开宽度
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 160,
                                    ), // 根据设计预留最大宽度
                                    child: Text(
                                      owner?.name ?? 'Goto IM',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),

                                  if (hasMultiple)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 4),
                                      child: _DropdownWithBadge(
                                        otherUnreadCount: otherUnreadCount,
                                        otherImmersedCount: otherImmersedCount,
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),

                          // 右侧操作按钮：搜索与 + 号菜单
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (owner?.objectType == 7)
                                IconButton(
                                  icon: const Icon(Icons.support_agent_rounded),
                                  tooltip: '客服管理',
                                  onPressed: () =>
                                      context.push('/call-center/${owner!.id}'),
                                ),
                              IconButton(
                                icon: const Icon(Icons.search_rounded),
                                tooltip: '搜索',
                                onPressed: () {
                                  final isDesktop =
                                      (!kIsWeb &&
                                          (Platform.isWindows ||
                                              Platform.isMacOS ||
                                              Platform.isLinux)) ||
                                      MediaQuery.sizeOf(context).width >= 720;
                                  if (isDesktop) {
                                    showDesktopModalDialog<void>(
                                      context: context,
                                      title: '搜索',
                                      width: 580,
                                      height: 600,
                                      child: const SearchPage(isDialog: true),
                                    );
                                  } else {
                                    context.push('/search');
                                  }
                                },
                              ),
                              Builder(
                                builder: (buttonContext) {
                                  return IconButton(
                                    icon: const Icon(
                                      Icons.add_circle_outline_rounded,
                                    ),
                                    tooltip: '更多功能',
                                    onPressed: () => _showAddMenu(
                                      buttonContext,
                                      context,
                                      ref,
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showAddMenu(
    BuildContext buttonContext,
    BuildContext pageContext,
    WidgetRef ref,
  ) {
    final renderBox = buttonContext.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return;
    final origin = renderBox.localToGlobal(Offset.zero);
    final targetRect = origin & renderBox.size;

    Navigator.of(pageContext, rootNavigator: true).push(
      _HeaderMenuRoute(
        targetRect: targetRect,
        onSelected: (value) {
          final isDesktop =
              (!kIsWeb &&
                  (Platform.isWindows ||
                      Platform.isMacOS ||
                      Platform.isLinux)) ||
              MediaQuery.sizeOf(pageContext).width >= 720;
          switch (value) {
            case 'scan':
              ref
                  .read(unifiedScanDispatcherProvider)
                  .openAndDispatch(pageContext, ref);
            case 'add_friend':
              if (isDesktop) {
                showDesktopModalDialog<void>(
                  context: pageContext,
                  title: '添加好友',
                  width: 520,
                  height: 600,
                  child: const AddFriendPage(isDialog: true),
                );
              } else {
                pageContext.push('/add-friend');
              }
            case 'create_group':
              if (isDesktop) {
                showDesktopModalDialog<void>(
                  context: pageContext,
                  title: '发起群聊',
                  width: 480,
                  height: 560,
                  child: const CreateGroupPage(isDialog: true),
                );
              } else {
                pageContext.push('/create-group');
              }
          }
        },
      ),
    );
  }
}

/// 下拉箭头 + 其他身份角标的组合 widget。
///
/// - [otherUnreadCount] > 0 → 红色数字角标（上限 99+）
/// - [otherUnreadCount] == 0 && [otherImmersedCount] > 0 → 小红点
/// - 否则仅展示下拉箭头
class _DropdownWithBadge extends StatelessWidget {
  const _DropdownWithBadge({
    required this.otherUnreadCount,
    required this.otherImmersedCount,
    required this.color,
  });

  final int otherUnreadCount;
  final int otherImmersedCount;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final icon = Icon(Icons.keyboard_arrow_down_rounded, color: color);

    final isDotOnly = otherUnreadCount == 0 && otherImmersedCount > 0;
    if (otherUnreadCount <= 0 && !isDotOnly) {
      return icon;
    }

    return AppBadge(
      count: otherUnreadCount,
      dot: isDotOnly,
      size: AppBadgeSize.small,
      offset: const Offset(8, -6),
      child: icon,
    );
  }
}

class _HeaderMenuRoute extends PopupRoute<void> {
  _HeaderMenuRoute({required this.targetRect, required this.onSelected});

  final Rect targetRect;
  final ValueChanged<String> onSelected;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => '关闭菜单';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 140);

  @override
  Widget buildModalBarrier() {
    // 触摸屏幕其他任意位置时立即隐藏菜单，无需等待完整的点击抬起
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => navigator?.pop(),
      child: const SizedBox.expand(),
    );
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final mediaQuery = MediaQuery.of(context);

    // 靠右侧对齐，紧贴 + 号按钮下方
    const menuWidth = 148.0;
    final top = targetRect.bottom + 6;
    final right = (mediaQuery.size.width - targetRect.right).clamp(8.0, 40.0);

    return Stack(
      children: [
        Positioned(
          top: top,
          right: right,
          child: FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
            ),
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.92, end: 1.0).animate(
                CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
              ),
              alignment: Alignment.topRight,
              child: Material(
                elevation: 6,
                shadowColor: Colors.black26,
                color: colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(12),
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  width: menuWidth,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _MenuItem(
                        icon: Icons.qr_code_scanner_rounded,
                        text: '扫一扫',
                        onTap: () {
                          Navigator.of(context).pop();
                          onSelected('scan');
                        },
                      ),
                      Divider(
                        height: 1,
                        color: theme.dividerColor.withValues(alpha: 0.2),
                      ),
                      _MenuItem(
                        icon: Icons.person_add_outlined,
                        text: '添加好友',
                        onTap: () {
                          Navigator.of(context).pop();
                          onSelected('add_friend');
                        },
                      ),
                      Divider(
                        height: 1,
                        color: theme.dividerColor.withValues(alpha: 0.2),
                      ),
                      _MenuItem(
                        icon: Icons.group_add_outlined,
                        text: '创建群聊',
                        onTap: () {
                          Navigator.of(context).pop();
                          onSelected('create_group');
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MenuItem extends StatelessWidget {
  const _MenuItem({
    required this.icon,
    required this.text,
    required this.onTap,
  });

  final IconData icon;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Icon(icon, size: 20, color: theme.colorScheme.onSurface),
            const SizedBox(width: 12),
            Text(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
