import 'package:flutter/foundation.dart';

import '../datasources/session_dao.dart';
import '../datasources/ai_api.dart';
import '../datasources/session_unit_api.dart';
import '../models/session_summary.dart';
import '../models/logged_in_device.dart';
import '../models/chat_owner.dart';
import '../models/paged_result_dto.dart';
import '../session_change_bus.dart';

class SessionRepository {
  SessionRepository({
    required SessionUnitApi api,
    required AiApi aiApi,
    required SessionDao dao,
    SessionChangeBus? changeBus,
  }) : _api = api,
       _aiApi = aiApi,
       _dao = dao,
       _changeBus = changeBus;

  final SessionUnitApi _api;
  final AiApi _aiApi;
  final SessionDao _dao;
  final SessionChangeBus? _changeBus;

  Future<List<ChatOwner>> loadLocalOwners() => _dao.readOwners();

  Future<List<ChatOwner>> loadOwners() async {
    final owners = await _api.getOwners();
    await _dao.upsertOwners(owners);
    debugPrint(
      '[loadOwners][remote] received=${owners.length} persisted=${owners.length}',
    );
    return owners;
  }

  Future<Map<int, ({int unread, int immersed})>> loadOverviewBadges() =>
      _api.getOverviewBadges();

  Future<void> saveOwner(ChatOwner owner) => _dao.upsertOwners([owner]);

  Future<int?> readCurrentOwnerId() => _dao.readCurrentOwnerId();

  Future<void> saveCurrentOwnerId(int ownerId) =>
      _dao.writeCurrentOwnerId(ownerId);

  Future<List<LoggedInDevice>> loadDevices() async {
    final devices = <LoggedInDevice>[];
    final cursors = <String>{};
    String? cursor;
    for (var batch = 0; batch < 5; batch++) {
      final page = await _api.getDevices(afterId: cursor);
      devices.addAll(page.items);
      final next = page.nextCursorId;
      if (next == null || next.isEmpty) return devices;
      if (!cursors.add(next)) throw StateError('设备列表游标无效，请重试。');
      cursor = next;
    }
    throw StateError('设备数量超过当前列表上限，请联系管理员。');
  }

  Future<List<LoggedInDevice>> loadOnlineDevices() async =>
      (await _api.getOnlineDevices()).items;

  Future<void> logoutDevice({
    required String appId,
    required String deviceId,
  }) => _api.logoutDevice(appId: appId, deviceId: deviceId);

  Future<void> abortOnlineConnection({
    required String connectionId,
    required String reason,
  }) => _api.abortOnlineConnections(
    connectionIds: [connectionId],
    reason: reason,
  );

  Future<List<Map<String, dynamic>>> loadActiveAiRuns(
    Iterable<String> sessionUnitIds,
  ) {
    final ids = sessionUnitIds
        .where((id) => id.isNotEmpty)
        .toSet()
        .take(30)
        .toList(growable: false);
    return _aiApi.getActiveAiRuns(sessionUnitIds: ids);
  }

  Future<ChatOwner> resolveCurrentOwner() async {
    final owners = await loadOwners();
    if (owners.isEmpty) {
      throw StateError('当前账号没有可用的聊天对象');
    }
    return owners.first;
  }

