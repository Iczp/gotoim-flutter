import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/app_navigation.dart';
import '../../../app/application_providers.dart';
import '../../../core/realtime/signalr_gateway.dart';
import '../../../core/notifications/local_notification_contract.dart';
import '../../auth/application/auth_controller.dart';
import '../../chat_settings/data/datasources/chat_member_api.dart';
import '../../session/application/session_list_controller.dart';
import '../data/call_api.dart';
import '../data/call_models.dart';
import 'call_room_page.dart';
import 'call_prototype_widgets.dart';

final callHostKey = GlobalKey<CallHostState>();

class CallHost extends ConsumerStatefulWidget {
  const CallHost({super.key});

  @override
  ConsumerState<CallHost> createState() => CallHostState();
}

typedef _Invitation = ({
  String id,
  String unitId,
  String name,
  String? avatar,
  int round,
  bool group,
  bool video,
  int? expires,
});

class CallHostState extends ConsumerState<CallHost> {
  static const _incomingNotificationId = 5311;
  static const _callAlertChannel = MethodChannel('com.gotoim.call_pip');
  StreamSubscription<SignalRAppEvent>? _events;
  _Invitation? _invite;
  Timer? _expiry;
  final _dismissed = <String>{};
  OverlayEntry? _room;
  VoidCallback? _dismissRoom;
  bool _answering = false;
  int _revision = 0;
  bool get busy => _room != null || _answering || _invite != null;

