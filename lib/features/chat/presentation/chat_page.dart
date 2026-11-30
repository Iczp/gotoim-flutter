import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../session/application/active_chat_registry.dart';
import 'package:go_router/go_router.dart';

import '../../contact/data/models/session_request_models.dart';
import '../../contact/presentation/session_request_detail_sheet.dart';

import '../../../core/floating_window/floating_window.dart';
import '../../../core/security/url_security_service.dart';
import '../../../core/security/widgets/report_dialog.dart';

import '../../../core/services/window_service.dart';
import '../../../core/services/file/file_picker_service.dart';
import '../../../core/services/media/media_service.dart';

import '../../../core/services/media/audio_playback_service.dart';
import '../../../core/services/clipboard_service.dart';
import '../../../core/config/app_environment.dart';
import '../../../core/media/media_preview.dart';
import '../../../core/media/image_provider_factory.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/realtime/signalr_gateway.dart';
import '../../../core/theme/app_theme_tokens.dart';
import '../../../core/theme/chat_appearance_controller.dart';
import '../../../core/utils/api_url_resolver.dart';
import '../../../core/utils/message_text_formatter.dart';
import '../../announcement/application/announcement_providers.dart';
import '../../announcement/presentation/widgets/announcement_detail_dialog.dart';
import '../../../core/widgets/half_page_sheet.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/desktop_dialog.dart';
import '../../../core/widgets/floating_popover.dart';
import '../../../core/widgets/measure_size.dart';
import '../../../core/widgets/target_picker/target_picker.dart';
import '../application/chat_controller.dart';
import '../application/ai_stream_change_bus.dart';
import '../data/models/chat_message.dart';
import '../../chat_settings/data/models/chat_member.dart';
import '../../chat_settings/application/chat_settings_controller.dart';
import '../../chat_settings/presentation/member_profile_sheet.dart';
import '../../user/data/models/profile_subject.dart';
import '../../chat_settings/presentation/chat_settings_page.dart';
import '../../announcement/presentation/widgets/pinned_announcement_banner.dart';
import '../../session/application/session_list_controller.dart';
import '../../session/data/session_change_bus.dart';
import '../../session/presentation/chat_object_avatar.dart';
import '../../auth/application/auth_controller.dart';
import '../../call_center/application/call_center_controller.dart';
import 'message_content/chat_message_content_renderer.dart';
import 'message_content/chat_message_presentation.dart';
import 'message_menu/chat_avatar_menu.dart';
import 'message_menu/chat_message_menu.dart';
import 'widgets/chat_composer.dart';
import 'widgets/template_message_composer.dart';
import 'widgets/chat_appearance_sheet.dart';
import 'widgets/chat_input_area.dart';
import 'widgets/chat_message_list.dart';
import 'widgets/chat_message_row.dart';
import 'widgets/chat_selection_bar.dart';
import 'widgets/chat_sync_status_pill.dart';
import 'widgets/chat_text_selection_sheet.dart';
import '../../call/data/call_api.dart';
import '../../call/data/call_models.dart';
import '../../call/presentation/call_room_page.dart';
import 'widgets/chat_title_bar.dart';
import 'widgets/chat_transfer_sheet.dart';
import 'widgets/half_screen_chat_sheet.dart';
import 'ai_run_timeline_page.dart';

/// 聊天会话主页面（ChatPage）
///
/// 核心职责：
/// 1. 负责聊天页面的生命周期编排与耗时跟踪监控（`_pageStopwatch`）；
/// 2. 调度 [ChatController] 进行本地离线消息并行读取与远端增量同步；
/// 3. 连接并编排各个解耦的展示子组件：
///    - [ChatTitleBar]：顶部导航与客服转接入口；
///    - [ChatMessageList]：自适应反向消息滚动列表；
///    - [ChatMessageRow]：单条消息气泡行（头像/内容/状态/引用/多选）；
///    - [ChatInputArea] 与 [ChatComposer]：底部输入框、语音录制、附件功能区；
///    - [ChatSelectionBar]：多选批量删除/合并转发控制条；
/// 4. 路由与弹窗交互代理（群设置、消息菜单、转发目标选择、客服转接弹窗）。
/// 将原始错误文本转换为用户可读的友好说明
String formatDeliveryErrorMessage(String? rawError) {
  if (rawError == null || rawError.isEmpty) {
    return '网络连接失败，请检查网络设置或稍后重试';
  }
  if (rawError.contains('SocketException') ||
      rawError.contains('Connection refused') ||
      rawError.contains('Network is unreachable') ||
      rawError.contains('Failed host lookup')) {
    return '网络不可用或无法连接到服务器';
  }
  if (rawError.contains('timeout') || rawError.contains('TimeoutException')) {
    return '请求超时，网络较弱或服务器响应缓慢';
  }
  if (rawError.contains('401') || rawError.contains('Unauthorized')) {
    return '登录凭据已过期 (401)，请重新登录';
  }
  if (rawError.contains('403') || rawError.contains('Forbidden')) {
    return '没有权限执行此操作 (403)';
  }
  if (rawError.contains('404')) {
    return '请求的会话或资源不存在 (404)';
  }
  if (rawError.contains('500') || rawError.contains('InternalServerError')) {
    return '服务器内部错误 (500)';
  }
  if (rawError.startsWith('Exception: ')) {
    return rawError.substring('Exception: '.length);
  }
  return rawError;
}

