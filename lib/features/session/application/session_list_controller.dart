import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../../app/application_providers.dart';
import '../../../core/device/client_device_context.dart';
import '../../../core/config/app_environment.dart';
import '../../../core/realtime/signalr_gateway.dart';
import '../../auth/application/auth_controller.dart';
import '../../chat/application/ai_stream_change_bus.dart';
import 'friend_presence_store.dart';
import '../data/datasources/ai_api.dart';
import '../data/datasources/session_dao.dart';
import '../data/datasources/session_unit_api.dart';
import '../data/models/chat_object_type.dart';
import '../data/models/chat_owner.dart';
import '../data/models/session_summary.dart';
import '../data/models/logged_in_device.dart';
import '../data/repositories/session_repository.dart';
import '../data/session_change_bus.dart';

/// 会话列表顶部分类 Tab 枚举（与桌面端 Electron 对齐）。
enum SessionTabKey {
  all,
  direct,
  room,
  square,
  subscription,
  official,
  robot,
  customer,
}

/// Flag to control printing of [SessionScrollTrace] logs. Defaults to false.
bool enableSessionScrollTrace = false;

/// Prints [SessionScrollTrace] logs when [enableSessionScrollTrace] is true.
void sessionScrollTrace(String message) {
  if (enableSessionScrollTrace) {
    debugPrint('[SessionScrollTrace] $message');
  }
}

final sessionRepositoryProvider = Provider<SessionRepository>(
  (ref) => SessionRepository(
    api: SessionUnitApi(
      ref.watch(apiClientProvider),
      environment: ref.watch(appEnvironmentProvider),
    ),
    aiApi: AiApi(ref.watch(apiClientProvider)),
    dao: SessionDao(ref.watch(unifiedDatabaseProvider)),
    changeBus: ref.watch(sessionChangeBusProvider),
  ),
);

final sessionListControllerProvider =
    ChangeNotifierProvider<SessionListController>(
      (ref) => SessionListController(
        ref.watch(sessionRepositoryProvider),
        ref.watch(signalRGatewayProvider),
        ref.watch(clientDeviceContextProvider),
        ref.watch(sessionChangeBusProvider),
        ref.watch(aiStreamChangeBusProvider),
        ref.read(friendPresenceStoreProvider),
      ),
    );

// 账号切换时重置 session 层 Provider，确保新账号加载干净数据。
// 调用 [ensureSessionInvalidatorRegistered] 一次即可完成注册（通常在 bootstrap 中调用）。
bool _sessionInvalidatorRegistered = false;

void ensureSessionInvalidatorRegistered() {
  if (_sessionInvalidatorRegistered) return;
  _sessionInvalidatorRegistered = true;
  registerAccountChangedCallback((ref) {
    ref.invalidate(sessionListControllerProvider);
    ref.invalidate(sessionRepositoryProvider);
  });
}