  @override
  void initState() {
    super.initState();
    _events = ref.read(signalRGatewayProvider).events.listen(_onEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_recover()));
  }

  void _onEvent(SignalRAppEvent event) {
    if (!mounted ||
        ref.read(authControllerProvider).status != AuthStatus.authenticated)
      return;
    if (event is SignalRConnectionEvent &&
        event.state == SignalRConnectionState.connected) {
      unawaited(_recover());
    }
    if (event is! SignalRCommandEvent || event.payload is! Map) return;
    final payload = event.payload as Map;
    if (event.command == SignalRCommand.callInvited) {
      final targets = payload['targetUnitIds'];
      if (targets is! List) return;
      for (final scope in event.scopes.whereType<Map>()) {
        final unit = scope['sessionUnitId']?.toString();
        if (unit != null && targets.contains(unit)) {
          _show(payload, unit);
          break;
        }
      }
      return;
    }
    final ended = _endedId(event);
    if (ended != null) _remember(ended);
    if (event.command == SignalRCommand.callHandled) {
      final id = payload['callId']?.toString().toLowerCase();
      final round = payload['inviteRound'];
      if (id != null && round is int) _remember('$id:$round');
    }
    final invite = _invite;
    if (invite != null &&
        (ended == invite.id ||
            _dismissed.contains('${invite.id}:${invite.round}'))) {
      _clear();
    }
  }

  String? _endedId(SignalRCommandEvent event) {
    final payload = event.payload;
    if (payload is! Map) return null;
    if (event.command == SignalRCommand.callEnded ||
        event.command == SignalRCommand.callCanceled) {
      return payload['callId']?.toString().toLowerCase();
    }
    final message = payload['message'];
    if (event.command == SignalRCommand.messageCreated &&
        message is Map &&
        message['messageType'].toString() == '20' &&
        message['content'] is Map) {
      final content = message['content'] as Map;
      return (content['callId'] ?? content['CallId'])?.toString().toLowerCase();
    }
    return null;
  }

  void _remember(String key) {
    _dismissed.add(key);
    if (_dismissed.length > 128) _dismissed.remove(_dismissed.first);
    _revision++;
  }

  void _clear() {
    final invite = _invite;
    if (invite == null) return;
    _remember('${invite.id}:${invite.round}');
    _expiry?.cancel();
    unawaited(_stopIncomingAlert());
    unawaited(_cancelIncomingNotification());
    setState(() => _invite = null);
  }

  Future<void> _cancelIncomingNotification() async {
    try {
      await ref
          .read(localNotificationServiceProvider)
          .cancel(_incomingNotificationId);
    } catch (_) {
      // Notification failures must not block call state changes.
    }
  }

  void _show(Map payload, String unit) {
    final id = payload['callId']?.toString().toLowerCase();
    final round = payload['inviteRound'];
    final expires = (payload['expireAt'] as num?)?.toInt();
    final previous = _invite;
    if (previous?.expires != null &&
        previous!.expires! <= DateTime.now().millisecondsSinceEpoch) {
      _clear();
    }
    if (busy ||
        id == null ||
        round is! int ||
        _dismissed.contains(id) ||
        _dismissed.contains('$id:$round') ||
        (expires != null && expires <= DateTime.now().millisecondsSinceEpoch)) {
      debugPrint(
        '[RTC] incoming invitation ignored: busy=$busy expired=${expires != null && expires <= DateTime.now().millisecondsSinceEpoch}',
      );
      return;
    }
    final callerName = payload['initiatorName']?.toString().trim() ?? '';
    var callerAvatar =
        (payload['initiatorAvatar'] ??
                payload['initiatorPortrait'] ??
                payload['avatar'] ??
                payload['portrait'] ??
                payload['thumbnail'])
            ?.toString()
            .trim();
    if (callerAvatar == null || callerAvatar.isEmpty) {
      final sessions = ref.read(sessionListControllerProvider).sessions;
      for (final s in sessions) {
        if (s.id == unit || (callerName.isNotEmpty && s.title == callerName)) {
          if (s.avatarUrl?.isNotEmpty == true) {
            callerAvatar = s.avatarUrl;
            break;
          }
        }
      }
    }
    final invite = (
      id: id,
      unitId: unit,
      round: round,
      name: callerName,
      avatar: callerAvatar,
      group: payload['callMode'] == 2,
      video: payload['mediaType'] == 2,
      expires: expires,
    );
    _revision++;
    setState(() => _invite = invite);
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      unawaited(_showIncomingNotification(invite));
    }
    unawaited(_startIncomingAlert());
    if (expires != null) {
      _expiry = Timer(
        Duration(milliseconds: expires - DateTime.now().millisecondsSinceEpoch),
        () {
          if (mounted && _invite == invite) _clear();
        },
      );
    }
  }

  Future<void> _startIncomingAlert() async {
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        await _callAlertChannel.invokeMethod<void>('startIncomingAlert');
      } else {
        await SystemSound.play(SystemSoundType.alert);
        await HapticFeedback.vibrate();
      }
    } on PlatformException catch (error) {
      debugPrint('[RTC] incoming alert failed: ${error.code}');
    } on MissingPluginException {
      await SystemSound.play(SystemSoundType.alert);
    }
  }

  Future<void> _stopIncomingAlert() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _callAlertChannel.invokeMethod<void>('stopIncomingAlert');
    } on PlatformException catch (error) {
      debugPrint('[RTC] stop incoming alert failed: ${error.code}');
    } on MissingPluginException {
      // Older native builds do not have the alert channel yet.
    }
  }

  Future<void> _showIncomingNotification(_Invitation invite) async {
    final notifications = ref.read(localNotificationServiceProvider);
    try {
      final result = await notifications.show(
        LocalNotificationRequest(
          id: _incomingNotificationId,
          channelId: 'incoming_calls',
          channelName: '音视频来电',
          title: '音视频来电',
          body: '${invite.name} 邀请你通话',
        ),
      );
      if (result.status != LocalNotificationDispatchStatus.shown) {
        debugPrint(
          '[RTC] incoming notification unavailable: ${result.status.name}',
        );
      }
      if (!mounted || _invite != invite)
        await notifications.cancel(_incomingNotificationId);
    } catch (error) {
      debugPrint('[RTC] incoming notification failed: ${error.runtimeType}');
      // The in-app invitation remains available if notifications are disabled.
    }
  }

  Future<void> _recover() async {
    if (!mounted ||
        _room != null ||
        _answering ||
        ref.read(authControllerProvider).status != AuthStatus.authenticated)
      return;
    final revision = _revision;
    try {
      final snapshot = await ref.read(callApiProvider).active();
      if (!mounted ||
          revision != _revision ||
          ref.read(authControllerProvider).status != AuthStatus.authenticated)
        return;
      final calls = snapshot['incomingCalls'];
      if (calls is! List) return;
      final current = _invite;
      if (current != null) {
        if (!calls.whereType<Map>().any(
          (row) =>
              row['callId']?.toString().toLowerCase() == current.id &&
              row['inviteRound'] == current.round &&
              row['mySessionUnitId'] == current.unitId,
        ))
          _clear();
        return;
      }
      for (final row in calls.whereType<Map>()) {
        final unit = row['mySessionUnitId']?.toString();
        if (unit != null && unit.isNotEmpty) _show(row, unit);
      }
    } catch (_) {
      // A realtime invite or the next reconnect can recover the banner.
    }
  }

  Future<void> _respond(bool accept, {bool audioOnly = false}) async {
    final invite = _invite;
    if (invite == null || _answering) return;
    setState(() => _answering = true);
    final api = ref.read(callApiProvider);
    final requestId = DateTime.now().microsecondsSinceEpoch.toString();
    try {
      if (accept) {
        final result = await api.accept(
          requestId: requestId,
          callId: invite.id,
          sessionUnitId: invite.unitId,
          inviteRound: invite.round,
        );
        if (!mounted ||
            _dismissed.contains(invite.id) ||
            ref.read(authControllerProvider).status != AuthStatus.authenticated)
          return;
        _clear();
        unawaited(
          openRoom(
            result,
            invite.unitId,
            invite.name.isEmpty ? '来电' : invite.name,
            invite.avatar,
            audioOnly: audioOnly,
          ),
        );
      } else {
        await api.reject(
          requestId: requestId,
          callId: invite.id,
          sessionUnitId: invite.unitId,
          inviteRound: invite.round,
        );
        if (mounted) _clear();
      }
    } catch (error) {
      debugPrint(
        '[RTC] incoming response failed callId=${invite.id} type=${error.runtimeType}',
      );
      if (mounted) {
        rootScaffoldMessengerKey.currentState?.showSnackBar(
          const SnackBar(content: Text('处理来电失败，正在同步通话状态')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _answering = false);
        unawaited(_recover());
      }
    }
  }

  Future<void> startCall({
    required String sessionUnitId,
    required bool video,
    String? peerName,
    String? peerAvatarUrl,
  }) async {
    if (!mounted || busy || sessionUnitId.isEmpty) return;
    setState(() => _answering = true);
    try {
      final result = await ref
          .read(callApiProvider)
          .invite(
            requestId: DateTime.now().microsecondsSinceEpoch.toString(),
            sessionId: sessionUnitId,
            senderSessionUnitId: sessionUnitId,
            mediaType: video ? 2 : 1,
            callMode: 1,
            targetSessionUnitIds: const <String>[],
          );
      if (!mounted) return;
      unawaited(
        openRoom(
          result,
          sessionUnitId,
          (peerName == null || peerName.isEmpty) ? '对方' : peerName,
          peerAvatarUrl,
          audioOnly: !video,
        ),
      );
    } catch (error) {
      debugPrint('[RTC] startCall failed type=${error.runtimeType}');
      if (mounted) {
        rootScaffoldMessengerKey.currentState?.showSnackBar(
          const SnackBar(content: Text('发起通话失败，请稍后重试')),
        );
      }
    } finally {
      if (mounted) setState(() => _answering = false);
    }
  }

  Future<void> openRoom(
    CallJoinResultDto result,
    String unit,
    String name,
    String? avatar, {
    bool replace = false,
    bool audioOnly = false,
  }) async {
    final navigator = rootNavigatorKey.currentState;
    final overlay = navigator?.overlay;
    if (!mounted || _room != null || navigator == null || overlay == null)
      return;
    final api = ref.read(callApiProvider);
    final requestId = DateTime.now().microsecondsSinceEpoch.toString();
    final ended = ref
        .read(signalRGatewayProvider)
        .events
        .where(
          (event) =>
              event is SignalRCommandEvent &&
              _endedId(event) == result.callId.toLowerCase(),
        );
    final recordingUpdates = ref
        .read(signalRGatewayProvider)
        .events
        .where((event) => event is SignalRCommandEvent)
        .cast<SignalRCommandEvent>()
        .where(
          (event) =>
              event.command == SignalRCommand.callRecordingChanged &&
              event.payload is Map &&
              (event.payload as Map)['callId']?.toString().toLowerCase() ==
                  result.callId.toLowerCase() &&
              event.scopes.whereType<Map>().any(
                (scope) => scope['sessionUnitId']?.toString() == unit,
              ),
        )
        .map(
          (event) => CallHeartbeatResultDto.fromJson(
            Map<String, dynamic>.from(event.payload as Map),
          ),
        );
    final closed = Completer<void>();
    late final OverlayEntry entry;
    void dismiss() {
      if (_room != entry) return;
      _room = null;
      _dismissRoom = null;
      entry.remove();
      entry.dispose();
      closed.complete();
    }

    entry = OverlayEntry(
      builder: (_) => CallRoomPage(
        joinResult: result,
        audioOnly: audioOnly,
        peerName: name,
        peerAvatarUrl: avatar,
        ended: ended,
        recordingUpdates: recordingUpdates,
        onHangup: () => api.hangup(
          requestId: requestId,
          callId: result.callId,
          sessionUnitId: unit,
        ),
        heartbeat: () =>
            api.heartbeat(callId: result.callId, sessionUnitId: unit),
        refreshCredentials: () =>
            api.refreshToken(callId: result.callId, sessionUnitId: unit),
        onRecordingConsent: (epoch, notice, request, decision) =>
            api.setRecordingConsent(
              callId: result.callId,
              sessionUnitId: unit,
              roomEpoch: epoch,
              noticeVersion: notice,
              requestId: request,
              decision: decision,
            ),
        onInviteMore: result.callMode != 2
            ? null
            : (context) async {
                final targets = await pickGroupCallMembers(context, ref, unit);
                if (!context.mounted || targets == null || targets.isEmpty)
                  return false;
                await api.invite(
                  requestId: DateTime.now().microsecondsSinceEpoch.toString(),
                  sessionId: result.sessionId,
                  senderSessionUnitId: unit,
                  callMode: 2,
                  mediaType: result.mediaType,
                  targetSessionUnitIds: targets,
                  callId: result.callId,
                );
                return true;
              },
        onClose: dismiss,
      ),
    );
    if (replace) navigator.pop();
    _clear();
    _room = entry;
    _dismissRoom = dismiss;
    overlay.insert(entry);
    await closed.future;
  }

  @override
  void dispose() {
    _expiry?.cancel();
    unawaited(_stopIncomingAlert());
    unawaited(_events?.cancel());
    _dismissRoom?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authControllerProvider, (previous, next) {
      if (next.status == AuthStatus.authenticated) {
        unawaited(_recover());
      } else {
        _clear();
        _dismissed.clear();
        _revision++;
        _dismissRoom?.call();
      }
    });
    final invite = _invite;
    if (invite == null) return const SizedBox.shrink();
    final name = invite.name.isEmpty ? '联系人' : invite.name;
    final kind = invite.video ? '视频通话' : '语音通话';
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: IncomingCallToast(
                name: name,
                avatarUrl: invite.avatar,
                subtitle: '$name 发起${invite.group ? '群' : ''}$kind',
                video: invite.video,
                onReject: _answering ? null : () => _respond(false),
                onAnswer: _answering ? null : () => _respond(true),
                onAudioOnly: _answering
                    ? null
                    : () => _respond(true, audioOnly: true),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<List<String>?> pickGroupCallMembers(
  BuildContext context,
  WidgetRef ref,
  String unitId,
) async {
  final page = await ChatMemberApi(
    ref.read(apiClientProvider),
  ).getMembers(sessionUnitId: unitId, limit: 50);
  if (!context.mounted) return null;
  final candidates = page.items
      .where((member) => member.id.isNotEmpty && member.id != unitId)
      .toList();
  final selected = <String>{};
  return showDialog<List<String>>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (_, update) => AlertDialog(
        title: const Text('邀请群成员通话'),
        content: SizedBox(
          width: 340,
          height: 340,
          child: candidates.isEmpty
              ? const Center(child: Text('没有可邀请的成员'))
              : ListView.builder(
                  itemCount: candidates.length,
                  itemBuilder: (_, index) {
                    final member = candidates[index];
                    final checked = selected.contains(member.id);
                    return CheckboxListTile(
                      title: Text(member.name),
                      value: checked,
                      onChanged: checked || selected.length < 15
                          ? (value) => update(() {
                              if (value == true) {
                                selected.add(member.id);
                              } else {
                                selected.remove(member.id);
                              }
                            })
                          : null,
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: selected.isEmpty
                ? null
                : () => Navigator.pop(dialogContext, selected.toList()),
            child: Text('邀请 ${selected.length}/15'),
          ),
        ],
      ),
    ),
  );
}