  Future<LoadFriendsResult> loadFriends({
    required int ownerId,
    SessionCursor? cursor,
    int limit = 50,
  }) async {
    final localItems = await _dao.readPage(
      ownerId: ownerId,
      cursor: cursor,
      limit: limit,
    );
    debugPrint(
      '[loadFriends][local] ownerId=$ownerId cursor=${cursor?.id} '
      'requested=$limit added=${localItems.length}',
    );
    if (localItems.length >= limit) {
      debugPrint(
        '[loadFriends][result] source=local ownerId=$ownerId '
        'added=${localItems.length} hasMore=true',
      );
      return LoadFriendsResult(items: localItems, hasMore: true);
    }
    if (await _dao.isLoadedAll(ownerId)) {
      final totalCount = await _dao.count(ownerId);
      debugPrint(
        '[loadFriends][result] source=local ownerId=$ownerId '
        'added=${localItems.length} hasMore=false totalCount=$totalCount',
      );
      return LoadFriendsResult(
        items: localItems,
        hasMore: false,
        totalCount: totalCount,
      );
    }
    final last = localItems.isNotEmpty ? localItems.last : null;
    final maxMessageId = last?.lastMessageId ?? cursor?.maxMessageId;
    debugPrint(
      '[loadFriends][remote] ownerId=$ownerId '
      'maxMessageId=$maxMessageId maxScore=${last?.score ?? cursor?.score} '
      'cursorId=${last?.id ?? cursor?.id} '
      'requested=${limit - localItems.length}',
    );
    late final PagedResultDto<SessionSummary> remote;
    try {
      remote = await _api.getFriends(
        ownerId: ownerId,
        maxResultCount: limit - localItems.length,
        maxMessageId: maxMessageId,
        maxScore: last?.score ?? cursor?.score,
        cursorId: last?.id ?? cursor?.id,
      );
    } catch (error) {
      debugPrint(
        '[loadFriends][remote-failed] ownerId=$ownerId '
        'keepLocal=${localItems.length} error=$error',
      );
      if (localItems.isNotEmpty) {
        return LoadFriendsResult(items: localItems, hasMore: true);
      }
      rethrow;
    }
    final remoteItems = await _mergeWithLocalSummaries(
      ownerId: ownerId,
      remote: remote.items,
    );
    await _dao.upsertAll(remoteItems);
    final hasMore =
        remote.hasMore ?? (remoteItems.length == limit - localItems.length);
    debugPrint(
      '[loadFriends][remote] ownerId=$ownerId received=${remoteItems.length} '
      'persisted=${remoteItems.length} hasMore=$hasMore '
      'totalCount=${remote.totalCount}',
    );
    if (!hasMore) await _dao.markLoadedAll(ownerId, true);
    final unique = <String, SessionSummary>{
      for (final item in localItems) item.id: item,
      for (final item in remoteItems) item.id: item,
    };
    final resolvedTotalCount =
        !hasMore
            ? (remote.hasServerTotalCount && remote.totalCount > 0
                ? remote.totalCount
                : await _dao.count(ownerId))
            : (remote.hasServerTotalCount && remote.totalCount > 0
                ? remote.totalCount
                : null);
    debugPrint(
      '[loadFriends][result] source=local+remote ownerId=$ownerId '
      'localAdded=${localItems.length} remoteAdded=${remote.items.length} '
      'pageAdded=${unique.length} hasMore=$hasMore '
      'totalCount=$resolvedTotalCount',
    );
    return LoadFriendsResult(
      items: unique.values.toList(),
      hasMore: hasMore,
      totalCount: resolvedTotalCount,
    );
  }

  /// 兜底拉取服务端有未读角标的会话（view=7: FriendViews.HasBadge），并持久化到本地。
  Future<List<SessionSummary>> syncUnreadFriends(int ownerId) async {
    final remote = await _api.getFriends(
      ownerId: ownerId,
      maxResultCount: 100,
      view: 7,
    );
    if (remote.items.isEmpty) {
      return const <SessionSummary>[];
    }
    final merged = await _mergeWithLocalSummaries(
      ownerId: ownerId,
      remote: remote.items,
    );
    await _dao.upsertAll(merged);
    return merged;
  }

  Future<List<SessionSummary>> loadLocalFriends({
    required int ownerId,
    SessionCursor? cursor,
    int limit = 50,
  }) async {
    // Older builds stored message scores in Friends.score. Normalize once on
    // every local load (a no-op after repair) before using it as a cursor or
    // display order, so an upgrade immediately fixes the offline list too.
    await _dao.repairScores(ownerId);
    return _dao.readPage(ownerId: ownerId, cursor: cursor, limit: limit);
  }

