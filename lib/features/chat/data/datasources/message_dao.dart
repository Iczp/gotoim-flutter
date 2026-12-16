import 'dart:convert';
import '../../../../core/database/unified_database.dart';
import '../models/chat_message.dart';

class CoverageSegment {
  const CoverageSegment({
    required this.min,
    required this.max,
    this.earliest = false,
  });

  factory CoverageSegment.fromJson(Map<String, dynamic> json) => CoverageSegment(
    min: (json['min'] as num?)?.toInt() ?? 0,
    max: (json['max'] as num?)?.toInt() ?? 0,
    earliest: json['earliest'] == true,
  );

  final int min;
  final int max;
  final bool earliest;

  Map<String, dynamic> toJson() => {
    'min': min,
    'max': max,
    'earliest': earliest,
  };
}

class MessageDao {
  static const int maxCoverageSegmentsPerSession = 20;

  MessageDao(this._database, {this.syncNamespace = ''});
  final UnifiedDatabase _database;
  final String syncNamespace;
  Future<void> resetSyncCursors(int owner) =>
      _database.resetMessageSyncCursors(syncNamespace, owner);
  Future<List<ChatMessage>> readByIds(
    int owner,
    String unit,
    List<int> ids,
  ) async {
    final result = <ChatMessage>[];
    for (var offset = 0; offset < ids.length; offset += 200) {
      result.addAll(
        (await _database.readMessageRowsByIds(
          owner,
          unit,
          ids.skip(offset).take(200).toList(),
        )).map(ChatMessage.fromDatabaseRow),
      );
    }
    return result;
  }

  Future<String?> syncCursor(int owner, String unit) =>
      _database.readMessageSyncCursor(syncNamespace, owner, unit);

  Future<int?> readMessageWatermark(int ownerId, String sessionUnitId) async {
    final raw = await syncCursor(ownerId, sessionUnitId);
    if (raw == null || raw.isEmpty) return null;
    return int.tryParse(raw);
  }

  Future<void> writeMessageWatermark(
    int ownerId,
    String sessionUnitId,
    int watermark,
  ) => _database.writeMessageSyncCursor(
    syncNamespace,
    ownerId,
    sessionUnitId,
    watermark.toString(),
  );
  Future<List<String>> syncScopes(int owner, String after, int limit) =>
      _database.readMessageSyncScopes(owner, after, limit);
  Future<List<int>> syncIds(int owner, String unit, int after, int limit) =>
      _database.readMessageSyncIds(owner, unit, after, limit);
  Future<void> applySyncPage(
    int owner,
    String unit,
    List<Map<String, dynamic>> items, {
    String? cursor,
  }) => _database.applyMessageSyncPage(
    namespace: syncNamespace,
    owner: owner,
    unit: unit,
    items: items,
    cursor: cursor,
  );

  String _historyKey(int owner, String unit, int? before) =>
      'message-history:v2:$syncNamespace:$owner:$unit:${before ?? "head"}';