class SessionListController extends ChangeNotifier {
  SessionListController(
    this._repository,
    this._signalRGateway,
    this._deviceContext,
    this._changeBus,
    this._aiStreamChangeBus,
    this._friendPresenceStore,
  ) : _connectionState = _signalRGateway.connectionState {
    _signalSubscription = _signalRGateway.events.listen((event) {
      if (event is SignalRConnectionEvent) {
        final wasConnected =
            _connectionState == SignalRConnectionState.connected;
        _connectionState = event.state;
        if (event.state != SignalRConnectionState.connected) {
          _onlineDevices = const [];
        }
        notifyListeners();
        if (!wasConnected && event.state == SignalRConnectionState.connected) {
          refreshVisibleAiRuns();
          _scheduleOnlineDevicesReload();
        }
      } else if (event is SignalRCommandEvent &&
          (event.command == SignalRCommand.onlineMe ||
              event.command == SignalRCommand.offlineMe)) {
        _scheduleOnlineDevicesReload();
      } else if (event is SignalRCommandEvent &&
          _shouldSyncForCommand(event.command)) {
        if (event.command == SignalRCommand.messageCreated ||
            event.command == SignalRCommand.messageForwarded) {
          _applyOptimisticOtherOwnerBadges(event);
        }
        // Session/message changes are pulled once by RealtimeSyncCoordinator and
        // propagated through SessionChangeBus; avoid duplicating /changes calls here.
        if (event.command == SignalRCommand.messageBadgeUpdated) {
          _scheduleOverviewRefresh();
        }
      }
    });
    _changeSubscription = _changeBus.events.listen((event) {
      if (event.ownerId == _currentOwner?.id) {
        _scheduleLocalReload();
      } else {
        _scheduleOverviewRefresh();
      }
    });
    _friendPresenceStore.addListener(_syncOnlineDevicesFromPresence);
    _syncAiRunsFromBus();
    _aiStreamSubscription = _aiStreamChangeBus.events.listen((event) {
      _aiEventRevision++;
      var changed = false;
      switch (event.kind) {
        case AiStreamEventKind.started:
        case AiStreamEventKind.delta:
          final previous = _aiRunSessionById[event.runId];
          _aiRunSessionById[event.runId] = event.requesterSessionUnitId;
          changed = previous != event.requesterSessionUnitId;
        case AiStreamEventKind.completed:
        case AiStreamEventKind.failed:
          changed = _aiRunSessionById.remove(event.runId) != null;
      }
      // A delta changes the chat bubble, not the list indicator. Rebuilding
      // the entire list for every token causes visible scroll jank.
      if (changed) notifyListeners();
    });
  }
  static const pageSize = 50;
  static const int _minTabPageItems = 12;
  final SessionRepository _repository;
  final SignalRGateway _signalRGateway;
  final ClientDeviceContext _deviceContext;
  final SessionChangeBus _changeBus;
  final AiStreamChangeBus _aiStreamChangeBus;
  final FriendPresenceStore _friendPresenceStore;
  late final StreamSubscription<SignalRAppEvent> _signalSubscription;
  late final StreamSubscription<SessionChangeEvent> _changeSubscription;
  late final StreamSubscription<AiStreamEvent> _aiStreamSubscription;
  final Map<String, String> _aiRunSessionById = <String, String>{};
  final Set<String> _visibleAiSessionUnitIds = <String>{};
  Timer? _localReloadTimer;
  Timer? _remoteChangeTimer;
  Timer? _overviewRefreshTimer;
  Timer? _onlineDevicesReloadTimer;
  Timer? _aiRecoveryTimer;
  int _aiRecoveryRequestVersion = 0;
  int _aiEventRevision = 0;
  final List<SessionSummary> _sessions = [];
  List<ChatOwner> _owners = const [];
  ChatOwner? _currentOwner;
  bool _isLoading = false;
  bool _isRefreshing = false;
  bool _remoteInitialized = false;
  bool _hasMore = true;
  int? _totalCount;
  Object? _error;
  List<LoggedInDevice> _devices = const [];
  bool _isLoadingDevices = false;
  List<LoggedInDevice> _onlineDevices = const [];
  bool _isLoadingOnlineDevices = false;
  late SignalRConnectionState _connectionState;
  int _focusUnreadRequest = 0;
  SessionTabKey _activeTab = SessionTabKey.all;
  int? _currentOwnerServerUnread;
  int? _currentOwnerServerImmersed;
  int _lastLoadedUnread = 0;
  int _lastLoadedImmersed = 0;

  List<SessionSummary> get sessions => List.unmodifiable(_sessions);
  SessionTabKey get activeTab => _activeTab;
  List<ChatOwner> get owners => _owners;
  ChatOwner? get currentOwner => _currentOwner;
  int? get currentOwnerId => _currentOwner?.id;
  bool get isLoading => _isLoading;
  bool get isRefreshing => _isRefreshing;
  bool get isRemoteInitialized => _remoteInitialized;
  bool get hasMore => _hasMore;
  int? get totalCount => _totalCount;
  Object? get error => _error;

  /// 按分类聚合未读数（严格遵循免打扰规则：免打扰会话不计入各分类角标）。
  Map<SessionTabKey, int> get tabUnreadCounts {
    final counts = <SessionTabKey, int>{
      for (final tab in SessionTabKey.values) tab: 0,
    };
    for (final s in _sessions) {
      if (s.isImmersed) continue;
      final unread = s.unreadCount;
      if (unread <= 0) continue;
      counts[SessionTabKey.all] = (counts[SessionTabKey.all] ?? 0) + unread;
      final ot = s.destinationObjectType;
      if (ot == ChatObjectTypeValues.personal ||
          ot == ChatObjectTypeValues.anonymous) {
        counts[SessionTabKey.direct] =
            (counts[SessionTabKey.direct] ?? 0) + unread;
      } else if (ot == ChatObjectTypeValues.room) {
        counts[SessionTabKey.room] = (counts[SessionTabKey.room] ?? 0) + unread;
      } else if (ot == ChatObjectTypeValues.square) {
        counts[SessionTabKey.square] =
            (counts[SessionTabKey.square] ?? 0) + unread;
      } else if (ot == ChatObjectTypeValues.subscription) {
        counts[SessionTabKey.subscription] =
            (counts[SessionTabKey.subscription] ?? 0) + unread;
      } else if (ot == ChatObjectTypeValues.official) {
        counts[SessionTabKey.official] =
            (counts[SessionTabKey.official] ?? 0) + unread;
      } else if (ot == ChatObjectTypeValues.robot) {
        counts[SessionTabKey.robot] =
            (counts[SessionTabKey.robot] ?? 0) + unread;
      } else if (ot == ChatObjectTypeValues.customer ||
          ot == ChatObjectTypeValues.shopWaiter ||
          ot == ChatObjectTypeValues.shopKeeper) {
        counts[SessionTabKey.customer] =
            (counts[SessionTabKey.customer] ?? 0) + unread;
      }
    }
    return counts;
  }