  /// Persists identity fields returned by the contacts index into the same
  /// Friends rows used by the session list and offline chat headers.
  Future<void> mergeContactIdentitySnapshots({
    required int ownerId,
    required Iterable<Map<String, dynamic>> snapshots,
  }) async {
    final updated = <SessionSummary>[];
    for (final snapshot in snapshots) {
      final id = snapshot['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final current = await _dao.readById(id);
      if (current == null || current.ownerId != ownerId) continue;
      final destination = <String, dynamic>{
        ..._map(current.raw['destination']),
      };
      final displayName = _firstNonEmpty(
        snapshot['rename'],
        snapshot['name'],
        snapshot['displayName'],
      );
      if (displayName.isNotEmpty) destination['displayName'] = displayName;
      _copyIfPresent(snapshot, destination, 'thumbnail');
      _copyIfPresent(snapshot, destination, 'portrait');
      _copyIfPresent(snapshot, destination, 'objectType');
      final raw = <String, dynamic>{...current.raw, 'destination': destination};
      updated.add(
        SessionSummary.fromJson(<String, dynamic>{
          ...raw,
          'id': current.id,
          'ownerId': ownerId,
        }),
      );
    }
    if (updated.isEmpty) return;
    await _dao.upsertAll(updated);
    for (final item in updated) {
      _changeBus?.publish(ownerId: ownerId, sessionUnitId: item.id);
    }
    debugPrint(
      '[contactIdentity][persisted] ownerId=$ownerId count=${updated.length}',
    );
  }

  Future<SessionSummary?> loadLocalFriendDetail(String sessionUnitId) =>
      _dao.readById(sessionUnitId);

  Future<SessionSummary> loadRemoteFriendDetail({
    required int ownerId,
    required String sessionUnitId,
  }) async {
    final remote = await _api.getFriendDetail(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
    );
    final local = await _dao.readById(sessionUnitId);
    debugPrint(
      '[loadFriendDetail][tuple] session=$sessionUnitId '
      'remote(score=${remote.score},sorting=${remote.sorting},ticks=${remote.ticks},'
      'valid=${remote.hasConsistentAuthoritativeScoreTuple}) '
      'local(score=${local?.score},sorting=${local?.sorting},ticks=${local?.ticks})',
    );
    final merged = (remote.mergeWithLocal(
      local,
    )).withCurrentOwnerFallback(await _currentOwnerSnapshot(ownerId));
    await _dao.upsertAll(<SessionSummary>[merged]);
    _changeBus?.publish(ownerId: ownerId, sessionUnitId: sessionUnitId);
    debugPrint(
      '[loadFriendDetail][remote] session=$sessionUnitId persisted=1 '
      'merged(score=${merged.score},sorting=${merged.sorting},ticks=${merged.ticks})',
    );
    return merged;
  }

  Future<Map<String, dynamic>?> loadActiveAiRun({
    required String sessionUnitId,
  }) => _aiApi.getActiveAiRun(sessionUnitId: sessionUnitId);

  Future<List<Map<String, dynamic>>> loadRecentAiRuns({
    required String sessionUnitId,
    int maxResultCount = 20,
  }) => _aiApi.getRecentAiRuns(
    sessionUnitId: sessionUnitId,
    maxResultCount: maxResultCount,
  );

  Future<void> cancelAiRun({
    required String runId,
    required String sessionUnitId,
    int? sourceMessageId,
  }) => _aiApi.cancelAiRun(
    runId: runId,
    sessionUnitId: sessionUnitId,
    sourceMessageId: sourceMessageId,
  );

  Future<List<SessionSummary>> loadChanges({required int ownerId}) async {
    final initialTicks = await _dao.readMaxTicks(ownerId);
    if (initialTicks == null || initialTicks <= 0) return const [];
    // Replay the boundary millisecond after interruption/new same-tick events.
    var minTicks = initialTicks - 1;
    String? cursorId;
    final changed = <String, SessionSummary>{};
    while (true) {
      final page = await _api.getChanges(
        ownerId: ownerId,
        minTicks: minTicks,
        cursorId: cursorId,
      );
      if (page.items.isEmpty) break;
      final items = await _mergeWithLocalSummaries(
        ownerId: ownerId,
        remote: page.items,
      );
      for (final item in items) {
        changed[item.id] = item;
      }
      await _dao.upsertAll(items);
      for (final item in items) {
        _changeBus?.publish(ownerId: ownerId, sessionUnitId: item.id);
      }
      final nextTicks =
          page.nextCursorTicks ??
          items
              .map((item) => item.ticks)
              .fold<int>(minTicks, (max, ticks) => ticks > max ? ticks : max);
      final nextId = page.nextCursorId;
      if (page.hasMore == false ||
          (page.hasMore == null && items.length < 99) ||
          nextTicks < minTicks ||
          (nextTicks == minTicks && nextId == cursorId) ||
          (nextTicks == minTicks && nextId == null)) {
        break;
      }
      minTicks = nextTicks;
      cursorId = nextId;
    }
    return changed.values.toList(growable: false);
  }

  /// List and change APIs can omit the heavy lastMessage projection. Never
  /// replace a locally persisted conversation preview with that absence.
  Future<List<SessionSummary>> _mergeWithLocalSummaries({
    required int ownerId,
    required Iterable<SessionSummary> remote,
  }) async {
    final merged = <SessionSummary>[];
    final currentOwner = await _currentOwnerSnapshot(ownerId);
    for (final item in remote) {
      final local = await _dao.readById(item.id);
      merged.add(
        (local != null && local.ownerId == ownerId
                ? item.mergeWithLocal(local)
                : item)
            .withCurrentOwnerFallback(currentOwner),
      );
    }
    return merged;
  }

  Future<Map<String, dynamic>?> _currentOwnerSnapshot(int ownerId) async {
    final owners = await _dao.readOwners();
    for (final owner in owners) {
      if (owner.id != ownerId) continue;
      return <String, dynamic>{
        'id': owner.id,
        'displayName': owner.name,
        'thumbnail': owner.imageUrl,
        'objectTypeDescription': owner.typeDescription,
        'objectType': owner.objectType,
      };
    }
    return null;
  }

  Future<void> setTopping({
    required int ownerId,
    required String sessionUnitId,
    required bool value,
  }) async {
    await _api.setTopping(sessionUnitId, value);
    await loadRemoteFriendDetail(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
    );
  }

  Future<void> setImmersed({
    required int ownerId,
    required String sessionUnitId,
    required bool value,
  }) async {
    await _api.setImmersed(sessionUnitId, value);
    await loadRemoteFriendDetail(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
    );
  }

  Future<void> clearMessages({
    required int ownerId,
    required String sessionUnitId,
  }) async {
    await _api.clearMessages(sessionUnitId);
    await _dao.resetMessages(ownerId, sessionUnitId);
    _changeBus?.publish(ownerId: ownerId, sessionUnitId: sessionUnitId);
  }

  Future<void> applyDisposal({
    required int ownerId,
    required String sessionUnitId,
    required int disposalType,
  }) async {
    switch (disposalType) {
      case 0: // Normal: 重新入群/恢复好友，解除 killed 状态
        await _dao.markActive(sessionUnitId);
        break;
      case 1: // Remove: 移出/退出群聊，保留会话但标记 killed
        await _dao.markKilled(sessionUnitId);
        break;
      case 2: // Delete: 彻底软删除好友/会话，删除本地会话以及消息
        await _dao.deleteFriend(sessionUnitId);
        await _dao.deleteMessages(ownerId, sessionUnitId);
        break;
      case 3: // Hide: 隐藏会话列表项，删除会话行，保留历史消息
        await _dao.deleteFriend(sessionUnitId);
        break;
      case 4: // ClearMessage: 仅清空历史聊天记录
        await _dao.resetMessages(ownerId, sessionUnitId);
        break;
    }
    _changeBus?.publish(ownerId: ownerId, sessionUnitId: sessionUnitId);
  }

  Future<void> removeSessionMember({
    required int ownerId,
    required String sessionUnitId,
    required String memberSessionUnitId,
  }) async {
    await _dao.deleteMember(sessionUnitId: sessionUnitId, memberId: memberSessionUnitId);
    _changeBus?.publish(ownerId: ownerId, sessionUnitId: sessionUnitId);
  }

  Future<void> upsertSessionMember({
    required int ownerId,
    required String sessionUnitId,
    required Map<String, dynamic> rawMember,
  }) async {
    await _dao.upsertMember(ownerId, sessionUnitId, rawMember);
    _changeBus?.publish(ownerId: ownerId, sessionUnitId: sessionUnitId);
  }

  Future<void> syncDisposals({required int ownerId}) async {
    final count = await _dao.count(ownerId);
    if (count == 0) {
      // 关键业务规范：如果本地未缓存过该身份的好友/会话，无需拉取删除历史
      return;
    }
    var afterId =
        await _dao.readSettingValue('disposal-cursor-$ownerId') ?? '0';
    while (true) {
      final response = await _api.getDisposals(
        ownerId: ownerId,
        afterId: afterId,
        maxResultCount: 100,
      );
      final rawItems = response['items'];
      final items =
          rawItems is List ? rawItems.whereType<Map>().toList() : const <Map>[];
      final headId = response['headId']?.toString();
      if (items.isNotEmpty) {
        for (final item in items) {
          final unitId = item['sessionUnitId']?.toString();
          final type = (item['disposalType'] as num?)?.toInt() ?? 0;
          if (unitId != null && unitId.isNotEmpty) {
            await applyDisposal(
              ownerId: ownerId,
              sessionUnitId: unitId,
              disposalType: type,
            );
          }
        }
        afterId = headId ?? items.last['id']?.toString() ?? afterId;
        await _dao.writeSettingValue(
          id: 'disposal-cursor-$ownerId',
          group: 'sync',
          value: afterId,
        );
      } else {
        if (headId != null && headId != afterId) {
          await _dao.writeSettingValue(
            id: 'disposal-cursor-$ownerId',
            group: 'sync',
            value: headId,
          );
        }
        break;
      }
      if (items.length < 100) break;
    }
  }
}

Map<String, dynamic> _map(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

String _firstNonEmpty(Object? first, Object? second, Object? third) {
  for (final value in <Object?>[first, second, third]) {
    final text = value?.toString().trim() ?? '';
    if (text.isNotEmpty) return text;
  }
  return '';
}

void _copyIfPresent(
  Map<String, dynamic> source,
  Map<String, dynamic> destination,
  String key,
) {
  final value = source[key];
  if (value?.toString().trim().isNotEmpty == true) destination[key] = value;
}

class LoadFriendsResult {
  const LoadFriendsResult({
    required this.items,
    required this.hasMore,
    this.totalCount,
  });
  final List<SessionSummary> items;
  final bool hasMore;
  final int? totalCount;
}