  Future<Map<String, dynamic>?> readHistoryCoverage(
    int owner,
    String unit,
    int? before,
  ) async {
    final raw = await _database.readSettingValue(
      _historyKey(owner, unit, before),
    );
    if (raw == null) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> writeHistoryCoverage(
    int owner,
    String unit,
    int? before,
    Map<String, dynamic> coverage,
  ) => _database.writeSettingValue(
    id: _historyKey(owner, unit, before),
    group: 'message-history',
    value: jsonEncode(coverage),
  );

  Future<void> markOpened(String localId) =>
      _database.markMessageOpened(localId);

  Future<void> deleteAll(Iterable<String> localIds) =>
      _database.deleteMessageRows(localIds);

  Future<List<ChatMessage>> readPage({
    required int ownerId,
    required String sessionUnitId,
    int? beforeScore,
    int limit = 30,
  }) async => (await _database.readMessageRows(
    ownerId: ownerId,
    sessionUnitId: sessionUnitId,
    beforeScore: beforeScore,
    limit: limit,
  )).map(ChatMessage.fromDatabaseRow).toList(growable: false);

  Future<List<ChatMessage>> readNewerPage({
    required int ownerId,
    required String sessionUnitId,
    required int afterScore,
    int limit = 30,
  }) async => (await _database.readNewerMessageRows(
    ownerId: ownerId,
    sessionUnitId: sessionUnitId,
    afterScore: afterScore,
    limit: limit,
  )).map(ChatMessage.fromDatabaseRow).toList(growable: false);

  Future<Map<String, dynamic>> readAroundAnchorSlice({
    required int ownerId,
    required String sessionUnitId,
    required int targetServerId,
    int beforeCount = 20,
    int afterCount = 20,
  }) async {
    final raw = await _database.readAroundAnchorMessageRows(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      targetServerId: targetServerId,
      beforeCount: beforeCount,
      afterCount: afterCount,
    );
    final anchorRow = raw['anchor'] as Map<String, Object?>?;
    final beforeRows = raw['before'] as List<Map<String, Object?>>? ?? const [];
    final afterRows = raw['after'] as List<Map<String, Object?>>? ?? const [];

    return {
      'anchor': anchorRow == null ? null : ChatMessage.fromDatabaseRow(anchorRow),
      'before': beforeRows.map(ChatMessage.fromDatabaseRow).toList(growable: false),
      'after': afterRows.map(ChatMessage.fromDatabaseRow).toList(growable: false),
    };
  }

  Future<ChatMessage?> findByServerId({
    required int ownerId,
    required String sessionUnitId,
    required int serverId,
  }) async {
    final row = await _database.readMessageRowByServerId(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      serverId: serverId,
    );
    return row == null ? null : ChatMessage.fromDatabaseRow(row);
  }

  Future<ChatMessage?> findAnyByServerId(int serverId) async {
    final row = await _database.readMessageRowAnyByServerId(serverId);
    return row == null ? null : ChatMessage.fromDatabaseRow(row);
  }

  Future<void> upsertAll(List<ChatMessage> messages) =>
      _database.upsertMessageRows(
        messages
            .map(
              (message) => {
                ...message.toDatabaseValues(),
                'syncNamespace': syncNamespace,
              },
            )
            .toList(growable: false),
      );

  Future<int> maxScore(int ownerId, String sessionUnitId) =>
      _database.readMaxMessageScore(ownerId, sessionUnitId);

  Future<int> maxServerId(int ownerId, String sessionUnitId) =>
      _database.readMaxMessageServerId(ownerId, sessionUnitId);

  Future<bool> isLoadedAll(String sessionUnitId) =>
      _database.readFriendMessagesLoadedAll(sessionUnitId);

  Future<void> markLoadedAll(String sessionUnitId, bool value) =>
      _database.writeFriendMessagesLoadedAll(sessionUnitId, value);

  String _segmentsKey(int owner, String unit) =>
      'coverage_segments:$syncNamespace:$owner:$unit';

  String _historyPrefix(int owner, String unit) =>
      'message-history:v2:$syncNamespace:$owner:$unit:';

  Future<List<CoverageSegment>> readCoverageSegments(
    int owner,
    String unit,
  ) async {
    final raw = await _database.readSettingValue(_segmentsKey(owner, unit));
    if (raw == null || raw.isEmpty) return const <CoverageSegment>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <CoverageSegment>[];
      return decoded
          .whereType<Map>()
          .map((e) => CoverageSegment.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
    } catch (_) {
      return const <CoverageSegment>[];
    }
  }

  Future<List<CoverageSegment>> recordCoverageSegment(
    int owner,
    String unit, {
    required int min,
    required int max,
    bool earliest = false,
  }) async {
    final existing = await readCoverageSegments(owner, unit);
    var mergedMin = earliest ? 0 : min;
    var mergedMax = max;
    var mergedEarliest = earliest;
    final retained = <CoverageSegment>[];
    for (final seg in existing) {
      final overlapsOrTouches = seg.max >= mergedMin && seg.min <= mergedMax;
      if (overlapsOrTouches) {
        if (seg.min < mergedMin) mergedMin = seg.min;
        if (seg.max > mergedMax) mergedMax = seg.max;
        if (seg.earliest) mergedEarliest = true;
      } else {
        retained.add(seg);
      }
    }
    if (mergedEarliest) mergedMin = 0;
    retained.add(
      CoverageSegment(
        min: mergedMin,
        max: mergedMax,
        earliest: mergedEarliest,
      ),
    );
    retained.sort((a, b) => a.max.compareTo(b.max));
    final bounded = retained.length > maxCoverageSegmentsPerSession
        ? retained.sublist(retained.length - maxCoverageSegmentsPerSession)
        : retained;
    await _database.writeSettingValue(
      id: _segmentsKey(owner, unit),
      group: 'message-coverage',
      value: jsonEncode(bounded.map((s) => s.toJson()).toList(growable: false)),
    );
    await _database.deleteSettingsByGroupAndPrefix(
      group: 'message-history',
      prefix: _historyPrefix(owner, unit),
    );
    return bounded;
  }

  /// 清除指定会话的历史覆盖段缓存（不删除任何已保存消息）。
  Future<void> clearSessionCoverage(int owner, String unit) async {
    await _database.deleteSettingsByGroupAndPrefix(
      group: 'message-coverage',
      prefix: _segmentsKey(owner, unit),
    );
    await _database.deleteSettingsByGroupAndPrefix(
      group: 'message-history',
      prefix: _historyPrefix(owner, unit),
    );
  }

  /// 仅清除本机已同步的服务端消息与游标（保留本地待发/失败消息，不触碰服务端历史游标）。
  Future<void> clearSyncedSessionMessages(int owner, String unit) async {
    await _database.deleteSyncedSessionMessages(owner, unit);
    await clearSessionCoverage(owner, unit);
    await writeMessageWatermark(owner, unit, 0);
  }

  Future<CoverageSegment?> getHeadCoverageSegment(
    int owner,
    String unit,
  ) async {
    final segments = await readCoverageSegments(owner, unit);
    if (segments.isEmpty) return null;
    var head = segments.first;
    for (final seg in segments.skip(1)) {
      if (seg.max > head.max) head = seg;
    }
    return head.max > 0 ? head : null;
  }

  Future<bool> hasCoverageRange(
    int owner,
    String unit, {
    required int minId,
    required int maxId,
  }) async {
    final segments = await readCoverageSegments(owner, unit);
    for (final seg in segments) {
      if (seg.max >= maxId && (seg.min <= minId || seg.earliest)) {
        return true;
      }
    }
    return false;
  }

  Future<List<ChatMessage>> readUnsentMessages(
    int ownerId,
    String sessionUnitId,
  ) async {
    final recent = await readPage(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      limit: 50,
    );
    return recent
        .where(
          (m) =>
              m.serverId == null &&
              (m.state == 'sending' ||
                  m.state == 'failed' ||
                  m.state == 'pending'),
        )
        .toList(growable: false);
  }

  Future<List<ChatMessage>> readInitialCertifiedPage({
    required int ownerId,
    required String sessionUnitId,
    required int limit,
    required int minCertifiedServerId,
    required int maxCertifiedServerId,
    bool earliest = false,
  }) async {
    final fetchLimit = (limit * 3).clamp(limit, 180);
    final pages = await Future.wait([
      readPage(ownerId: ownerId, sessionUnitId: sessionUnitId, limit: fetchLimit),
      readPage(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        beforeScore: messageScoreFromServerId(maxCertifiedServerId) + 1,
        limit: fetchLimit,
      ),
    ]);
    final raw = <ChatMessage>[
      ...pages.first.where((message) => message.serverId == null),
      ...pages.last,
    ];
    final seen = <String>{};
    final result = <ChatMessage>[];
    for (final msg in raw) {
      if (!seen.add(msg.localId)) continue;
      final sid = msg.serverId;
      if (sid == null) {
        result.add(msg);
        continue;
      }
      if (sid > maxCertifiedServerId) {
        // 跳过未纳入权威覆盖段 S_head 的后台 SignalR 单条推送，防止首屏截断
        continue;
      }
      if (!earliest && sid < minCertifiedServerId) {
        break;
      }
      result.add(msg);
      if (result.length >= limit) break;
    }
    return result;
  }
}