  /// 当前激活分类 Tab 过滤后的会话列表。
  List<SessionSummary> get tabFilteredSessions {
    if (_activeTab == SessionTabKey.all) return sessions;
    return _sessions.where((s) => _matchesTab(s, _activeTab)).toList(
      growable: false,
    );
  }

  bool _matchesTab(SessionSummary s, SessionTabKey tab) {
    final ot = s.destinationObjectType;
    return switch (tab) {
      SessionTabKey.all => true,
      SessionTabKey.direct =>
        ot == ChatObjectTypeValues.personal ||
            ot == ChatObjectTypeValues.anonymous,
      SessionTabKey.room => ot == ChatObjectTypeValues.room,
      SessionTabKey.square => ot == ChatObjectTypeValues.square,
      SessionTabKey.subscription => ot == ChatObjectTypeValues.subscription,
      SessionTabKey.official => ot == ChatObjectTypeValues.official,
      SessionTabKey.robot => ot == ChatObjectTypeValues.robot,
      SessionTabKey.customer =>
        ot == ChatObjectTypeValues.customer ||
            ot == ChatObjectTypeValues.shopWaiter ||
            ot == ChatObjectTypeValues.shopKeeper,
    };
  }

  /// 切换当前激活分类 Tab；若筛选结果不足一页且仍有更多数据，自动触发分页补充。
  void setSessionTab(SessionTabKey tab) {
    if (_activeTab == tab) return;
    _activeTab = tab;
    notifyListeners();
    _ensureTabFilledIfNeeded();
  }

  void _ensureTabFilledIfNeeded() {
    if (_activeTab == SessionTabKey.all) return;
    if (tabFilteredSessions.length >= _minTabPageItems) return;
    if (!_hasMore || _isLoading || _error != null || _currentOwner == null) {
      return;
    }
    Future<void>.microtask(() {
      if (_activeTab != SessionTabKey.all &&
          tabFilteredSessions.length < _minTabPageItems &&
          _hasMore &&
          !_isLoading &&
          _error == null &&
          _currentOwner != null) {
        unawaited(loadNextPage());
      }
    });
  }
  List<LoggedInDevice> get devices => _devices;
  List<LoggedInDevice> get onlineDevices => _onlineDevices;
  String get currentDeviceId => _deviceContext.deviceId;
  String get currentDeviceLabel => [
    _deviceContext.deviceType,
    _deviceContext.brand,
    _deviceContext.model,
  ].where((value) => value.isNotEmpty).join(' · ');
  bool get isLoadingDevices => _isLoadingDevices;
  bool get isLoadingOnlineDevices => _isLoadingOnlineDevices;
  SessionRealtimeStatus get connectionState => switch (_connectionState) {
    SignalRConnectionState.disconnected => SessionRealtimeStatus.disconnected,
    SignalRConnectionState.connecting => SessionRealtimeStatus.connecting,
    SignalRConnectionState.connected => SessionRealtimeStatus.connected,
    SignalRConnectionState.reconnecting => SessionRealtimeStatus.reconnecting,
    SignalRConnectionState.disconnecting => SessionRealtimeStatus.disconnecting,
  };
  bool get isSignalRConnected =>
      _connectionState == SignalRConnectionState.connected;
  int get focusUnreadRequest => _focusUnreadRequest;

  int get _loadedSessionsUnreadCount => _sessions
      .where((s) => !s.isImmersed)
      .fold(0, (sum, s) => sum + s.unreadCount);

  int get _loadedSessionsImmersedCount => _sessions
      .where((s) => s.isImmersed)
      .fold(0, (sum, s) => sum + s.unreadCount);

  /// 当前身份的未读总数：以服务端 Overview 为校对基线，日常变更由本地增量 delta 即时维护。
  int get currentOwnerUnreadCount =>
      _currentOwnerServerUnread ?? _loadedSessionsUnreadCount;

  /// 当前身份的免打扰未读总数。
  int get currentOwnerImmersedCount =>
      _currentOwnerServerImmersed ?? _loadedSessionsImmersedCount;

  /// 所有身份未读总和，用于系统托盘与全局快捷唤起。
  /// 当前身份使用当前身份实时未读数，其他身份使用服务端 Overview + 跨身份乐观增量。
  int get totalUnreadCount {
    final currentId = _currentOwner?.id;
    var total = 0;
    for (final owner in _owners) {
      if (owner.id == currentId) {
        total += currentOwnerUnreadCount;
      } else {
        total += owner.unreadCount;
      }
    }
    if (_owners.isEmpty) {
      total = currentOwnerUnreadCount;
    }
    return total;
  }

  /// 非当前身份的未读总和，用于消息页顶部身份下拉图标角标数字。
  int get otherUnreadCount => _owners
      .where((o) => o.id != _currentOwner?.id)
      .fold(0, (sum, o) => sum + o.unreadCount);