class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({
    required this.ownerId,
    required this.sessionUnitId,
    required this.title,
    this.showArticleAvatar,
    this.showMyAvatarInOfficialAccount = true,
    this.onPopOut,
    this.isDesktop = false,
    super.key,
  });

  /// 当前登录用户身份 ID（Owner ID）
  final int ownerId;

  /// 当前会话单元 ID（Session Unit ID）
  final String sessionUnitId;

  /// 页面进入时传入的默认标题（在本地/线上详情加载完成后会自动更新为最新昵称）
  final String title;

  /// 是否显示文章消息的头像（默认 null，为微信公众号排版不展示头像；传 true 时强制展示头像）
  final bool? showArticleAvatar;

  /// 在公众号/服务号场景下是否显示自己发送消息的头像（默认为 true）
  final bool showMyAvatarInOfficialAccount;

  /// 点击独立窗口按钮回调
  final VoidCallback? onPopOut;

  /// 是否以桌面端布局渲染
  final bool isDesktop;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage>
    with WidgetsBindingObserver {
  /// 聊天核心业务状态控制器
  late final ChatController controller;

  /// 音频播放服务（语音消息播放）
  late final AudioPlaybackService _audioPlayback;

  /// 前台活跃会话注册表
  late final ActiveChatRegistry _activeChatRegistry;

  /// 浮窗管理器
  late final FloatingWindowManager _floatingWindowManager;

  /// 底部消息输入框控制器
  final input = TextEditingController();

  /// 消息列表滚动控制器
  final ScrollController _scrollController = ScrollController();

  /// 页面 Scaffold 状态 Key（用于桌面端展开右侧设置抽屉）
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 底部输入组件 GlobalKey（用于外部控制失焦或取消录音）
  final GlobalKey<ChatComposerState> _composerKey =
      GlobalKey<ChatComposerState>();

  final Map<String, GlobalKey> _messageKeys = <String, GlobalKey>{};
  final Map<int, ChatMessage> _quotedMessageCache = <int, ChatMessage>{};
  final Set<int> _quotedMessageLookups = <int>{};
  final Map<String, bool> _timeVisibility = <String, bool>{};
  final Set<String> _specialFollowedSenders = <String>{};
  List<MediaPreviewItem> _mediaItems = const <MediaPreviewItem>[];
  String _mediaItemsFingerprint = '';
  int _timeVisibilityResetMarker = 0;
  String? _highlightedMessageLocalId;
  Timer? _quoteHighlightTimer;
  final Stopwatch _pageStopwatch = Stopwatch();
  double _bottomBarHeight = 0;
  final Set<String> _recallingMessageIds = <String>{};
  StreamSubscription<SignalRAppEvent>? _callSignals;
  String? _lastInviteKey;

  String get _appearanceWindowId => 'chat-appearance:${widget.sessionUnitId}';

  /// 全局活跃的 ChatPage 实例追踪，用于检测路由堆叠/实例泄露
  static int _activeInstanceCount = 0;
  static final Set<String> _activeSessionUnitIds = <String>{};

  @override
  void initState() {
    super.initState();
    _callSignals = ref.read(signalRGatewayProvider).events.listen((event) {
      if (event is SignalRCommandEvent && event.command == SignalRCommand.callInvited) {
        unawaited(_showIncomingCall(event.payload));
      } else if (event is SignalRConnectionEvent && event.state == SignalRConnectionState.connected) {
        unawaited(_recoverIncomingCall());
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_recoverIncomingCall()));
    _pageStopwatch.start();
    _activeInstanceCount++;
    final isDuplicate = _activeSessionUnitIds.contains(widget.sessionUnitId);
    _activeSessionUnitIds.add(widget.sessionUnitId);
    debugPrint(
      '[ChatTrace] 🚀 ChatPage.initState | session=${widget.sessionUnitId} '
      '| totalActivePages=$_activeInstanceCount'
      '${isDuplicate ? ' ⚠️ [DUPLICATE SESSION INSTANCE DETECTED]' : ''}',
    );
    if (!widget.isDesktop && (_activeInstanceCount > 1 || isDuplicate)) {
      debugPrint(
        '🚨🚨🚨 [ChatTrace]【检测到多个聊天窗口并发运行】🚨🚨🚨\n'
        '  ▶ 活跃窗口总数: $_activeInstanceCount\n'
        '  ▶ 新打开会话: ${widget.sessionUnitId}\n'
        '  ▶ 当前已在后台/前台存活的会话: $_activeSessionUnitIds\n'
        '  ▶ 风险说明: 多个后台窗口并存会导致每个窗口都在执行 SignalR/DB 同步，导致手机严重卡顿！',
      );
    }
    WidgetsBinding.instance.addObserver(this);
    _activeChatRegistry = ref.read(activeChatRegistryProvider);
    _activeChatRegistry.enterChat(widget.sessionUnitId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      debugPrint(
        '[ChatTrace] 🎨 [First Frame Painted] | '
        'elapsed=${_pageStopwatch.elapsedMilliseconds}ms',
      );
    });
    _audioPlayback = ref.read(audioPlaybackServiceProvider);
    _floatingWindowManager = ref.read(floatingWindowManagerProvider);
    controller = ChatController(
      ref.read(messageRepositoryProvider),
      ref.read(sessionRepositoryProvider),
      filePickerService: ref.read(filePickerServiceProvider),
      attachmentTransferService: ref.read(attachmentTransferServiceProvider),
      mediaService: ref.read(mediaServiceProvider),
      audioPlaybackService: _audioPlayback,
      sessionChangeBus: ref.read(sessionChangeBusProvider),
      clipboardService: ref.read(clipboardServiceProvider),
      chatSettingsRepository: ref.read(chatSettingsRepositoryProvider),
      aiStreamChangeBus: ref.read(aiStreamChangeBusProvider),
      signalRGateway: ref.read(signalRGatewayProvider),
      ownerId: widget.ownerId,
      sessionUnitId: widget.sessionUnitId,
      initialTitle: widget.title,
    )..initialize();
  }

  @override
  void dispose() {
    unawaited(_callSignals?.cancel());
    _activeInstanceCount = (_activeInstanceCount - 1).clamp(0, 9999);
    _activeSessionUnitIds.remove(widget.sessionUnitId);
    debugPrint(
      '[ChatTrace] 🚪 ChatPage.dispose | session=${widget.sessionUnitId} '
      '| remainingActivePages=$_activeInstanceCount | '
      'totalSessionDuration=${_pageStopwatch.elapsedMilliseconds}ms',
    );
    WidgetsBinding.instance.removeObserver(this);
    _floatingWindowManager.close(_appearanceWindowId);
    _activeChatRegistry.leaveChat(widget.sessionUnitId);
    unawaited(_audioPlayback.stop());
    controller.dispose();
    _quoteHighlightTimer?.cancel();
    input.dispose();
    _avatarHoverTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      unawaited(_audioPlayback.stop());
      _composerKey.currentState?.cancelActiveRecording();
    }
  }

  String? _latestAnnouncementTriggerKey(List<ChatMessage> messages) {
    if (messages.isEmpty) return null;
    final latest = messages.first;
    final raw = '${latest.text} ${latest.raw['content']?.toString() ?? ''}';
    if (raw.contains('im://announcement') ||
        raw.contains('发布了新公告') ||
        raw.contains('置顶了公告')) {
      return latest.localId;
    }
    return null;
  }

  bool _callInProgress = false;

  Future<void> _recoverIncomingCall() async {
    final sessionId = controller.friend?.sessionId;
    if (!mounted || _callInProgress || sessionId == null || sessionId.isEmpty) return;
    try {
      final snapshot = await ref.read(callApiProvider).active(sessionId);
      final invites = snapshot['incomingCalls'];
      if (!mounted || invites is! List) return;
      for (final invite in invites) {
        if (invite is Map && invite['mySessionUnitId'] == widget.sessionUnitId) {
          await _showIncomingCall({...invite, 'targetUnitIds': [widget.sessionUnitId]});
          break;
        }
      }
    } on ApiException {
      // The next realtime connection or direct invitation can recover the state.
    }
  }

  Future<void> _showIncomingCall(Object? payload) async {
    if (!mounted || _callInProgress || payload is! Map) return;
    final targets = payload['targetUnitIds'];
    final callId = payload['callId'];
    final round = payload['inviteRound'];
    final expires = payload['expireAt'];
    if (targets is! List || !targets.contains(widget.sessionUnitId) ||
        callId is! String || round is! int ||
        (expires is num && expires <= DateTime.now().millisecondsSinceEpoch)) {
      return;
    }
    final key = '$callId:$round';
    if (_lastInviteKey == key) return;
    _lastInviteKey = key;
    debugPrint('[RTC] incoming callId=$callId round=$round');
    _callInProgress = true;
    final api = ref.read(callApiProvider);
    final requestId = DateTime.now().microsecondsSinceEpoch.toString();
    Timer? expiryTimer;
    try {
      unawaited(SystemSound.play(SystemSoundType.alert));
      final navigator = Navigator.of(context, rootNavigator: true);
      final dialog = DialogRoute<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: Text(payload['mediaType'] == 2 ? '视频来电' : '语音来电'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('拒绝')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('接听')),
          ],
        ),
      );
      if (expires is num) {
        expiryTimer = Timer(
          Duration(milliseconds: expires.toInt() - DateTime.now().millisecondsSinceEpoch),
          () { if (dialog.isActive) navigator.removeRoute(dialog); },
        );
      }
      final answer = await navigator.push(dialog);
      if (!mounted) return;
      if (answer == null) return;
      if (!answer) {
        await api.reject(requestId: requestId, callId: callId, sessionUnitId: widget.sessionUnitId, inviteRound: round);
        return;
      }
      final result = await api.accept(requestId: requestId, callId: callId, sessionUnitId: widget.sessionUnitId, inviteRound: round);
      if (mounted) await _openCallRoom(result);
    } catch (error) {
      final failure = error is ApiException ? error : null;
      final handled = failure?.code == 'Call:AlreadyHandled';
      debugPrint('[RTC] incoming action failed callId=$callId round=$round '
          'status=${failure?.statusCode} code=${failure?.code}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(handled ? '来电已处理或已过期' : '处理来电失败，请重试'),
        ));
      }
    } finally {
      expiryTimer?.cancel();
      _callInProgress = false;
    }
  }

  Future<void> _openCallRoom(CallJoinResultDto result) async {
    debugPrint('[RTC] open room callId=${result.callId} epoch=${result.roomEpoch}');
    final api = ref.read(callApiProvider);
    final unitId = widget.sessionUnitId;
    final requestId = DateTime.now().microsecondsSinceEpoch.toString();
    final ended = ref.read(signalRGatewayProvider).events.where((event) {
      if (event is! SignalRCommandEvent || event.command != SignalRCommand.callEnded) return false;
      final payload = event.payload;
      return payload is Map && payload['callId'] == result.callId;
    });
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CallRoomPage(
      joinResult: result,
      onHangup: () => api.hangup(requestId: requestId, callId: result.callId, sessionUnitId: unitId),
      heartbeat: () => api.heartbeat(callId: result.callId, sessionUnitId: unitId),
      refreshCredentials: () => api.refreshToken(callId: result.callId, sessionUnitId: unitId),
      ended: ended,
    )));
  }

  Future<void> _startCall({required int mediaType}) async {
    if (_callInProgress) return;
    _callInProgress = true;
    try {
      final callApi = ref.read(callApiProvider);
      if (controller.friend?.sessionId?.isNotEmpty != true) {
        await controller.refreshSessionDetail();
      }
      if (!mounted) return;
      final sessionId = controller.friend?.sessionId;
      if (sessionId == null || sessionId.isEmpty) {
        throw const ApiException('会话资料尚未加载');
      }
      final result = await callApi.invite(
        requestId: DateTime.now().microsecondsSinceEpoch.toString(),
        sessionId: sessionId,
        senderSessionUnitId: widget.sessionUnitId,
        callMode: 1,
        mediaType: mediaType,
        targetSessionUnitIds: const <String>[],
      );
      if (!mounted) return;
      await _openCallRoom(result);
    } catch (error) {
      final failure = error is ApiException ? error : null;
      final busy = failure?.code == 'Call:AlreadyBusy';
      debugPrint(
        '[CallApi] POST /api/chat/call/invite '
        'status=${failure?.statusCode} code=${busy ? 'Call:AlreadyBusy' : '-'}',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(busy ? '当前身份或对方正在通话，请稍后重试' : '发起通话失败，请稍后重试'),
        ),
      );
    } finally {
      _callInProgress = false;
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      // The global Theme also consumes this value; watch here as well so the
      // active chat page repaints immediately while a floating slider changes.
      ref.watch(chatAppearanceProvider);
      final mediaItems = _mediaItemsFor(controller.messages);
      final backgroundImageUrl = resolveApiUrl(
        controller.backgroundImage,
        ref.watch(appEnvironmentProvider).apiBaseUrl,
      );
      final hasChatBackground = backgroundImageUrl.isNotEmpty;
      _pruneMessageKeys(controller.messages);
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final systemOverlayStyle = SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness:
            isDark ? Brightness.light : Brightness.dark,
      );

      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: systemOverlayStyle,
        child: PopScope(
          canPop: !controller.selectionMode,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && controller.selectionMode) {
              controller.cancelSelection();
            }
          },
          child: Scaffold(
            key: _scaffoldKey,
            endDrawer:
                widget.isDesktop
                    ? Drawer(
                      width: 360,
                      child: ChatSettingsPage(
                        ownerId: widget.ownerId,
                        sessionUnitId: widget.sessionUnitId,
                        isDrawer: true,
                        onClose:
                            () => _scaffoldKey.currentState?.closeEndDrawer(),
                        onMessagesCleared:
                            () => controller.handleMessagesCleared(),
                        onSessionLeft: () {
                          _scaffoldKey.currentState?.closeEndDrawer();
                          if (mounted) {
                            ref
                                .read(sessionListControllerProvider)
                                .initialize();
                          }
                        },
                      ),
                    )
                    : null,
            resizeToAvoidBottomInset: false,
            floatingActionButton:
                controller.newMessageCount > 0
                    ? FloatingActionButton.extended(
                      onPressed: () async {
                        if (_scrollController.hasClients) {
                          await _scrollController.animateTo(
                            0,
                            duration: const Duration(milliseconds: 250),
                            curve: Curves.easeOut,
                          );
                        }
                        controller.clearNewMessageCount();
                      },
                      icon: const Icon(Icons.arrow_downward),
                      label: Text('${controller.newMessageCount} 条新消息'),
                    )
                    // Keep the Scaffold FAB slot stable while the count changes.
                    // Replacing a FAB with null during a pointer packet can leave
                    // Flutter's built-in FAB transition without a laid-out child.
                    : const SizedBox.shrink(),
            appBar: ChatTitleBar(
              title: controller.title,
              typingText: controller.typingText,
              isMuted: controller.friend?.isImmersed == true,
              showTransfer: controller.friend?.isShopkeeperOrWaiter == true,
              useGlass: true,
              hasBackground: hasChatBackground,
              systemOverlayStyle: systemOverlayStyle,
              selectionMode: controller.selectionMode,
              onCancelSelection: controller.cancelSelection,
              onTransfer: _openTransferSheet,
              onOpenSettings: _openChatSettings,
              onOpenHistory: _openHalfScreenHistory,
              onOpenAiRuns: _openAiRunTimeline,
              onAudioCall: () => _startCall(mediaType: 1),
              onVideoCall: () => _startCall(mediaType: 2),
              onPopOut:
                  widget.onPopOut ??
                  () {
                    ref
                        .read(windowServiceProvider)
                        .openChat(
                          sessionUnitId: widget.sessionUnitId,
                          ownerId: widget.ownerId,
                          title: controller.title,
                        );
                  },
            ),
            extendBodyBehindAppBar: true,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (hasChatBackground)
                  Image(
                    image: createImageProvider(backgroundImageUrl),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  )
                else if (widget.isDesktop)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color:
                          Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFF1E1E1E)
                              : const Color(0xFFF5F5F5),
                    ),
                  )
                else
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors:
                            Theme.of(context).brightness == Brightness.dark
                                ? const <Color>[
                                  Color(0xFF090D16),
                                  Color(0xFF0F172A),
                                ]
                                : const <Color>[
                                  Color(0xFFF8FAFC),
                                  Color(0xFFEDF2F7),
                                ],
                      ),
                    ),
                  ),
                _buildGlassChatContent(
                  context,
                  controller,
                  mediaItems,
                  hasBackground: hasChatBackground,
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _buildGlassChatContent(
    BuildContext context,
    ChatController controller,
    List<MediaPreviewItem> mediaItems, {
    bool hasBackground = false,
  }) {
    final safeArea = MediaQuery.paddingOf(context);
    final tokens = context.appTokens;
    final composer = _buildChatInputArea(
      controller,
      useGlass: true,
      hasBackground: hasBackground,
    );

    final effectiveBottomPadding =
        _bottomBarHeight > 0
            ? _bottomBarHeight + tokens.chatGlassContentPadding
            : safeArea.bottom +
                tokens.chatComposerHeight +
                tokens.chatGlassContentPadding;

    final messageList = ChatMessageList(
      messages: controller.messages,
      transientItems: controller.aiStreamReplies
          .map((reply) => _buildAiStreamReply(reply))
          .toList(growable: false),
      scrollController: _scrollController,
      isLoading: controller.isLoading,
      hasMore: controller.hasMore,
      error: controller.error,
      onViewingLatestChanged: controller.setViewingLatest,
      onLoadMore: controller.loadMore,
      onTapOutside: _closeInputArea,
      shouldAnimateMessage: controller.shouldAnimateMessage,
      onMessageAnimated: controller.markMessageAnimated,
      padding: EdgeInsets.fromLTRB(
        12,
        (widget.isDesktop ? 0 : safeArea.top + ChatTitleBar.toolbarHeight) +
            tokens.chatGlassContentPadding,
        12,
        widget.isDesktop
            ? tokens.chatGlassContentPadding
            : effectiveBottomPadding,
      ),
      itemBuilder:
          (context, message, index) =>
              _buildMessageItem(context, message, index, mediaItems),
    );
    final inputArea = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (controller.hasActiveAiStream)
          _buildActiveAiStreamStopBar(Theme.of(context)),
        composer,
      ],
    );

    final syncingBottom =
        widget.isDesktop
            ? 10.0
            : (_bottomBarHeight > 0
                    ? _bottomBarHeight
                    : safeArea.bottom + tokens.chatComposerHeight) +
                8.0;

    final syncingBanner =
        controller.isLongSyncing
            ? Positioned(
              bottom: syncingBottom,
              left: 16,
              right: 16,
              child: ChatSyncStatusPill(
                progress: controller.syncProgress,
                elapsed: controller.syncElapsed,
              ),
            )
            : null;

    if (widget.isDesktop) {
      return Padding(
        padding: EdgeInsets.only(
          top: safeArea.top + ChatTitleBar.toolbarHeight,
        ),
        child: Column(
          children: [
            if (controller.isGroupSession)
              PinnedAnnouncementBanner(
                sessionId: controller.activeSessionId,
                sessionUnitId: widget.sessionUnitId,
                sessionTitle: controller.title,
                canManage: true,
                refreshTriggerKey: _latestAnnouncementTriggerKey(controller.messages),
              ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(child: messageList),
                  if (syncingBanner != null) syncingBanner,
                ],
              ),
            ),
            inputArea,
          ],
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(child: messageList),
        if (controller.isGroupSession)
          Positioned(
            top: safeArea.top + ChatTitleBar.toolbarHeight,
            left: 0,
            right: 0,
            child: PinnedAnnouncementBanner(
              sessionId: controller.activeSessionId,
              sessionUnitId: widget.sessionUnitId,
              sessionTitle: controller.title,
              canManage: true,
              refreshTriggerKey: _latestAnnouncementTriggerKey(controller.messages),
            ),
          ),
        if (syncingBanner != null) syncingBanner,
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: MeasureSize(
            onSizeChanged: (size) {
              if (mounted && (_bottomBarHeight - size.height).abs() >= 0.5) {
                setState(() => _bottomBarHeight = size.height);
              }
            },
            child: inputArea,
          ),
        ),
      ],
    );
  }

  Widget _buildChatInputArea(
    ChatController controller, {
    bool useGlass = false,
    bool hasBackground = false,
  }) {
    if (controller.isSessionKilled) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      return Container(
        height: 56,
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF2A2A2A) : const Color(0xFFF5F5F5),
          border: Border(
            top: BorderSide(
              color: isDark ? const Color(0xFF3A3A3A) : const Color(0xFFE8E8E8),
            ),
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          '您已退出该群聊或已被移出，无法发送或接收新消息',
          style: TextStyle(
            color: isDark ? Colors.white54 : const Color(0xFF8C8C8C),
            fontSize: 14,
          ),
        ),
      );
    }
    return ChatInputArea(
      selectionMode: controller.selectionMode,
      selectionActions: ChatSelectionBar(
        count: controller.selectedLocalIds.length,
        onCancel: controller.cancelSelection,
        onDelete: _deleteSelectedMessages,
        onMergeForward: _showMergeForwardTargets,
      ),
      composer: ChatComposer(
        onComposeTemplate: () => TemplateMessageComposer.open(context, controller),
        key: _composerKey,
        controller: controller,
        input: input,
        useGlass: useGlass,
        hasBackground: hasBackground,
        isDesktop: widget.isDesktop,
        quoteContentBuilder: (quote) => _buildQuotedContent(quote, _mediaItems),
        onOpenAppearancePanel: _openAppearancePanel,
      ),
    );
  }

  Future<void> _openAppearancePanel() async {
    _floatingWindowManager.show(
      id: _appearanceWindowId,
      contentMode: FloatingWindowContentMode.platformView,
      options: const FloatingWindowOptions(
        title: '聊天背景与外观',
        initialSize: Size(340, 460),
        minSize: Size(280, 280),
        maxSize: Size(480, 680),
        initialPosition: Offset(18, 88),
        resizable: true,
        snapToEdge: false,
        transparentBackground: true,
      ),
      child: ChatAppearanceSheet(
        ownerId: widget.ownerId,
        sessionUnitId: widget.sessionUnitId,
        onBackgroundChanged: controller.refreshSessionDetail,
      ),
    );
  }

  Widget _buildAiStreamReply(AiStreamReply reply) {
    final theme = Theme.of(context);
    final isThinking = reply.status == AiStreamStatus.thinking;
    final text = switch (reply.status) {
      AiStreamStatus.thinking => 'AI 正在思考…',
      AiStreamStatus.failed => reply.error,
      _ => reply.text.isEmpty ? 'AI 正在生成…' : reply.text,
    };
    final showProgress =
        reply.status == AiStreamStatus.thinking ||
        reply.status == AiStreamStatus.streaming;
    final elapsed = _formatAiDuration(
      reply.displayElapsedMilliseconds(DateTime.now()),
    );
    final queue =
        reply.queueMilliseconds > 0
            ? _formatAiDuration(reply.queueMilliseconds)
            : '—';
    return Padding(
      key: ValueKey<String>('ai-stream-${reply.runId}'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ChatObjectAvatar(
            name: controller.peerDisplayName,
            imageUrl: controller.peerAvatarUrl,
            size: 44,
            radius: 22,
            chatObjectId: controller.peerChatObjectId,
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Text(
                        controller.peerDisplayName,
                        style: theme.textTheme.labelSmall,
                      ),
                      if (showProgress)
                        InkWell(
                          onTap: () => controller.stopAiStream(reply),
                          borderRadius: BorderRadius.circular(6),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.stop_circle_outlined,
                                  size: 14,
                                  color: theme.colorScheme.error,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  isThinking ? '停止思考' : '停止生成',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.error,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(text),
                  const SizedBox(height: 6),
                  Text(
                    '排队 $queue · 调用 $elapsed',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (showProgress) ...<Widget>[
                    const SizedBox(height: 8),
                    const SizedBox(
                      height: 2,
                      width: 72,
                      child: LinearProgressIndicator(),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveAiStreamStopBar(ThemeData theme) {
    final active = controller.activeAiStreamReply;
    final isThinking = active?.status == AiStreamStatus.thinking;
    final label = isThinking ? 'AI 正在思考…' : 'AI 正在生成…';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.95,
        ),
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
            width: 0.5,
          ),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 10),
          InkWell(
            onTap: controller.stopAllActiveAiStreams,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.stop_rounded,
                    size: 14,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    isThinking ? '停止思考' : '停止生成',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.error,
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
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

  String _formatAiDuration(int milliseconds) {
    if (milliseconds < 1000) return '${milliseconds}ms';
    if (milliseconds < 60000) {
      return '${(milliseconds / 1000).toStringAsFixed(1)}s';
    }
    final minutes = milliseconds ~/ 60000;
    final seconds = (milliseconds % 60000) ~/ 1000;
    return '$minutes分$seconds秒';
  }

  /// 收起键盘和底部功能面板
  void _closeInputArea() {
    FocusManager.instance.primaryFocus?.unfocus();
    _composerKey.currentState?.closeInputArea();
  }

  /// 跳转至聊天会话设置页面（单聊/群聊成员、置顶、免打扰、清空记录等）
  Future<void> _openChatSettings() async {
    _closeInputArea();
    if (widget.isDesktop) {
      _scaffoldKey.currentState?.openEndDrawer();
      return;
    }
    final result = await context.push<ChatSettingsResult>(
      '/chat/${Uri.encodeComponent(widget.sessionUnitId)}/settings'
      '?ownerId=${widget.ownerId}',
    );
    if (result == ChatSettingsResult.sessionLeft && mounted) {
      context.pop();
      return;
    }
    await controller.refreshSessionDetail();
    if (result == ChatSettingsResult.messagesCleared) {
      controller.handleMessagesCleared();
    }
  }

  Future<void> _openAiRunTimeline() => showHalfPageSheet<void>(
    context: context,
    options: const HalfPageSheetOptions(
      heightFactor: .78,
      constraints: BoxConstraints(maxWidth: 720),
      keyboardBehavior: HalfPageSheetKeyboardBehavior.overlay,
      routeSettings: RouteSettings(name: '/chat/ai-run-timeline'),
    ),
    builder: (_) => AiRunTimelinePage(controller: controller),
  );

  /// 构建单条消息 Item（包装了长按菜单浮层与单条消息 Row）
  Widget _buildMessageItem(
    BuildContext context,
    ChatMessage message,
    int index,
    List<MediaPreviewItem> mediaItems,
  ) {
    final older =
        index + 1 < controller.messages.length
            ? controller.messages[index + 1]
            : null;
    final menuController = FloatingPopoverController();
    final menuItems = const ChatMessageMenuBuilder().build(
      ChatMessageMenuContext(
        message: message,
        canRecall:
            message.isMine && message.serverId != null && !message.isRollbacked,
        canRetry: controller.canRetryMessage(message),
        isEarpiece: _audioPlayback.isEarpiece,
        onAction:
            (action, target) =>
                _handleMessageMenuAction(menuController, action, target),
      ),
    );

    final avatarMenuController = FloatingPopoverController();
    final avatarMenuItems = _buildAvatarMenuItems(
      message,
      avatarMenuController,
    );

    final quote = _restoreQuoteMessage(message);
    final showMy =
        controller.isOfficialAccount
            ? widget.showMyAvatarInOfficialAccount
            : true;
    final showPeer = !controller.isOfficialAccount;
    final row = ChatMessageRow(
      key: _messageKeyFor(message.localId),
      message: message,
      showTime: _showTime(message, older),
      showAvatar: !controller.isOfficialAccount,
      showMyAvatar: showMy,
      showPeerAvatar: showPeer,
      showArticleAvatar: widget.showArticleAvatar,
      peerDisplayName: controller.peerDisplayName,
      myAvatarUrl:
          controller.myAvatarUrl ??
          ref.watch(sessionListControllerProvider).currentOwner?.imageUrl,
      peerAvatarUrl:
          controller.destinationObjectType != 2
              ? controller.peerAvatarUrl
              : null,
      peerChatObjectId:
          controller.destinationObjectType != 2
              ? controller.peerChatObjectId
              : null,
      myChatObjectId: controller.effectiveOwnerId,
      onUserTap: () => _showSenderProfile(message),
      onAvatarHover: (rect) => _onAvatarHover(message, rect),
      onAvatarLeave: _onAvatarLeave,
      onSessionUnitTap: _showSessionUnitProfile,
      onAppLinkTap: _handleAppLinkTap,
      onVoiceOpened: () => controller.markVoiceOpened(message),
      onLinkTap: () => _openLink(message),
      mediaItems: mediaItems,
      mediaInitialIndex: mediaItems.indexWhere(
        (item) => item.id == message.localId,
      ),
      attachmentState: controller.attachmentState(message.localId),
      onAttachmentDownload:
          () => _runAttachmentAction(
            () => controller.downloadAttachment(message),
            success: '附件已下载',
          ),
      onAttachmentCancel: () => controller.cancelAttachmentDownload(message),
      onAttachmentOpen:
          () => _runAttachmentAction(() => controller.openAttachment(message)),
      onAttachmentSaveAs:
          () => _runAttachmentAction(
            () => controller.saveAttachmentAs(message),
            success: '已打开另存为窗口',
          ),
      onRetry:
          message.state == 'failed'
              ? () => _showFailedMessageDialog(message)
              : null,
      imageBytes: controller.imagePreview(message.localId),
      uploadProgress: controller.uploadProgress[message.localId],
      apiBaseUrl: ref.read(appEnvironmentProvider).apiBaseUrl,
      selected: controller.selectedLocalIds.contains(message.localId),
      highlighted: _highlightedMessageLocalId == message.localId,
      selectionMode: controller.selectionMode,
      onTap:
          controller.selectionMode
              ? () => controller.toggleSelection(message)
              : null,
      onQuoteTap: () => _scrollToQuoted(message),
      quoteContent:
          quote == null ? null : _buildQuotedContent(quote, mediaItems),
      showUnreadDivider:
          message.serverId != null &&
          controller.initialUnreadDividerMessageId == message.serverId &&
          index > 0,
      showPeerRead:
          message.isMine &&
          message.serverId != null &&
          controller.friend?.peerReadMessageId == message.serverId,
      contentMenuController: menuController,
      contentMenuBuilder:
          menuItems.isEmpty
              ? null
              : (_) => ChatMessageMenu(
                items: menuItems,
                layoutMode: ChatMessageMenuLayoutMode.doubleRow,
              ),
      onSecondaryTapDown:
          (widget.isDesktop || MediaQuery.sizeOf(context).width >= 720)
              ? (details, msg) =>
                  _showDesktopMessageContextMenu(details, msg, menuItems)
              : null,
      avatarMenuController: avatarMenuController,
      avatarMenuBuilder:
          avatarMenuItems.isEmpty
              ? null
              : (_) => ChatAvatarMenu(items: avatarMenuItems),
    );
    return KeyedSubtree(key: ValueKey<String>(message.localId), child: row);
  }

  List<ChatAvatarMenuItem> _buildAvatarMenuItems(
    ChatMessage message,
    FloatingPopoverController popoverController,
  ) {
    final senderUnitId = message.senderSessionUnitId ?? message.senderName;
    final isFollowing = _specialFollowedSenders.contains(senderUnitId);

    return [
      ChatAvatarMenuItem(
        id: 'mention',
        label: '@TA',
        icon: Icons.alternate_email,
        onTap: () {
          popoverController.hide();
          _composerKey.currentState?.insertMention(message.senderName);
        },
      ),
      if (isFollowing)
        ChatAvatarMenuItem(
          id: 'unfollow',
          label: '取消关注',
          icon: Icons.star,
          onTap: () {
            popoverController.hide();
            setState(() => _specialFollowedSenders.remove(senderUnitId));
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('已取消对「${message.senderName}」的特别关注')),
              );
            }
          },
        )
      else
        ChatAvatarMenuItem(
          id: 'follow',
          label: '特别关注',
          icon: Icons.star_border,
          onTap: () {
            popoverController.hide();
            setState(() => _specialFollowedSenders.add(senderUnitId));
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('已将「${message.senderName}」设为特别关注')),
              );
            }
          },
        ),
      ChatAvatarMenuItem(
        id: 'mute',
        label: '禁言',
        icon: Icons.volume_off_outlined,
        onTap: () {
          popoverController.hide();
          _showMuteMemberDialog(message);
        },
      ),
      ChatAvatarMenuItem(
        id: 'profile',
        label: '查看资料',
        icon: Icons.account_circle_outlined,
        onTap: () {
          popoverController.hide();
          _showSenderProfile(message);
        },
      ),
    ];
  }

  Future<void> _showDesktopMessageContextMenu(
    TapDownDetails details,
    ChatMessage message,
    List<ChatMessageMenuItem> menuItems,
  ) async {
    if (menuItems.isEmpty) return;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;

    final chatBox = context.findRenderObject() as RenderBox?;
    if (chatBox == null || !chatBox.hasSize) return;
    final origin = chatBox.localToGlobal(Offset.zero, ancestor: overlay);
    final left = origin.dx + 8;
    final available = (chatBox.size.width - 16).clamp(1.0, 220.0);
    final maxLeft = origin.dx + chatBox.size.width - 8 - available;
    final point = overlay.globalToLocal(details.globalPosition);
    final anchor = Offset(
      point.dx.clamp(left, maxLeft < left ? left : maxLeft),
      point.dy,
    );
    final position = RelativeRect.fromRect(
      anchor & const Size(1, 1),
      Offset.zero & overlay.size,
    );

    final isDark = Theme.of(context).brightness == Brightness.dark;

    final selectedId = await showMenu<String>(
      context: context,
      position: position,
      constraints: BoxConstraints(
        minWidth: available < 160 ? available : 160,
        maxWidth: available,
      ),
      routeSettings: const RouteSettings(name: 'chat-message-menu'),
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color:
              isDark
                  ? Colors.white.withValues(alpha: 0.12)
                  : Colors.black.withValues(alpha: 0.08),
          width: 0.8,
        ),
      ),
      items:
          menuItems.map((item) {
            return PopupMenuItem<String>(
              value: item.id,
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  Icon(
                    item.icon,
                    size: 16,
                    color:
                        item.destructive
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.onSurface,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    item.label,
                    style: TextStyle(
                      fontSize: 13,
                      color:
                          item.destructive
                              ? Theme.of(context).colorScheme.error
                              : Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
    );

    if (selectedId != null) {
      for (final item in menuItems) {
        if (item.id == selectedId) {
          item.onTap?.call();
          break;
        }
      }
    }
  }

  void _showMuteMemberDialog(ChatMessage message) {
    final options = <String>['10 分钟', '1 小时', '1 天', '7 天', '永久禁言'];
    final isDesktop =
        widget.isDesktop || MediaQuery.sizeOf(context).width >= 720;

    if (isDesktop) {
      showDesktopModalDialog<void>(
        context: context,
        title: '成员禁言设置',
        subtitle: '对「${message.senderName}」设置禁言时长',
        width: 360,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            for (final opt in options)
              ListTile(
                title: Text(opt, style: const TextStyle(fontSize: 14)),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 14),
                onTap: () {
                  Navigator.of(context).pop();
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('已对「${message.senderName}」禁言 $opt'),
                      ),
                    );
                  }
                },
              ),
          ],
        ),
      );
      return;
    }

    showModalBottomSheet<void>(
      context: context,
      isDismissible: true,
      enableDrag: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (bottomSheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  '对「${message.senderName}」设置禁言',
                  style: Theme.of(bottomSheetContext).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              const Divider(height: 1),
              for (final opt in options)
                ListTile(
                  title: Text(opt, textAlign: TextAlign.center),
                  onTap: () {
                    Navigator.of(bottomSheetContext).pop();
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('已对「${message.senderName}」禁言 $opt'),
                        ),
                      );
                    }
                  },
                ),
              const Divider(height: 1),
              ListTile(
                title: const Text(
                  '取消',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
                onTap: () => Navigator.of(bottomSheetContext).pop(),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showFailedMessageDialog(ChatMessage message) async {
    final theme = Theme.of(context);
    final errorDesc = formatDeliveryErrorMessage(message.errorMessage);
    final canRetry = controller.canRetryMessage(message);

    await showDialog<void>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: Row(
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  color: theme.colorScheme.error,
                  size: 24,
                ),
                const SizedBox(width: 8),
                const Text('消息发送失败'),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '失败原因：',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer.withValues(
                      alpha: 0.25,
                    ),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: theme.colorScheme.error.withValues(alpha: 0.3),
                      width: 0.5,
                    ),
                  ),
                  child: SelectableText(
                    errorDesc,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () async {
                  Navigator.of(dialogContext).pop();
                  await controller.deleteMessages(<String>[message.localId]);
                  if (mounted) {
                    showToast('已删除失败消息');
                  }
                },
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
                child: const Text('删除'),
              ),
              if (canRetry)
                FilledButton(
                  onPressed: () {
                    Navigator.of(dialogContext).pop();
                    controller.retryMessage(message);
                  },
                  child: const Text('重新发送'),
                ),
            ],
          ),
    );
  }

  ChatMessage? _restoreQuoteMessage(ChatMessage owner) {
    if (owner.quoteMessage.isEmpty) return null;
    final serverId = owner.quoteMessageId;
    final canonical =
        owner.quoteMessage['isDeleted'] == true ||
                owner.quoteMessage['isRollbacked'] == true
            ? null
            : controller.messageByServerId(serverId) ??
                _quotedMessageCache[serverId];
    if (canonical != null) return canonical;
    final raw = <String, dynamic>{...owner.quoteMessage};
    raw['id'] ??= serverId;
    raw['sessionUnitId'] ??= owner.sessionUnitId;
    try {
      final recovered = ChatMessage.fromJson(
        raw,
        ownerId: owner.ownerId,
        sessionUnitId: owner.sessionUnitId,
      );
      _loadCanonicalQuoteMessage(serverId);
      return recovered;
    } on FormatException {
      return null;
    }
  }

  void _loadCanonicalQuoteMessage(int? serverId) {
    if (serverId == null || !_quotedMessageLookups.add(serverId)) return;
    unawaited(() async {
      final message = await controller.findLocalMessageByServerId(serverId);
      if (message == null || !mounted) return;
      setState(() => _quotedMessageCache[serverId] = message);
    }());
  }

  Widget _buildQuotedContent(
    ChatMessage quote,
    List<MediaPreviewItem> mediaItems,
  ) => ChatMessageContentRenderer(
    message: quote,
    attachmentState: controller.attachmentState(quote.localId),
    onVoiceOpened: () => controller.markVoiceOpened(quote),
    onAttachmentDownload: () => controller.downloadAttachment(quote),
    onAttachmentCancel: () => controller.cancelAttachmentDownload(quote),
    onAttachmentOpen: () => controller.openAttachment(quote),
    onAttachmentSaveAs: () => controller.saveAttachmentAs(quote),
    imageBytes: controller.imagePreview(quote.localId),
    uploadProgress: controller.uploadProgress[quote.localId],
    apiBaseUrl: ref.read(appEnvironmentProvider).apiBaseUrl,
    mediaItems: mediaItems,
    mediaInitialIndex: mediaItems.indexWhere(
      (item) => item.id == quote.localId,
    ),
    onLinkTap: () => _openLink(quote),
    presentation: ChatMessagePresentation.quote,
  );

  Future<void> _openLink(ChatMessage message) async {
    if (message.linkUrl.isEmpty) return;
    final requestId = parseSessionRequestDetailId(message.linkUrl);
    if (requestId != null) {
      await showSessionRequestDetailModal(context, requestId: requestId);
      return;
    }
    await UrlSecurityService.instance.openUrl(
      context,
      url: message.linkUrl,
      title: message.linkTitle.isNotEmpty ? message.linkTitle : null,
    );
  }

  GlobalKey _messageKeyFor(String localId) =>
      _messageKeys.putIfAbsent(localId, GlobalKey.new);

  void _pruneMessageKeys(List<ChatMessage> messages) {
    if (_messageKeys.isEmpty) return;
    final liveIds = messages.map((m) => m.localId).toSet();
    _messageKeys.removeWhere((id, _) => !liveIds.contains(id));
  }

  List<MediaPreviewItem> _mediaItemsFor(List<ChatMessage> messages) {
    final fingerprint = messages
        .where(
          (item) =>
              !item.isRollbacked &&
              (item.messageType == 2 || item.messageType == 4),
        )
        .map(
          (item) => [
            item.localId,
            item.messageType,
            item.mediaUrl,
            item.thumbnailUrl,
            item.videoCoverUrl,
            item.localFilePath,
            controller.imagePreview(item.localId)?.length,
          ].join('|'),
        )
        .join(';');
    if (fingerprint == _mediaItemsFingerprint) return _mediaItems;
    _mediaItemsFingerprint = fingerprint;
    final baseUrl = ref.read(appEnvironmentProvider).apiBaseUrl;
    // 列表是 reverse: true（最新消息在 index 0），媒体画廊需按自然时间正序排列（最旧在 index 0，最新在末尾）
    _mediaItems = messages.reversed
        .where(
          (item) =>
              !item.isRollbacked &&
              (item.messageType == 2 || item.messageType == 4),
        )
        .map((message) {
          final localFile =
              (message.localFilePath != null &&
                      message.localFilePath!.isNotEmpty &&
                      !kIsWeb)
                  ? message.localFilePath
                  : null;
          final sourceUrl =
              (message.mediaUrl != null && message.mediaUrl!.isNotEmpty)
                  ? message.mediaUrl!
                  : (localFile ?? message.localFilePath ?? '');
          final source = resolveAttachmentUrl(
            sourceUrl,
            baseUrl,
            sessionUnitId: message.sessionUnitId,
            messageId: message.serverId,
          );
          final thumbRaw = message.thumbnailUrl ?? message.videoCoverUrl;
          final thumbnail =
              thumbRaw != null
                  ? resolveAttachmentUrl(
                    thumbRaw,
                    baseUrl,
                    sessionUnitId: message.sessionUnitId,
                    messageId: message.serverId,
                  )
                  : null;
          final fileName =
              message.fileName.isNotEmpty
                  ? message.fileName
                  : '${message.localId}${message.fileSuffix.isNotEmpty ? message.fileSuffix : (message.messageType == 4 ? '.mp4' : '.jpg')}';
          final cachedAttachmentPath =
              controller.attachmentState(message.localId).localPath;
          final validCachedPath =
              (cachedAttachmentPath != null &&
                      cachedAttachmentPath.isNotEmpty &&
                      !kIsWeb)
                  ? cachedAttachmentPath
                  : localFile;
          return MediaPreviewItem(
            id: message.localId,
            messageId: message.localId,
            type:
                message.messageType == 2
                    ? MediaPreviewType.image
                    : MediaPreviewType.video,
            source: source,
            thumbnail: thumbnail,
            fileName: fileName,
            localPath: validCachedPath,
            createdAt: message.createdAt,
            userId: message.ownerId.toString(),
            chatTarget: message.sessionUnitId,
            serverMessageId: message.serverId,
            bytes: controller.imagePreview(message.localId),
            heroTag: buildMediaHeroTag(
              messageId: message.localId,
              mediaId: message.localId,
            ),
          );
        })
        .where((item) => item.source.isNotEmpty || item.bytes != null)
        .toList(growable: false);
    return _mediaItems;
  }

  Future<void> _runAttachmentAction(
    Future<void> Function() action, {
    String? success,
  }) async {
    try {
      await action();
      if (success != null && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(success)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('附件操作失败：$error')));
      }
    }
  }

  Future<void> _handleMessageMenuAction(
    FloatingPopoverController menu,
    String action,
    ChatMessage message,
  ) async {
    menu.hide();
    switch (action) {
      case 'copy':
        await controller.copyMessage(message);
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('已复制消息')));
        }
        return;
      case 'quote':
      case 'reply':
        if (message.serverId == null) return;
        controller.quoteMessage(message);
        _composerKey.currentState?.focusText();
        return;
      case 'retry':
        await _runMessageAction(
          () => controller.retryMessage(message),
          success: '已重新发送消息',
        );
        return;
      case 'delete':
        await _runMessageAction(
          message.serverId == null
              ? () => controller.deleteMessages(<String>[message.localId])
              : () => controller.deleteRemote(message),
          success: '消息已删除',
        );
        return;
      case 'recall':
        await _recallMessage(message);
        return;
      case 'forward':
        await _showForwardTargets(message);
        return;
      case 'select':
        controller.beginSelection(message);
        return;
      case 'selectText':
        if (message.text.isNotEmpty) {
          showChatTextSelectionSheet(context, text: message.text);
        }
        return;
      case 'earpiece':
        await _audioPlayback.setEarpiece(true, manual: true);
        if (mounted) {
          showToast('已切换为听筒播放，请用耳朵靠近听筒位置');
        }
        return;
      case 'speaker':
        await _audioPlayback.setEarpiece(false, manual: true);
        if (mounted) {
          showToast('已切换为扬声器播放');
        }
        return;
      case 'playVideo':
      case 'play':
        _playVideoInFloatingWindow(message);
        return;
      case 'report':
        ReportDialog.showForMessage(context, message: message);
        return;
    }
  }

  /// 在画中画悬浮小窗口中播放视频消息
  void _playVideoInFloatingWindow(ChatMessage message) {
    final mediaItems = _mediaItemsFor(controller.messages);
    final targetIndex = mediaItems.indexWhere((it) => it.id == message.localId);
    final baseUrl = ref.read(appEnvironmentProvider).apiBaseUrl;
    final source = resolveApiUrl(
      message.mediaUrl ?? message.localFilePath ?? '',
      baseUrl,
    );
    if (source.isEmpty) return;
    final cachedAttachmentPath =
        controller.attachmentState(message.localId).localPath;
    final validCachedPath =
        (cachedAttachmentPath != null &&
                !kIsWeb &&
                File(cachedAttachmentPath).existsSync())
            ? cachedAttachmentPath
            : ((message.localFilePath != null &&
                    !kIsWeb &&
                    File(message.localFilePath!).existsSync())
                ? message.localFilePath
                : null);
    final item =
        targetIndex >= 0
            ? mediaItems[targetIndex]
            : MediaPreviewItem(
              id: message.localId,
              messageId: message.localId,
              type: MediaPreviewType.video,
              source: source,
              localPath: validCachedPath,
              userId: message.ownerId.toString(),
              chatTarget: message.sessionUnitId,
              createdAt: message.createdAt,
              heroTag: buildMediaHeroTag(
                messageId: message.localId,
                mediaId: message.localId,
              ),
            );
    openFloatingVideoWindow(
      context,
      item: item,
      items: mediaItems,
      initialIndex: targetIndex < 0 ? 0 : targetIndex,
    );
  }

  bool _showTime(ChatMessage current, ChatMessage? older) {
    if (_timeVisibilityResetMarker != controller.timeVisibilityResetMarker) {
      _timeVisibilityResetMarker = controller.timeVisibilityResetMarker;
      _timeVisibility.clear();
    }
    return _timeVisibility.putIfAbsent(current.localId, () {
      if (current.createdAt == null || older?.createdAt == null) {
        return older == null;
      }
      return current.createdAt!.difference(older!.createdAt!).abs() >
          const Duration(minutes: 5);
    });
  }

  Timer? _avatarHoverTimer;

  void _onAvatarHover(ChatMessage message, Rect rect) {
    if (kIsWeb ||
        (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux)) {
      return;
    }
    _avatarHoverTimer?.cancel();
    _avatarHoverTimer = Timer(const Duration(milliseconds: 250), () {
      final sender = <String, dynamic>{...message.senderSessionUnit};
      sender.putIfAbsent(
        'id',
        () => message.senderSessionUnitId ?? message.sessionUnitId,
      );
      if (sender['owner'] == null) {
        sender['owner'] = <String, dynamic>{
          'displayName': message.senderName,
          if (message.senderAvatarUrl != null)
            'thumbnail': message.senderAvatarUrl,
        };
      }
      final member = ChatMember.fromJson(sender);
      final subject = ProfileSubject.member(member);
      ref
          .read(windowServiceProvider)
          .showProfileCardAt(subjectData: subject.toMap(), localRect: rect);
    });
  }

  void _onAvatarLeave() {
    if (kIsWeb ||
        (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux)) {
      return;
    }
    _avatarHoverTimer?.cancel();
    // Native flyout tracking owns hover dismissal across both windows.
  }

  Future<void> _showSenderProfile(ChatMessage message) {
    final sender = <String, dynamic>{...message.senderSessionUnit};
    sender.putIfAbsent(
      'id',
      () => message.senderSessionUnitId ?? message.sessionUnitId,
    );
    if (sender['owner'] == null) {
      sender['owner'] = <String, dynamic>{
        'displayName': message.senderName,
        if (message.senderAvatarUrl != null)
          'thumbnail': message.senderAvatarUrl,
      };
    }
    return showMemberProfileSheet(context, ChatMember.fromJson(sender));
  }

  Future<void> _showSessionUnitProfile(
    String sessionUnitId,
    String displayName,
  ) {
    return showMemberProfileSheet(
      context,
      ChatMember.fromJson(<String, dynamic>{
        'id': sessionUnitId,
        'displayName': displayName,
        'owner': <String, dynamic>{'displayName': displayName},
      }),
    );
  }

  Future<void> _handleAppLinkTap(MessageTagNode node) async {
    final id = (node.value ?? node.params?['id'] ?? '').trim();
    if (id.isEmpty) return;
    if (node.route == 'announcement') {
      try {
        final api = ref.read(announcementApiProvider);
        final detail = await api.getDetail(id, sessionUnitId: widget.sessionUnitId);
        if (!mounted) return;
        if (detail == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('公告不存在或已被删除')),
          );
          return;
        }
        await AnnouncementDetailDialog.show(
          context,
          announcement: detail,
          sessionUnitId: widget.sessionUnitId,
          sessionTitle: controller.title,
        );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('加载公告详情失败: $e')),
        );
      }
      return;
    }
    if (node.route == 'session-unit') {
      await _showSessionUnitProfile(id, node.text);
    }
  }

  void _openHalfScreenHistory() {
    HalfScreenChatSheet.show(
      context: context,
      sessionUnitId: widget.sessionUnitId,
      ownerId: widget.ownerId,
      title: controller.title,
      isHistoryMode: true,
    );
  }

  Future<void> _openTransferSheet() async {
    final friend = controller.friend;
    final shopKeeperId = friend?.transferShopKeeperId;
    if (friend == null || shopKeeperId == null) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('客服身份信息尚未加载完成，请稍后重试。')));
      }
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final transfer = CallCenterController(
      repository: ref.read(callCenterRepositoryProvider),
      shopKeeperId: shopKeeperId,
      sourceOwnerId: friend.ownerId,
      sessionUnitId: widget.sessionUnitId,
    )..initialize();
    final transferred = await showHalfPageSheet<bool>(
      context: context,
      options: const HalfPageSheetOptions(heightFactor: .62),
      builder: (_) => ChatTransferSheet(controller: transfer),
    );
    transfer.dispose();
    if (transferred == true && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('转接成功')));
    }
  }

  Future<void> _deleteSelectedMessages() =>
      _runMessageAction(controller.deleteSelectedMessages, success: '已删除所选消息');

  Future<void> _recallMessage(ChatMessage message) async {
    if (!_recallingMessageIds.add(message.localId)) return;
    final dismissLoading = showLoadingToast('正在撤回消息…');
    try {
      await controller.rollbackMessage(message);
      dismissLoading();
      showSuccessToast('消息已撤回');
    } catch (error) {
      dismissLoading();
      final detail =
          error is ApiException
              ? error.message
              : formatDeliveryErrorMessage('$error');
      showErrorToast('撤回失败：$detail');
    } finally {
      _recallingMessageIds.remove(message.localId);
    }
  }

  Future<void> _runMessageAction(
    Future<void> Function() action, {
    required String success,
  }) async {
    try {
      await action();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(success)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('操作失败：$error')));
      }
    }
  }

  Future<void> _showForwardTargets(ChatMessage message) async {
    final targets = await controller.loadForwardTargets();
    if (!mounted) return;
    if (targets.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('没有可转发的会话')));
      return;
    }
    final selectedSessions = await ForwardTargetPicker.pickTargets(
      context: context,
      sessions: targets,
      title: '选择转发目标',
      subtitle: '逐条转发（支持多选，最多 9 个）',
      multiple: true,
      maxCount: 9,
      minCount: 1,
    );
    if (selectedSessions == null || selectedSessions.isEmpty) return;

    for (final target in selectedSessions) {
      await _runMessageAction(
        () => controller.forwardMessage(message, target.id),
        success: '已转发至 ${target.title}',
      );
    }
  }

  Future<void> _showMergeForwardTargets() async {
    final count = controller.selectedLocalIds.length;
    if (count == 0) return;
    final targets = await controller.loadForwardTargets();
    if (!mounted) return;
    if (targets.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('没有可转发的会话')));
      return;
    }
    final selectedSessions = await ForwardTargetPicker.pickTargets(
      context: context,
      sessions: targets,
      title: '合并转发',
      subtitle: '将 $count 条消息作为一张聊天记录发送',
      multiple: false,
    );
    if (selectedSessions == null || selectedSessions.isEmpty) return;

    final target = selectedSessions.first;
    await _runMessageAction(
      () => controller.forwardSelectedAsHistory(target.id),
      success: '已合并转发 $count 条消息至 ${target.title}',
    );
  }

  Future<void> _scrollToQuoted(ChatMessage message) async {
    final id = message.quoteMessageId;
    if (id == null) return;
    for (var attempt = 0; attempt < 10; attempt++) {
      final index = controller.messages.indexWhere(
        (item) => item.serverId == id,
      );
      if (index >= 0) {
        final target = controller.messages[index];
        var targetContext = _messageKeys[target.localId]?.currentContext;
        if (targetContext == null && _scrollController.hasClients) {
          // The list only builds visible children. This estimate merely brings
          // the target into the build range; the final placement below always
          // uses the rendered child and therefore does not assume a fixed row
          // height.
          final estimate = (index * 92.0).clamp(
            0.0,
            _scrollController.position.maxScrollExtent,
          );
          _scrollController.jumpTo(estimate);
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted) return;
          targetContext = _messageKeys[target.localId]?.currentContext;
        }
        if (targetContext != null && targetContext.mounted) {
          await Scrollable.ensureVisible(
            targetContext,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            alignment: .35,
          );
          _quoteHighlightTimer?.cancel();
          if (mounted) {
            setState(() => _highlightedMessageLocalId = target.localId);
          }
          _quoteHighlightTimer = Timer(const Duration(milliseconds: 1300), () {
            if (mounted) setState(() => _highlightedMessageLocalId = null);
          });
          return;
        }
      }
      if (!controller.hasMore) break;
      await controller.loadMore();
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('引用消息已不在可加载的历史范围内')));
    }
  }
}