  /// 非当前身份的免打扰未读总和，用于消息页顶部身份下拉图标小红点。
  int get otherImmersedCount => _owners
      .where((o) => o.id != _currentOwner?.id)
      .fold(0, (sum, o) => sum + o.immersedCount);

  bool isAiRunning(String sessionUnitId) =>
      _aiRunSessionById.values.any((id) => id == sessionUnitId);

  /// Receives actual rendered rows from the virtual list. Calls are coalesced
  /// while scrolling, rather than being made from every item build.
  void updateVisibleAiSessions(
    Iterable<String> sessionUnitIds, {
    bool force = false,
  }) {
    final visible =
        sessionUnitIds.where((id) => id.isNotEmpty).toSet().take(30).toSet();
    if (!force && setEquals(visible, _visibleAiSessionUnitIds)) return;
    _visibleAiSessionUnitIds
      ..clear()
      ..addAll(visible);
    _aiRecoveryTimer?.cancel();
    if (visible.isEmpty) return;
    _aiRecoveryTimer = Timer(
      const Duration(milliseconds: 180),
      () => unawaited(_recoverVisibleAiRuns(visible)),
    );
  }

  void refreshVisibleAiRuns() =>
      updateVisibleAiSessions(_visibleAiSessionUnitIds, force: true);

  Future<void> _recoverVisibleAiRuns(Set<String> requestedIds) async {
    final requestVersion = ++_aiRecoveryRequestVersion;
    final eventRevision = _aiEventRevision;
    try {
      final records = await _repository.loadActiveAiRuns(requestedIds);
      if (requestVersion != _aiRecoveryRequestVersion) return;
      final recovered = records
          .map(AiStreamEvent.fromRecoveryPayload)
          .whereType<AiStreamEvent>()
          .toList(growable: false);

      // If SignalR changed while the request was in flight, do not let this
      // older snapshot clear a newly started indicator.
      var changed = false;
      if (_aiEventRevision == eventRevision) {
        final runIds = _aiRunSessionById.entries
            .where((entry) => requestedIds.contains(entry.value))
            .map((entry) => entry.key)
            .toList(growable: false);
        for (final runId in runIds) {
          changed = _aiRunSessionById.remove(runId) != null || changed;
        }
      }
      for (final event in recovered) {
        _aiStreamChangeBus.restore(event);
      }
      if (changed) notifyListeners();
    } catch (error) {
      // Offline list rendering stays usable; a later SignalR reconnect will
      // schedule another recovery request.
      debugPrint('[aiRunRecovery][visible] failed: $error');
    }
  }

  void _syncAiRunsFromBus() {
    _aiRunSessionById
      ..clear()
      ..addEntries(
        _aiStreamChangeBus.liveSnapshots.map(
          (snapshot) =>
              MapEntry(snapshot.runId, snapshot.requesterSessionUnitId),
        ),
      );
  }

  Future<void> requestFocusUnread() async {
    if (tabFilteredSessions.any((session) => session.unreadCount > 0)) {
      _focusUnreadRequest++;
      notifyListeners();
      return;
    }

    final ownerId = _currentOwner?.id;
    if (ownerId == null || currentOwnerUnreadCount <= 0) {
      return;
    }

    try {
      final unreadItems = await _repository.syncUnreadFriends(ownerId);
      if (unreadItems.isNotEmpty) {
        final byId = <String, SessionSummary>{
          for (final item in _sessions) item.id: item,
        };
        for (final item in unreadItems) {
          byId[item.id] = item;
        }
        _sessions
          ..clear()
          ..addAll(byId.values);
        _currentOwnerServerUnread = _loadedSessionsUnreadCount;
        if (tabFilteredSessions.any((session) => session.unreadCount > 0)) {
          _focusUnreadRequest++;
        }
        notifyListeners();
        return;
      }

      // 服务端 view=7 返回空：说明当前身份已无未读会话，校准残留角标为 0
      _currentOwnerServerUnread = _loadedSessionsUnreadCount;
      notifyListeners();
    } catch (error) {
      debugPrint(
        '[SessionListController][requestFocusUnread] fallback sync failed: $error',
      );
    }
  }

  Future<void> reconnectSignalR() => _signalRGateway.restart(fast: true);

  String? get signalRErrorDescription => _signalRGateway.lastErrorDescription;
  Object? get signalRLastError => _signalRGateway.lastError;
  String get signalRHubUrl => _signalRGateway.connectionInfo.hubUrl;
  SignalRGateway get signalRGateway => _signalRGateway;

  /// Loads Drift first, then fetches remote owners and the first friend page.
  /// A failed offline attempt deliberately remains retryable: callers can run
  /// this again after connectivity returns without recreating the controller.
  Future<void> initialize({bool forceRemote = false}) async {
    if (_isLoading || (_remoteInitialized && !forceRemote)) return;
    _isLoading = true;
    _error = null;
    notifyListeners();
    final savedOwnerId = await _repository.readCurrentOwnerId();
    try {
      _owners = await _repository.loadLocalOwners();
      if (_owners.isEmpty && savedOwnerId != null) {
        _owners = <ChatOwner>[
          ChatOwner(
            id: savedOwnerId,
            name: '聊天身份 $savedOwnerId',
            imageUrl: null,
            typeDescription: '',
          ),
        ];
      }
      if (_owners.isNotEmpty) {
        _currentOwner = _ownerById(savedOwnerId) ?? _owners.first;
        await _repository.saveCurrentOwnerId(_currentOwner!.id);
        final cached = await _repository.loadLocalFriends(
          ownerId: _currentOwner!.id,
          limit: pageSize,
        );
        _sessions
          ..clear()
          ..addAll(cached);
        _syncCurrentOwnerUnread();
        _hasMore = true;
        debugPrint(
          '[sessionInitialize][local] ownerId=${_currentOwner!.id} '
          'owners=${_owners.length} friends=${cached.length}',
        );
        notifyListeners();
      }

      final remoteOwners = await _repository.loadOwners();
      if (remoteOwners.isEmpty && _currentOwner == null) {
        throw StateError('当前账号没有可用的聊天对象');
      }
      if (remoteOwners.isNotEmpty) {
        final previousOwnerId = _currentOwner?.id;
        _owners = remoteOwners;
        _currentOwner =
            _ownerById(previousOwnerId) ??
            _ownerById(savedOwnerId) ??
            remoteOwners.first;
        await _repository.saveCurrentOwnerId(_currentOwner!.id);
        unawaited(_friendPresenceStore.activateOwner(_currentOwner!.id));
        await _loadNextPageInternal(reset: _sessions.isEmpty);
        _applyServerOverviewBaseline(
          unread: _currentOwner!.unreadCount,
          immersed: _currentOwner!.immersedCount,
        );
        _syncCurrentOwnerUnread();
        _remoteInitialized = true;
      }
      unawaited(loadDevices(silent: true));
      unawaited(loadOnlineDevices(silent: true));
    } catch (error) {
      // A cached identity is sufficient to render the identity drawer and an
      // empty (but usable) offline session list. Do not replace it with a
      // blocking error simply because this owner currently has no friends.
      if (_currentOwner == null) {
        _error = error;
      } else {
        debugPrint(
          '[sessionInitialize][remote-failed] keepLocalOwner='
          '${_currentOwner!.id} keepLocalFriends=${_sessions.length} '
          'error=$error',
        );
      }
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  ChatOwner? _ownerById(int? id) {
    if (id == null) return null;
    for (final owner in _owners) {
      if (owner.id == id) return owner;
    }
    return null;
  }

  Future<void> loadDevices({bool silent = false}) async {
    if (_isLoadingDevices) return;
    _isLoadingDevices = true;
    if (!silent) notifyListeners();
    try {
      final devices = await _repository.loadDevices();
      _devices = [...devices]..sort(
        (a, b) =>
            a.deviceId == _deviceContext.deviceId
                ? -1
                : b.deviceId == _deviceContext.deviceId
                ? 1
                : 0,
      );
    } catch (error) {
      debugPrint('Load login devices failed: $error');
    } finally {
      _isLoadingDevices = false;
      notifyListeners();
    }
  }

  Future<void> forceLogoutDevice(LoggedInDevice device) async {
    if (device.deviceId.isEmpty) throw StateError('该设备缺少设备标识，无法退出登录');
    await _repository.logoutDevice(
      appId: device.appId.isEmpty ? _deviceContext.appId : device.appId,
      deviceId: device.deviceId,
    );
    // Server acknowledgment is the logout result; presence refresh is eventually consistent.
    await Future.wait<void>([
      loadDevices(silent: true),
      loadOnlineDevices(silent: true),
    ]);
  }

  Future<void> loadOnlineDevices({
    bool silent = false,
    bool force = true,
  }) async {
    if (_isLoadingOnlineDevices) return;
    _isLoadingOnlineDevices = true;
    if (!silent) notifyListeners();
    try {
      await _friendPresenceStore.refresh(force: force);
      _syncOnlineDevicesFromPresence(notify: false);
    } catch (error) {
      debugPrint('Load online devices failed: $error');
    } finally {
      _isLoadingOnlineDevices = false;
      notifyListeners();
    }
  }

  void _syncOnlineDevicesFromPresence({bool notify = true}) {
    var next = _friendPresenceStore.currentOnlineDevices;
    if (next.isEmpty && _currentOwner?.id != null) {
      next = _friendPresenceStore.onlineDevicesForChatObjectId(
        _currentOwner!.id,
      );
    }
    if (next.isEmpty && isSignalRConnected) {
      next = [
        LoggedInDevice(
          appId: _deviceContext.appId,
          connectionId: _signalRGateway.connectionInfo.connectionId ?? '',
          deviceId: _deviceContext.deviceId,
          deviceType: _deviceContext.deviceType,
          brand: _deviceContext.brand,
          model: _deviceContext.model,
          updatedAt: DateTime.now(),
          groups: const [],
          ipAddress: '',
          host: '',
          browser: '',
          browserInfo: '',
          platform: _deviceContext.platform,
        ),
      ];
    }
    final unchanged =
        _onlineDevices.length == next.length &&
        _onlineDevices.map((item) => item.connectionId).join('|') ==
            next.map((item) => item.connectionId).join('|');
    if (unchanged) return;
    _onlineDevices = next;
    if (notify) notifyListeners();
  }

  @override
  void dispose() {
    _friendPresenceStore.removeListener(_syncOnlineDevicesFromPresence);
    _signalSubscription.cancel();
    _changeSubscription.cancel();
    _aiStreamSubscription.cancel();
    _localReloadTimer?.cancel();
    _remoteChangeTimer?.cancel();
    _overviewRefreshTimer?.cancel();
    _onlineDevicesReloadTimer?.cancel();
    _aiRecoveryTimer?.cancel();
    super.dispose();
  }

  void _scheduleOnlineDevicesReload() {
    _onlineDevicesReloadTimer?.cancel();
    _onlineDevicesReloadTimer = Timer(
      const Duration(milliseconds: 150),
      () => unawaited(loadOnlineDevices(silent: true, force: true)),
    );
  }

  bool _shouldSyncForCommand(SignalRCommand command) =>
      command == SignalRCommand.messageCreated ||
      command == SignalRCommand.messageForwarded ||
      command == SignalRCommand.messageUpdated ||
      command == SignalRCommand.messageBadgeUpdated ||
      command == SignalRCommand.messageRollbacked ||
      command == SignalRCommand.sessionUnitChanged;

  void _scheduleLocalReload() {
    _localReloadTimer?.cancel();
    _localReloadTimer = Timer(const Duration(milliseconds: 80), () async {
      final owner = _currentOwner;
      if (owner == null) return;
      final currentCount = _sessions.length;
      final targetLimit = currentCount < pageSize ? pageSize : currentCount;
      final local = await _repository.loadLocalFriends(
        ownerId: owner.id,
        limit: targetLimit,
      );
      final changed = !listEquals(_sessions, local);
      sessionScrollTrace(
        '🔄 _scheduleLocalReload | changed=$changed '
        'previousCount=${_sessions.length} newCount=${local.length}',
      );
      if (changed) {
        _mergeLocalSessions(local);
        _syncCurrentOwnerUnread();
        notifyListeners();
      }
    });
  }

  /// 记录服务端 Overview 返回的当前身份未读校对基线。
  void _applyServerOverviewBaseline({
    required int unread,
    required int immersed,
  }) {
    _currentOwnerServerUnread = unread < 0 ? 0 : unread;
    _currentOwnerServerImmersed = immersed < 0 ? 0 : immersed;
    _lastLoadedUnread = _loadedSessionsUnreadCount;
    _lastLoadedImmersed = _loadedSessionsImmersedCount;
  }

  /// 实时同步当前身份的未读数与免打扰未读数至 _owners 与 _currentOwner（本地增量 delta，不触发服务端请求）。
  void _syncCurrentOwnerUnread() {
    final loadedUnread = _loadedSessionsUnreadCount;
    final loadedImmersed = _loadedSessionsImmersedCount;

    if (_currentOwnerServerUnread != null) {
      final delta = loadedUnread - _lastLoadedUnread;
      final next = _currentOwnerServerUnread! + delta;
      _currentOwnerServerUnread = next < loadedUnread ? loadedUnread : next;
      if (_currentOwnerServerUnread! < 0) _currentOwnerServerUnread = 0;
    }
    if (_currentOwnerServerImmersed != null) {
      final delta = loadedImmersed - _lastLoadedImmersed;
      final next = _currentOwnerServerImmersed! + delta;
      _currentOwnerServerImmersed =
          next < loadedImmersed ? loadedImmersed : next;
      if (_currentOwnerServerImmersed! < 0) _currentOwnerServerImmersed = 0;
    }
    _lastLoadedUnread = loadedUnread;
    _lastLoadedImmersed = loadedImmersed;

    final currentId = _currentOwner?.id;
    if (currentId == null || _owners.isEmpty) return;
    final liveUnread = currentOwnerUnreadCount;
    final liveImmersed = currentOwnerImmersedCount;

    var changed = false;
    final nextOwners = _owners
        .map((owner) {
          if (owner.id == currentId) {
            if (owner.unreadCount != liveUnread ||
                owner.immersedCount != liveImmersed) {
              changed = true;
              final updated = owner.withOverview(
                unread: liveUnread,
                immersed: liveImmersed,
              );
              _currentOwner = updated;
              return updated;
            }
          }
          return owner;
        })
        .toList(growable: false);

    if (changed) {
      _owners = nextOwners;
    }
  }

  /// 刷新服务端 Overview 角标概况（以服务端 Redis 为权威源校对所有身份未读数）。
  Future<void> refreshOverview() async {
    if (_owners.isEmpty) return;
    try {
      final badges = await _repository.loadOverviewBadges();
      if (_owners.isEmpty) return;
      final currentId = _currentOwner?.id;
      final currentBadge = currentId != null ? badges[currentId] : null;
      if (currentBadge != null) {
        _applyServerOverviewBaseline(
          unread: currentBadge.unread,
          immersed: currentBadge.immersed,
        );
      }
      final liveUnread = currentOwnerUnreadCount;
      final liveImmersed = currentOwnerImmersedCount;

      _owners = _owners
          .map((owner) {
            final badge = badges[owner.id];
            final unread =
                owner.id == currentId
                    ? liveUnread
                    : (badge?.unread ?? owner.unreadCount);
            final immersed =
                owner.id == currentId
                    ? liveImmersed
                    : (badge?.immersed ?? owner.immersedCount);
            final updated = owner.withOverview(
              unread: unread,
              immersed: immersed,
            );
            if (owner.id == currentId) {
              _currentOwner = updated;
            }
            return updated;
          })
          .toList(growable: false);
      notifyListeners();
    } catch (e) {
      debugPrint('[refreshOverview] failed: $e');
    }
  }

  void _mergeLocalSessions(List<SessionSummary> updated) {
    if (updated.isEmpty) return;
    if (_sessions.isEmpty) {
      _sessions.addAll(updated);
      return;
    }
    final updatedMap = <String, SessionSummary>{
      for (final item in updated) item.id: item,
    };
    for (var i = 0; i < _sessions.length; i++) {
      final existing = _sessions[i];
      final fresh = updatedMap.remove(existing.id);
      if (fresh != null) {
        _sessions[i] = fresh;
      }
    }
    if (updatedMap.isNotEmpty) {
      _sessions.addAll(updatedMap.values);
    }
    if (_totalCount != null && _sessions.length > _totalCount!) {
      _totalCount = _sessions.length;
    }
    _sessions.sort((a, b) {
      final score = b.score.compareTo(a.score);
      if (score != 0) return score;
      final ticks = b.ticks.compareTo(a.ticks);
      return ticks != 0 ? ticks : b.id.compareTo(a.id);
    });
  }

  void _applyOptimisticOtherOwnerBadges(SignalRCommandEvent event) {
    if (event.scopes.isEmpty || _owners.isEmpty) return;
    var senderSessionUnitId = '';
    final payload = event.payload;
    if (payload is Map) {
      final msg = payload['message'] ?? payload['Message'];
      final msgMap = msg is Map ? msg : null;
      senderSessionUnitId =
          '${msgMap?['senderSessionUnitId'] ?? msgMap?['SenderSessionUnitId'] ?? payload['senderSessionUnitId'] ?? payload['SenderSessionUnitId'] ?? ''}'
              .trim();
    }
    final hitOwnerIds = <int>{};
    for (final scope in event.scopes.whereType<Map>()) {
      final scopeUnitId =
          '${scope['sessionUnitId'] ?? scope['SessionUnitId'] ?? ''}'.trim();
      if (senderSessionUnitId.isNotEmpty &&
          scopeUnitId == senderSessionUnitId) {
        continue;
      }
      final rawOwnerId =
          scope['chatObjectId'] ??
          scope['ChatObjectId'] ??
          scope['ownerId'] ??
          scope['OwnerId'];
      final scopeOwnerId =
          rawOwnerId is num ? rawOwnerId.toInt() : int.tryParse('$rawOwnerId');
      if (scopeOwnerId != null &&
          scopeOwnerId > 0 &&
          scopeOwnerId != _currentOwner?.id) {
        hitOwnerIds.add(scopeOwnerId);
      }
    }
    if (hitOwnerIds.isEmpty) return;
    var changed = false;
    _owners = _owners
        .map((owner) {
          if (!hitOwnerIds.contains(owner.id)) return owner;
          changed = true;
          return owner.withOverview(
            unread: owner.unreadCount + 1,
            immersed: owner.immersedCount,
          );
        })
        .toList(growable: false);
    if (changed) notifyListeners();
  }

  void _scheduleOverviewRefresh() {
    _overviewRefreshTimer?.cancel();
    _overviewRefreshTimer = Timer(
      const Duration(milliseconds: 1200),
      () => unawaited(refreshOverview()),
    );
  }

  Future<void> selectOwner(ChatOwner owner) async {
    if (_currentOwner?.id == owner.id) return;
    _currentOwner = owner;
    _activeTab = SessionTabKey.all;
    await _repository.saveCurrentOwnerId(owner.id);
    unawaited(_friendPresenceStore.activateOwner(owner.id));

    // 1. 离线优先：立即优先从本地读取并呈现该身份已有会话数据
    final cached = await _repository.loadLocalFriends(
      ownerId: owner.id,
      limit: pageSize,
    );
    _sessions
      ..clear()
      ..addAll(cached);
    _applyServerOverviewBaseline(
      unread: owner.unreadCount,
      immersed: owner.immersedCount,
    );
    _hasMore = true;
    _totalCount = null;
    _error = null;
    _syncCurrentOwnerUnread();
    notifyListeners();

    // 2. 异步同步线上最新会话与变更
    _isLoading = true;
    notifyListeners();
    try {
      await _loadNextPageInternal(reset: cached.isEmpty);
      unawaited(refreshOverview());
    } catch (error) {
      debugPrint(
        '[selectOwner][remote-failed] ownerId=${owner.id} error=$error',
      );
      if (cached.isEmpty) {
        _error = error;
      }
    } finally {
      _isLoading = false;
      _syncCurrentOwnerUnread();
      notifyListeners();
    }
  }

  Future<void> updateCurrentOwner(ChatOwner owner) async {
    _owners = _owners
        .map((item) => item.id == owner.id ? owner : item)
        .toList(growable: false);
    if (_currentOwner?.id == owner.id) _currentOwner = owner;
    await _repository.saveOwner(owner);
    notifyListeners();
  }

  Future<void> loadNextPage() async {
    if (_isLoading || !_hasMore || _currentOwner == null) return;
    _isLoading = true;
    _error = null;
    notifyListeners();
    var succeeded = false;
    try {
      await _loadNextPageInternal();
      succeeded = true;
    } catch (error) {
      _error = error;
    } finally {
      _isLoading = false;
      notifyListeners();
      if (succeeded &&
          _activeTab != SessionTabKey.all &&
          tabFilteredSessions.length < _minTabPageItems &&
          _hasMore) {
        _ensureTabFilledIfNeeded();
      }
    }
  }

  Future<void> refreshChanges() async {
    final owner = _currentOwner;
    if (_isRefreshing || owner == null) return;
    _isRefreshing = true;
    _error = null;
    notifyListeners();
    try {
      unawaited(refreshOverview());
      final changedItems = await _repository.loadChanges(ownerId: owner.id);
      if (changedItems.isNotEmpty) {
        sessionScrollTrace(
          '🔄 refreshChanges | receivedChanges=${changedItems.length} '
          'currentSessions=${_sessions.length}',
        );
        _mergeLocalSessions(changedItems);
      }
      _syncCurrentOwnerUnread();
    } catch (error) {
      _error = error;
      rethrow;
    } finally {
      _isRefreshing = false;
      notifyListeners();
    }
  }

  Future<void> reloadVisibleLocal() async {
    final owner = _currentOwner;
    if (owner == null) return;
    final currentCount = _sessions.length;
    final targetLimit = currentCount < pageSize ? pageSize : currentCount;
    final local = await _repository.loadLocalFriends(
      ownerId: owner.id,
      limit: targetLimit,
    );
    final changed = !listEquals(_sessions, local);
    sessionScrollTrace(
      '🔄 reloadVisibleLocal | changed=$changed '
      'previousCount=${_sessions.length} newCount=${local.length}',
    );
    if (changed) {
      _mergeLocalSessions(local);
      _syncCurrentOwnerUnread();
      notifyListeners();
    }
  }

  Future<void> setTopping(SessionSummary session, bool value) async {
    final ownerId = session.ownerId ?? _currentOwner?.id;
    if (ownerId == null) return;
    await _repository.setTopping(
      ownerId: ownerId,
      sessionUnitId: session.id,
      value: value,
    );
  }

  Future<void> setImmersed(SessionSummary session, bool value) async {
    final ownerId = session.ownerId ?? _currentOwner?.id;
    if (ownerId == null) return;
    await _repository.setImmersed(
      ownerId: ownerId,
      sessionUnitId: session.id,
      value: value,
    );
  }

  Future<void> clearMessages(SessionSummary session) async {
    final ownerId = session.ownerId ?? _currentOwner?.id;
    if (ownerId == null) return;
    await _repository.clearMessages(
      ownerId: ownerId,
      sessionUnitId: session.id,
    );
  }

  Future<void> _loadNextPageInternal({bool reset = false}) async {
    final owner = _currentOwner!;
    final last = !reset && _sessions.isNotEmpty ? _sessions.last : null;
    final result = await _repository.loadFriends(
      ownerId: owner.id,
      cursor:
          last == null
              ? null
              : SessionCursor(
                id: last.id,
                score: last.score,
                maxMessageId: last.lastMessageId,
              ),
      limit: pageSize,
    );
    if (reset) _sessions.clear();
    final known = _sessions.map((item) => item.id).toSet();
    _sessions.addAll(result.items.where((item) => known.add(item.id)));
    _hasMore = result.hasMore;
    if (result.totalCount != null && result.totalCount! >= _sessions.length) {
      _totalCount = result.totalCount;
    } else if (!_hasMore) {
      _totalCount = _sessions.length;
    }
    _syncCurrentOwnerUnread();
  }
}

enum SessionRealtimeStatus {
  disconnected,
  connecting,
  connected,
  reconnecting,
  disconnecting,
}
