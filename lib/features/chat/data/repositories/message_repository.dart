import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'package:uuid/uuid.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/network/api_exception.dart';

import '../../../../core/services/file/file_picker_service.dart';
import '../../../session/data/datasources/session_dao.dart';
import '../../../chat_settings/data/datasources/chat_member_dao.dart';
import '../../../session/data/session_change_bus.dart';
import '../../../session/data/models/session_summary_helpers.dart';
import '../../../session/data/models/session_summary.dart';
import '../datasources/message_api.dart';
import '../datasources/message_dao.dart';
import '../models/chat_message.dart';
import '../models/message_sync_progress.dart';

part 'message_repository_sync.dart';

class MessageRepository {
  MessageRepository({
    required MessageApi api,
    required MessageDao dao,
    SessionDao? sessionDao,
    ChatMemberDao? memberDao,
    SessionChangeBus? sessionChangeBus,
  }) : _api = api,
       _dao = dao,
       _sessionDao = sessionDao,
       _memberDao = memberDao,
       _sessionChangeBus = sessionChangeBus;
  final MessageApi _api;
  final ChatMemberDao? _memberDao;

  /// 将本批消息中去重后的少量发送人顺带合并更新到本地成员表（失败不影响消息落库）。
  Future<void> _piggybackSenders(
    int ownerId,
    String sessionUnitId,
    Iterable<ChatMessage> items,
  ) async {
    final dao = _memberDao;
    if (dao == null) return;
    final distinct = <String, Map<String, dynamic>>{};
    for (final item in items) {
      final sender = item.senderSessionUnit;
      final id = sender['id']?.toString();
      if (id != null && id.isNotEmpty && sender['owner'] is Map) {
        distinct.putIfAbsent(id, () => sender);
      }
    }
    if (distinct.isEmpty) return;
    try {
      await dao.piggybackSenderUnits(
        ownerId,
        sessionUnitId,
        distinct.values.toList(growable: false),
      );
    } catch (error) {
      debugPrint('[piggybackSenders] skipped: $error');
    }
  }
  MessageApi get api => _api;
  Future<Map<String, dynamic>> usableTemplates(
    int ownerId, {
    int skipCount = 0,
  }) => _api.usableTemplates(ownerId: ownerId, skipCount: skipCount);

  Future<Map<String, dynamic>> templateRevision(String id, int version) =>
      _api.templateRevision(id, version);

  Future<ChatMessage> sendTemplate({
    required int ownerId,
    required String sessionUnitId,
    required Map<String, dynamic> content,
    required Map<String, dynamic> snapshot,
    ChatMessage? quote,
  }) async {
    final clientId = const Uuid().v4().replaceAll('-', '').substring(0, 26);
    final pending = ChatMessage(
      localId: 'scope:$ownerId:$sessionUnitId:$clientId',
      serverId: null,
      clientMessageId: clientId,
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      senderSessionUnitId: sessionUnitId,
      messageType: 13,
      state: 'sending',
      score: await _dao.maxScore(ownerId, sessionUnitId) + 1,
      createdAt: DateTime.now(),
      raw: {
        'messageType': 13,
        'content': snapshot,
        '_templateRequest': jsonDecode(jsonEncode(content)),
        if (quote?.serverId != null) 'quoteMessageId': quote!.serverId,
        if (quote != null) 'quoteMessage': quote.raw,
      },
    );
    return retryTemplate(pending);
  }

  /// Keep the frozen request and ClientMessageId through failures and restarts.
  Future<ChatMessage> retryTemplate(ChatMessage message) async {
    if (message.messageType != 13 ||
        message.clientMessageId == null ||
        message.raw['_templateRequest'] is! Map) {
      throw StateError('模板发送请求不可用，请重新选择模板发送');
    }
    var local = message.copyWith(state: 'sending');
    _checkActive();
    await _dao.upsertAll([local]);
    await _updateSessionSummary(local);
    try {
      final response = await _api.sendTemplate(
        sessionUnitId: message.sessionUnitId,
        clientMessageId: message.clientMessageId!,
        content: Map<String, dynamic>.from(
          message.raw['_templateRequest'] as Map,
        ),
        quoteMessageId: _asInt(message.raw['quoteMessageId']),
      );
      _checkActive();
      final id = _asInt(response['idText'] ?? response['id']);
      if (id == null) throw StateError('服务器未返回消息标识');
      // Local upsert preserves missing fields; explicitly clear the frozen data.
      final raw = <String, dynamic>{...local.raw, ...response,
        '_templateRequest': <String, dynamic>{}};
      local = local.copyWith(
        serverId: id,
        state: 'sent',
        score: messageScoreFromServerId(id),
        raw: raw,
      );
    } catch (_) {
      // Do not expose transport exceptions or data in UI/logs.
      local = local.copyWith(
        state: 'failed',
        raw: {...local.raw, 'errorMessage': '发送失败，可使用原请求重试'},
      );
    }
    _checkActive();
    await _dao.upsertAll([local]);
    await _updateSessionSummary(local);
    _sessionChangeBus?.publish(
      ownerId: local.ownerId,
      sessionUnitId: local.sessionUnitId,
    );
    if (local.serverId != null) {
      schedulePostSendCatchUp(
        ownerId: local.ownerId,
        sessionUnitId: local.sessionUnitId,
      );
    }
    return local;
  }

  final MessageDao _dao;
  final SessionDao? _sessionDao;
  final SessionChangeBus? _sessionChangeBus;
  final Map<String, Future<void>> _changeSyncInFlight = {};
  final Map<String, Future<List<ChatMessage>>> _latestInFlight = {};
  final Map<String, Future<MessageLatestSyncResult>> _syncLatestInFlight = {};
  final Set<String> _recoveringGaps = {};
  final Map<String, Timer> _latestRetries = {};
  final Map<String, Timer> _postSendCatchUpTimers = {};
  final StreamController<MessageSyncProgress> _syncProgressController =
      StreamController<MessageSyncProgress>.broadcast();
  final Map<int, MessageSyncProgress> _activeSyncProgressByOwner = {};
  bool _disposed = false;

  Stream<MessageSyncProgress> get syncProgressStream =>
      _syncProgressController.stream;

  MessageSyncProgress? currentSyncProgress(int ownerId) =>
      _activeSyncProgressByOwner[ownerId];

  void _emitSyncProgress(MessageSyncProgress progress) {
    if (_disposed) return;
    if (progress.isActive) {
      _activeSyncProgressByOwner[progress.ownerId] = progress;
    } else {
      _activeSyncProgressByOwner.remove(progress.ownerId);
    }
    if (!_syncProgressController.isClosed) {
      _syncProgressController.add(progress);
    }
  }

  void dispose() {
    _disposed = true;
    for (final timer in _latestRetries.values) {
      timer.cancel();
    }
    _latestRetries.clear();
    for (final timer in _postSendCatchUpTimers.values) {
      timer.cancel();
    }
    _postSendCatchUpTimers.clear();
    _activeSyncProgressByOwner.clear();
    unawaited(_syncProgressController.close());
  }

  void schedulePostSendCatchUp({
    required int ownerId,
    required String sessionUnitId,
  }) {
    if (_disposed) return;
    final key = '$ownerId:$sessionUnitId';
    _postSendCatchUpTimers.remove(key)?.cancel();
    _postSendCatchUpTimers[key] = Timer(const Duration(milliseconds: 200), () async {
      _postSendCatchUpTimers.remove(key);
      if (_disposed) return;
      try {
        final minId = await resolveLatestMinMessageId(
          ownerId: ownerId,
          sessionUnitId: sessionUnitId,
        );
        if (_disposed || minId == null) return;
        final maxLocal = await _dao.maxServerId(ownerId, sessionUnitId);
        if (_disposed || maxLocal <= minId) return;
        final tail = await _catchUpTailAfterSync(
          ownerId: ownerId,
          sessionUnitId: sessionUnitId,
          baseServerId: minId,
        );
        if (_disposed || tail.extraItems.isEmpty) return;
        _sessionChangeBus?.publish(
          ownerId: ownerId,
          sessionUnitId: sessionUnitId,
          messageIds: tail.extraItems
              .map((m) => m.serverId)
              .whereType<int>()
              .toList(growable: false),
        );
      } catch (e) {
        debugPrint('[schedulePostSendCatchUp] skipped: $e');
      }
    });
  }

  void _checkActive() {
    if (_disposed) throw StateError('Message synchronization context expired');
  }

  DateTime? _changeSyncRetryAt;
  bool get isChangeSyncAvailable =>
      _changeSyncRetryAt?.isAfter(DateTime.now()) != true;
  Future<String?> changeSyncCursor(int owner, String unit) =>
      _dao.syncCursor(owner, unit);
  Future<List<ChatMessage>> loadLocalByIds(
    int owner,
    String unit,
    List<int> ids,
  ) => _dao.readByIds(owner, unit, ids);

  Future<void> markOpened(String localId) => _dao.markOpened(localId);
  Future<void> deleteLocal(Iterable<String> localIds) =>
      _dao.deleteAll(localIds);

  Future<void> sendTyping({
    required String sessionUnitId,
    required String sessionId,
    String? senderName,
    required bool isTyping,
    String action = 'typing',
    String? actionText,
  }) => _api.sendTyping(
    sessionUnitId: sessionUnitId,
    sessionId: sessionId,
    senderName: senderName,
    isTyping: isTyping,
    action: action,
    actionText: actionText,
  );

  Future<Map<String, dynamic>?> getPublishedOfficialMenus(
    int chatObjectId, {
    String? version,
  }) =>
      _api.getPublishedOfficialMenus(chatObjectId, version: version);

  Future<void> triggerOfficialMenu({
    required String menuId,
    required String sessionUnitId,
  }) => _api.triggerOfficialMenu(
    menuId: menuId,
    sessionUnitId: sessionUnitId,
  );

  Future<void> reportMenuClick({
    required String menuId,
    String? sessionUnitId,
    int? senderId,
  }) => _api.reportMenuClick(
    menuId: menuId,
    sessionUnitId: sessionUnitId,
    senderId: senderId,
  );

  Future<List<ChatMessage>> loadLocalLatest({
    required int ownerId,
    required String sessionUnitId,
    int limit = 99,
  }) => _dao.readPage(
    ownerId: ownerId,
    sessionUnitId: sessionUnitId,
    limit: limit,
  );

  Future<ChatMessage?> findLocalByServerId({
    required int ownerId,
    required String sessionUnitId,
    required int serverId,
  }) => _dao.findByServerId(
    ownerId: ownerId,
    sessionUnitId: sessionUnitId,
    serverId: serverId,
  );

  Future<ChatMessage?> findAnyByServerId(int serverId) =>
      _dao.findAnyByServerId(serverId);

  Future<ChatMessage?> fetchAndApplyUpdatedMessage({
    required int ownerId,
    required String sessionUnitId,
    required int messageId,
  }) async {
    try {
      final json = await _api.getItem(
        sessionUnitId: sessionUnitId,
        messageId: messageId,
      );
      final remoteMessage = ChatMessage.fromJson(
        json,
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
      );
      final existing = await _dao.findByServerId(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        serverId: messageId,
      );
      final merged =
          existing != null
              ? existing.copyWith(
                serverId: remoteMessage.serverId,
                score: remoteMessage.score,
                raw: <String, dynamic>{
                  ...existing.raw,
                  ...remoteMessage.raw,
                  'content': <String, dynamic>{
                    ...existing.content,
                    ...remoteMessage.content,
                  },
                },
              )
              : remoteMessage;
      _checkActive();
      await _dao.upsertAll(<ChatMessage>[merged]);
      await _updateSessionSummary(merged);
      _sessionChangeBus?.publish(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        messageIds: <int>[messageId],
      );
      return merged;
    } catch (e) {
      debugPrint('[MessageRepository] fetchAndApplyUpdatedMessage failed: $e');
      return null;
    }
  }

  Future<int> maxLocalServerId({
    required int ownerId,
    required String sessionUnitId,
  }) => _dao.maxServerId(ownerId, sessionUnitId);

  /// Returns the safe cursor for pulling new messages.
  /// Prefers the contiguous sync watermark if established; returns 0 if not yet established.
  /// F1: Never blindly promote maxServerId to watermark, as an out-of-order realtime message
  /// or send receipt would cause un-synced gaps to be skipped.
  Future<int> getLatestSyncCursor({
    required int ownerId,
    required String sessionUnitId,
  }) async {
    final watermark = await _dao.readMessageWatermark(ownerId, sessionUnitId);
    if (watermark != null && watermark > 0) {
      return watermark;
    }
    return 0;
  }

  Future<void> updateMessageWatermark({
    required int ownerId,
    required String sessionUnitId,
    required int watermark,
  }) async {
    if (watermark > 0) {
      _checkActive();
      await _dao.writeMessageWatermark(ownerId, sessionUnitId, watermark);
    }
  }

  /// Retries a failed text message in-place so its local identity and UI slot
  /// remain stable instead of inserting a duplicate bubble.
  Future<ChatMessage> retryText(ChatMessage message) async {
    if (message.messageType != 0 || message.state == 'sending') return message;
    var result = message.copyWith(state: 'sending');
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[result]);
    await _updateSessionSummary(result);
    try {
      final response = await _api.sendText(
        sessionUnitId: message.sessionUnitId,
        clientMessageId: message.clientMessageId ?? message.localId,
        text: message.text,
        quoteMessageId: _asInt(message.raw['quoteMessageId']),
      );
      final serverId = _asInt(response['idText'] ?? response['id']);
      result = result.copyWith(
        serverId: serverId,
        score: serverId == null ? result.score : messageScoreFromServerId(serverId),
        state: 'sent',
        raw: <String, dynamic>{...result.raw, ...response},
      );
    } catch (error) {
      result = result.copyWith(
        state: 'failed',
        raw: <String, dynamic>{
          ...result.raw,
          'errorMessage': '$error',
          'error': '$error',
        },
      );
    }
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[result]);
    await _updateSessionSummary(result);
    if (result.serverId != null) {
      schedulePostSendCatchUp(
        ownerId: result.ownerId,
        sessionUnitId: result.sessionUnitId,
      );
    }
    return result;
  }

  Future<SessionSummary> setRead({
    required int ownerId,
    required String sessionUnitId,
    required int messageId,
  }) async {
    final raw = await _api.setRead(
      sessionUnitId: sessionUnitId,
      messageId: messageId,
    );
    final remote = SessionSummary.fromJson(<String, dynamic>{
      ...raw,
      'ownerId': raw['ownerId'] ?? ownerId,
    });
    // Set-read is a state acknowledgement, not an authoritative peer profile
    // response. Keep destination (the AI/contact) from the local Friend when
    // that endpoint returns only session fields.
    final cachedOwner = await _currentOwnerSnapshot(ownerId);
    final friend = (remote.mergeWithLocal(
      await _sessionDao?.readById(sessionUnitId),
    )).withCurrentOwnerFallback(cachedOwner);
    await _sessionDao?.upsertAll(<SessionSummary>[friend]);
    _sessionChangeBus?.publish(ownerId: ownerId, sessionUnitId: sessionUnitId);
    return friend;
  }

  Future<Map<String, dynamic>?> _currentOwnerSnapshot(int ownerId) async {
    final owners = await _sessionDao?.readOwners();
    if (owners == null) return null;
    for (final owner in owners) {
      if (owner.id != ownerId) continue;
      return <String, dynamic>{
        'id': owner.id,
        'displayName': owner.name,
        'thumbnail': owner.imageUrl,
        'objectTypeDescription': owner.typeDescription,
      };
    }
    return null;
  }

  Future<void> deleteRemote(ChatMessage message) async {
    if (message.serverId == null) return;
    await _api.deleteMessage(
      sessionUnitId: message.sessionUnitId,
      messageId: message.serverId!,
    );
    _checkActive();
    await _dao.applySyncPage(message.ownerId, message.sessionUnitId, [
      {'messageId': message.serverId, 'syncVersion': 0, 'isDeleted': true},
    ]);
    _sessionChangeBus?.publish(
      ownerId: message.ownerId,
      sessionUnitId: message.sessionUnitId,
      messageIds: [message.serverId!],
      deletedMessageIds: [message.serverId!],
    );
  }

  Future<ChatMessage> rollback(ChatMessage message) async {
    if (message.serverId == null) throw StateError('消息尚未发送成功');
    await _api.rollback(message.serverId!);
    final updated = message.copyWith(
      raw: <String, dynamic>{
        ...message.raw,
        'isRollbacked': true,
        'rollbackTime': DateTime.now().toIso8601String(),
      },
    );
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[updated]);
    await _updateSessionSummary(updated);
    return updated;
  }

  Future<List<ChatMessage>> forward({
    required ChatMessage message,
    required List<String> targetSessionUnitIds,
  }) async {
    if (message.serverId == null) throw StateError('消息尚未发送成功');
    final values = await _api.forward(
      sessionUnitId: message.sessionUnitId,
      messageId: message.serverId!,
      targetSessionUnitIds: targetSessionUnitIds,
    );
    return values
        .map(
          (json) => ChatMessage.fromJson(
            json,
            ownerId: message.ownerId,
            sessionUnitId:
                json['sessionUnitId']?.toString() ?? message.sessionUnitId,
          ),
        )
        .toList(growable: false);
  }

  Future<void> forwardHistory({
    required String targetSessionUnitId,
    required List<int> messageIds,
  }) async {
    if (messageIds.isEmpty) throw StateError('请至少选择一条已发送消息');
    await _api.sendHistory(
      sessionUnitId: targetSessionUnitId,
      clientMessageId: '${DateTime.now().microsecondsSinceEpoch}',
      messageIds: messageIds,
    );
  }

  Future<ChatMessage> sendLink({
    required int ownerId,
    required String sessionUnitId,
    required String url,
    String? title,
    String? description,
    String? image,
    int? quoteMessageId,
    List<String>? remindList,
  }) async {
    final clientMessageId = '${DateTime.now().microsecondsSinceEpoch}';
    final maxScore = await _dao.maxScore(ownerId, sessionUnitId);
    final now = DateTime.now();
    final localMessage = ChatMessage(
      localId: clientMessageId,
      serverId: null,
      clientMessageId: clientMessageId,
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      senderSessionUnitId: sessionUnitId,
      messageType: 6,
      state: 'sending',
      score: maxScore + 1,
      createdAt: now,
      raw: <String, dynamic>{
        'messageType': 6,
        'creationTime': now.toIso8601String(),
        'content': <String, dynamic>{
          'url': url,
          if (title != null && title.isNotEmpty) 'title': title,
          if (description != null && description.isNotEmpty)
            'description': description,
          if (image != null && image.isNotEmpty) 'image': image,
        },
        'quoteMessageId': ?quoteMessageId,
        if (remindList != null && remindList.isNotEmpty)
          'remindList': remindList,
      },
    );
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[localMessage]);
    // 立即通知会话列表更新为发送中状态
    await _updateSessionSummary(localMessage);

    var result = localMessage;
    debugPrint(
      '[MessageRepository.sendLink] 发送链接消息请求 -> sessionUnitId: $sessionUnitId, '
      'ownerId: $ownerId, clientMessageId: $clientMessageId, url: $url, title: $title',
    );
    try {
      final response = await _api.sendLink(
        sessionUnitId: sessionUnitId,
        clientMessageId: clientMessageId,
        url: url,
        title: title,
        description: description,
        image: image,
        quoteMessageId: quoteMessageId,
        remindList: remindList,
      );
      final serverId = asInt(response['idText'] ?? response['id']);
      result = result.copyWith(
        serverId: serverId,
        score: serverId == null ? result.score : messageScoreFromServerId(serverId),
        state: 'sent',
        raw: <String, dynamic>{...result.raw, ...response},
      );
      debugPrint(
        '[MessageRepository.sendLink] 链接消息发送成功 -> sessionUnitId: $sessionUnitId, serverId: $serverId',
      );
    } catch (e, st) {
      debugPrint(
        '[MessageRepository.sendLink] 链接消息发送失败 -> sessionUnitId: $sessionUnitId, error: $e\n$st',
      );
      result = result.copyWith(
        state: 'failed',
        raw: <String, dynamic>{
          ...result.raw,
          'errorMessage': '$e',
          'error': '$e',
        },
      );
    }
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[result]);
    await _updateSessionSummary(result);
    if (result.serverId != null) {
      schedulePostSendCatchUp(
        ownerId: result.ownerId,
        sessionUnitId: result.sessionUnitId,
      );
    }
    return result;
  }

  Future<MessagePage> loadInitialLocal({
    required int ownerId,
    required String sessionUnitId,
    int limit = 10,
  }) async {
    final headSeg = await _dao.getHeadCoverageSegment(ownerId, sessionUnitId);
    final local =
        headSeg != null
            ? await _dao.readInitialCertifiedPage(
              ownerId: ownerId,
              sessionUnitId: sessionUnitId,
              limit: limit,
              minCertifiedServerId: headSeg.min,
              maxCertifiedServerId: headSeg.max,
              earliest: headSeg.earliest,
            )
            : await _dao.readPage(
              ownerId: ownerId,
              sessionUnitId: sessionUnitId,
              limit: limit,
            );
    // 本地无消息时，忽略 loadedAll flag，始终允许向远端拉取。
    // loadedAll=true 可能是残留状态（数据库清空、账号切换后未重置），
    // 不能用来阻断首次远端加载。
    if (local.isEmpty) {
      debugPrint(
        '[loadMessages][initial-local] session=$sessionUnitId '
        'requested=$limit added=0 → hasMore=true (ignoring loadedAll flag)',
      );
      return MessagePage(const <ChatMessage>[], true);
    }

    if (headSeg != null && !headSeg.earliest && local.length < limit) {
      return MessagePage(local, true);
    }

    // 首屏防断层：若已有连续覆盖段，扫描本地列表中的相邻服务端消息，遇空洞即截断
    final segments = await _dao.readCoverageSegments(ownerId, sessionUnitId);
    if (segments.isNotEmpty) {
      var prevServerIdx = -1;
      for (var i = 0; i < local.length; i++) {
        final sid = local[i].serverId;
        if (sid == null) continue;
        if (prevServerIdx >= 0) {
          final higherId = local[prevServerIdx].serverId!;
          final lowerId = sid;
          final covered = await _dao.hasCoverageRange(
            ownerId,
            sessionUnitId,
            minId: lowerId,
            maxId: higherId,
          );
          if (!covered) {
            return MessagePage(local.sublist(0, i), true);
          }
        }
        prevServerIdx = i;
      }
    }

    final loadedAll = await _dao.isLoadedAll(sessionUnitId);
    debugPrint(
      '[loadMessages][initial-local] session=$sessionUnitId '
      'requested=$limit added=${local.length} loadedAll=$loadedAll',
    );
    return MessagePage(local, !(loadedAll && local.length < limit));
  }

  Future<MessagePage> loadHistory({
    required int ownerId,
    required String sessionUnitId,
    int? beforeScore,
    int limit = 30,
  }) async {
    final local = await _dao.readPage(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      beforeScore: beforeScore,
      limit: limit,
    );
    debugPrint(
      '[loadMessages][local-page] session=$sessionUnitId '
      'requested=$limit added=${local.length}',
    );
    _checkActive();

    final serverItems = local.where((m) => m.serverId != null).toList(growable: false);
    final lowest = serverItems.isEmpty ? 0 : serverItems.last.serverId!;
    final highest =
        beforeScore != null
            ? serverIdFromMessageScore(beforeScore)
            : (serverItems.isEmpty ? 0 : serverItems.first.serverId!);

    var isLocalCovered = false;
    final segments = await _dao.readCoverageSegments(ownerId, sessionUnitId);
    if (segments.isNotEmpty) {
      if (beforeScore != null &&
          local.isEmpty &&
          highest > 0 &&
          segments.any((s) => s.earliest && s.max >= highest)) {
        return const MessagePage(<ChatMessage>[], false);
      }
      if (highest > 0 && lowest > 0) {
        final rangeCovered = await _dao.hasCoverageRange(
          ownerId,
          sessionUnitId,
          minId: lowest,
          maxId: highest,
        );
        final reachedEarliest = segments.any((s) => s.earliest && s.max >= highest);
        if (rangeCovered && (local.length >= limit || reachedEarliest)) {
          return MessagePage(local, !reachedEarliest || local.length >= limit);
        }
        isLocalCovered = rangeCovered;
      }
    } else {
      final covered = await _dao.readHistoryCoverage(
        ownerId,
        sessionUnitId,
        beforeScore,
      );
      if (covered != null &&
          (beforeScore != null || local.isNotEmpty) &&
          (local.length >= limit || covered['earliest'] == true)) {
        final coveredMax = covered['max'] as int? ?? 0;
        final coveredMin = covered['min'] as int? ?? 0;
        final withinUpper =
            coveredMax > 0
                ? highest <= coveredMax
                : (beforeScore != null || highest <= 0);
        isLocalCovered =
            withinUpper && (covered['earliest'] == true || lowest >= coveredMin);
        if (isLocalCovered) {
          return MessagePage(
            local,
            covered['earliest'] != true || local.length >= limit,
          );
        }
      }
    }

    // Query from the requested boundary, never from the oldest isolated cache row.
    final maxMessageId = beforeScore == null ? null : serverIdFromMessageScore(beforeScore);
    try {
      final remote = await _api.history(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: limit,
        maxMessageId: maxMessageId == 0 ? null : maxMessageId,
      );
      _checkActive();
      await _dao.upsertAll(remote.items);
      await _piggybackSenders(ownerId, sessionUnitId, remote.items);
      final hasMore = remote.hasMore ?? remote.items.length >= limit;
      if (!hasMore) await _dao.markLoadedAll(sessionUnitId, true);
      final minReturned = remote.items
          .map((m) => m.serverId ?? 0)
          .where((id) => id > 0)
          .fold<int>(0, (a, b) => a == 0 || b < a ? b : a);
      final maxReturned = remote.items.fold<int>(
        0,
        (max, m) => (m.serverId ?? 0) > max ? m.serverId! : max,
      );
      if (maxReturned > 0 || !hasMore) {
        final segMax = maxMessageId != null && maxMessageId > 0 ? maxMessageId : maxReturned;
        await _dao.recordCoverageSegment(
          ownerId,
          sessionUnitId,
          min: hasMore ? minReturned : 0,
          max: segMax,
          earliest: !hasMore,
        );
      }
      debugPrint(
        '[loadMessages][remote] session=$sessionUnitId maxMessageId=$maxMessageId '
        'received=${remote.items.length} persisted=${remote.items.length}',
      );
      final all = await _dao.readPage(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        beforeScore: beforeScore,
        limit: limit,
      );
      final ids = remote.items.map((m) => m.serverId).toSet();
      return MessagePage(
        all
            .where((m) => m.serverId == null || ids.contains(m.serverId))
            .toList(),
        hasMore,
      );
    } catch (error) {
      debugPrint(
        '[loadHistory][ERROR] session=$sessionUnitId '
        'maxMessageId=$maxMessageId error=$error',
      );
      if (error is ApiException && error.statusCode == 403) {
        // F7: Forbidden (403): Server denied history access for this sessionUnit.
        // Return local messages without permanently marking loadedAll in SQLite,
        // so that once permissions are restored, future queries can retry cleanly.
        debugPrint(
          '[loadHistory][403] session=$sessionUnitId Forbidden; returning local without marking loadedAll',
        );
        return MessagePage(local, false);
      }
      if (beforeScore != null && !isLocalCovered) {
        // Do not advance paging cursor past an uncovered gap when remote fails.
        return const MessagePage(<ChatMessage>[], true);
      }
      if (local.isNotEmpty) return MessagePage(local, true);
      rethrow;
    }
  }

  Future<MessageSliceResult> getAroundAnchorSlice({
    required int ownerId,
    required String sessionUnitId,
    required int targetServerId,
    int beforeCount = 20,
    int afterCount = 20,
  }) async {
    // 1. 本地优先查找切片
    var slice = await _dao.readAroundAnchorSlice(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      targetServerId: targetServerId,
      beforeCount: beforeCount,
      afterCount: afterCount,
    );

    ChatMessage? anchor = slice['anchor'] as ChatMessage?;
    var before = slice['before'] as List<ChatMessage>? ?? const [];
    var after = slice['after'] as List<ChatMessage>? ?? const [];

    // 2. 若本地无锚点消息，穿透拉取
    if (anchor == null) {
      try {
        final olderRemote = await _api.history(
          ownerId: ownerId,
          sessionUnitId: sessionUnitId,
          limit: beforeCount + 1,
          maxMessageId: targetServerId,
        );
        _checkActive();
        if (olderRemote.items.isNotEmpty) {
          await _dao.upsertAll(olderRemote.items);
        }

        final newerRemote = await _api.latest(
          ownerId: ownerId,
          sessionUnitId: sessionUnitId,
          limit: afterCount + 1,
          minMessageId: targetServerId,
        );
        _checkActive();
        if (newerRemote.items.isNotEmpty) {
          await _dao.upsertAll(newerRemote.items);
        }

        slice = await _dao.readAroundAnchorSlice(
          ownerId: ownerId,
          sessionUnitId: sessionUnitId,
          targetServerId: targetServerId,
          beforeCount: beforeCount,
          afterCount: afterCount,
        );
        anchor = slice['anchor'] as ChatMessage?;
        before = slice['before'] as List<ChatMessage>? ?? const [];
        after = slice['after'] as List<ChatMessage>? ?? const [];
      } catch (e) {
        debugPrint('[getAroundAnchorSlice] remote fetch error: $e');
      }
    }

    final hasMoreOlder = before.length > beforeCount;
    final validBefore = hasMoreOlder ? before.take(beforeCount).toList() : before;
    final hasMoreNewer = after.length > afterCount;
    final validAfter = hasMoreNewer ? after.take(afterCount).toList() : after;

    final chronologicalBefore = validBefore.reversed.toList();
    final combined = <ChatMessage>[
      ...chronologicalBefore,
      ?anchor,
      ...validAfter,
    ];

    final targetIndex = anchor == null ? -1 : chronologicalBefore.length;

    return MessageSliceResult(
      items: combined,
      anchor: anchor,
      targetIndex: targetIndex,
      hasMoreOlder: hasMoreOlder,
      hasMoreNewer: hasMoreNewer,
    );
  }

  Future<MessagePage> loadNewerMessages({
    required int ownerId,
    required String sessionUnitId,
    required int afterScore,
    required int afterServerId,
    int limit = 30,
  }) async {
    final local = await _dao.readNewerPage(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      afterScore: afterScore,
      limit: limit,
    );

    var isLocalCovered = false;
    final segments = await _dao.readCoverageSegments(ownerId, sessionUnitId);
    if (segments.isNotEmpty) {
      if (local.isNotEmpty) {
        final highest = local
            .where((m) => m.serverId != null)
            .fold<int>(0, (max, m) => m.serverId! > max ? m.serverId! : max);
        if (highest > 0) {
          isLocalCovered = await _dao.hasCoverageRange(
            ownerId,
            sessionUnitId,
            minId: afterServerId,
            maxId: highest,
          );
        }
        if (isLocalCovered && local.length >= limit) {
          return MessagePage(local, true);
        }
      }
    } else {
      final covered = await _dao.readHistoryCoverage(
        ownerId,
        sessionUnitId,
        afterScore,
      );
      if (covered != null && local.length >= limit) {
        final lowest = local.isEmpty ? 0 : local.first.serverId ?? 0;
        final highest = local
            .where((m) => m.serverId != null)
            .fold<int>(0, (max, m) => m.serverId! > max ? m.serverId! : max);
        final coveredMin = covered['min'] as int? ?? 0;
        final coveredMax = covered['max'] as int? ?? 0;
        isLocalCovered =
            coveredMax > 0 && highest <= coveredMax && lowest >= coveredMin;
        if (isLocalCovered) {
          return MessagePage(local, true);
        }
      }
    }

    try {
      final remote = await _api.latest(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: limit,
        minMessageId: afterServerId,
      );
      _checkActive();
      if (remote.items.isNotEmpty) {
        await _dao.upsertAll(remote.items);
        final maxRemoteId = remote.items.fold<int>(
          afterServerId,
          (max, m) => (m.serverId ?? 0) > max ? m.serverId! : max,
        );
        await _dao.recordCoverageSegment(
          ownerId,
          sessionUnitId,
          min: afterServerId,
          max: maxRemoteId,
        );
      }
      final refreshed = await _dao.readNewerPage(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        afterScore: afterScore,
        limit: limit,
      );
      final hasMore = remote.hasMore ?? remote.items.length >= limit;
      return MessagePage(refreshed, hasMore);
    } catch (e) {
      if (!isLocalCovered) {
        // Keep retryable boundary instead of advancing past an uncovered gap.
        return const MessagePage(<ChatMessage>[], true);
      }
      return MessagePage(local, true);
    }
  }

  Future<List<ChatMessage>> loadLatest({
    required int ownerId,
    required String sessionUnitId,
    required int minMessageId,
    int limit = 99,
    int maxPages = 10,
    bool refreshRecent = false,
  }) async {
    _checkActive();
    final key = '$ownerId:$sessionUnitId';
    _latestRetries.remove(key)?.cancel();
    final existing = _latestInFlight[key];
    if (existing != null) return existing;
    final task = _loadLatest(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      minMessageId: minMessageId,
      limit: limit,
      maxPages: maxPages,
      refreshRecent: refreshRecent,
    );
    _latestInFlight[key] = task;
    try {
      return await task;
    } catch (error) {
      if (!_disposed && !(error is ApiException &&
          (error.statusCode == 401 || error.statusCode == 403))) {
        _scheduleLatest(
          ownerId,
          sessionUnitId,
          minMessageId,
          limit,
          maxPages,
          refreshRecent: refreshRecent,
          delay: const Duration(seconds: 5),
        );
      }
      rethrow;
    } finally {
      if (identical(_latestInFlight[key], task)) _latestInFlight.remove(key);
    }
  }

  void _scheduleLatest(
    int owner,
    String unit,
    int cursor,
    int limit,
    int pages, {
    bool refreshRecent = false,
    Duration delay = const Duration(milliseconds: 100),
  }) {
    if (_disposed) return;
    final key = '$owner:$unit';
    _latestRetries.remove(key)?.cancel();
    _latestRetries[key] = Timer(delay, () async {
      _latestRetries.remove(key);
      if (_disposed) return;
      try {
        final persisted = await loadLatest(
          ownerId: owner,
          sessionUnitId: unit,
          minMessageId: cursor,
          limit: limit,
          maxPages: pages,
          refreshRecent: refreshRecent,
        );
        if (persisted.isNotEmpty) {
          _sessionChangeBus?.publish(
            ownerId: owner,
            sessionUnitId: unit,
            messageIds: persisted
                .map((m) => m.serverId)
                .whereType<int>()
                .toList(growable: false),
          );
        }
      } catch (error) {
        debugPrint('[MessageSync] continuation failed: $error');
        _scheduleLatest(
          owner,
          unit,
          cursor,
          limit,
          pages,
          refreshRecent: refreshRecent,
          delay: const Duration(seconds: 5),
        );
      }
    });
  }

  void scheduleMessageGapRecovery({
    required int ownerId,
    required String sessionUnitId,
    required int minMessageId,
    int limit = 30,
  }) {
    if (minMessageId <= 0) return;
    _scheduleLatest(ownerId, sessionUnitId, minMessageId, limit, 10);
  }

  Future<List<ChatMessage>> _loadLatest({
    required int ownerId,
    required String sessionUnitId,
    required int minMessageId,
    required int limit,
    required int maxPages,
    required bool refreshRecent,
  }) async {
    if (limit < 1 || maxPages < 1) {
      throw ArgumentError('Invalid sync batch size');
    }
    var cursor = minMessageId;
    final collected = <String, ChatMessage>{};
    final recentItems = <ChatMessage>[];
    var hasMore = false;
    final startedEmpty = minMessageId == 0 &&
        await _dao.maxServerId(ownerId, sessionUnitId) == 0;
    if (refreshRecent && startedEmpty) {
      // Truly empty DB entry: fetch recent snapshot first to seed initial baseline.
      final recent = await _api.history(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: limit,
      );
      recentItems.addAll(recent.items);
      _checkActive();
      if (await _dao.maxServerId(ownerId, sessionUnitId) == 0) {
        cursor = recent.items.fold<int>(0, (max, m) =>
            (m.serverId ?? 0) > max ? m.serverId! : max);
      }
    }
    var forwardWatermark = cursor;
    for (var pageIndex = 0; pageIndex < maxPages; pageIndex++) {
      final page = await _api.latest(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: limit,
        minMessageId: cursor,
      );
      _checkActive();
      hasMore = page.hasMore ?? page.items.length >= limit;
      if (page.items.isEmpty) {
        if (hasMore) throw StateError('Empty message page with more results');
        break;
      }
      if (page.items.any((m) => m.serverId == null || m.serverId! <= cursor)) {
        throw StateError('Message page did not advance');
      }
      for (final item in page.items) {
        collected[item.localId] = item;
      }
      final next = page.items
          .map((item) => item.serverId ?? 0)
          .fold<int>(cursor, (max, id) => id > max ? id : max);
      forwardWatermark = next;
      if (!hasMore || next <= cursor) break;
      cursor = next;
    }
    // When DB already had cached messages, only fetch & merge recent history after forward latest caught up.
    if (refreshRecent && !startedEmpty && !hasMore) {
      final recent = await _api.history(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: limit,
      );
      recentItems.addAll(recent.items);
      _checkActive();
    }
    if (!hasMore || startedEmpty) {
      final enforceWatermarkBound = !startedEmpty;
      for (final item in recentItems) {
        if (enforceWatermarkBound &&
            (item.serverId == null || item.serverId! > forwardWatermark)) {
          continue;
        }
        collected.putIfAbsent(item.localId, () => item);
      }
    }
    final items = collected.values.toList(growable: false);
    _checkActive();
    _checkActive();
    await _dao.upsertAll(items);
    await _piggybackSenders(ownerId, sessionUnitId, items);

    // F2: Separate forward progress and snapshot coverage.
    // Watermark ONLY advances through confirmed forward latest pages!
    // Never jump forwardWatermark based on recent snapshot when minMessageId > 0!
    if (forwardWatermark > minMessageId) {
      _checkActive();
      if (minMessageId > 0) {
        await _dao.recordCoverageSegment(
          ownerId,
          sessionUnitId,
          min: minMessageId,
          max: forwardWatermark,
        );
      }
      await _dao.writeMessageWatermark(
        ownerId,
        sessionUnitId,
        forwardWatermark,
      );
    }
    if (hasMore) {
      _scheduleLatest(
        ownerId,
        sessionUnitId,
        forwardWatermark,
        limit,
        maxPages,
        refreshRecent: refreshRecent,
      );
    }
    final persisted =
        items.isEmpty
            ? const <ChatMessage>[]
            : (await _dao.readPage(
                  ownerId: ownerId,
                  sessionUnitId: sessionUnitId,
                  limit: limit + items.length,
                ))
                .where(
                  (item) => collected.values.any(
                    (incoming) => incoming.serverId == item.serverId,
                  ),
                )
                .toList(growable: false);
    final persistedMaxMessageId = await _dao.maxServerId(
      ownerId,
      sessionUnitId,
    );
    if (persisted.isNotEmpty) {
      final newest = [...persisted]
        ..sort((a, b) => (b.serverId ?? 0).compareTo(a.serverId ?? 0));
      await _updateSessionSummary(newest.first);
    }
    debugPrint(
      '[loadMessages][latest] session=$sessionUnitId minMessageId=$minMessageId '
      'received=${items.length} persistedMaxMessageId=$persistedMaxMessageId',
    );
    return persisted;
  }

  Future<ChatMessage> sendText({
    required int ownerId,
    required String sessionUnitId,
    required String text,
    ChatMessage? quote,
    List<String> remindList = const <String>[],
    String? clientMessageId,
  }) async {
    final clientId =
        (clientMessageId != null && clientMessageId.isNotEmpty)
            ? clientMessageId
            : '${DateTime.now().microsecondsSinceEpoch}';
    final maxScore = await _dao.maxScore(ownerId, sessionUnitId);
    var local = ChatMessage(
      localId: clientId,
      serverId: null,
      clientMessageId: clientId,
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      senderSessionUnitId: sessionUnitId,
      messageType: 0,
      state: 'sending',
      score: maxScore + 1,
      createdAt: DateTime.now(),
      raw: <String, dynamic>{
        'messageType': 0,
        'content': <String, dynamic>{'text': text},
        if (quote?.serverId != null) 'quoteMessageId': quote!.serverId,
        if (quote != null) 'quoteMessage': quote.raw,
        if (remindList.isNotEmpty) 'remindList': remindList,
      },
    );
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[local]);
    // 立即通知会话列表更新为发送中状态
    await _updateSessionSummary(local);
    try {
      final response = await _api.sendText(
        sessionUnitId: sessionUnitId,
        clientMessageId: clientId,
        text: text,
        quoteMessageId: quote?.serverId,
        remindList: remindList,
      );
      final serverId =
          response['id'] is num
              ? (response['id'] as num).toInt()
              : int.tryParse('${response['id']}');
      local = local.copyWith(
        serverId: serverId,
        score: serverId == null ? local.score : messageScoreFromServerId(serverId),
        state: 'sent',
        raw: <String, dynamic>{
          ...local.raw,
          ...response,
          if (response['quoteMessage'] == null && quote != null)
            'quoteMessage': quote.raw,
        },
      );
    } catch (error) {
      local = local.copyWith(
        state: 'failed',
        raw: <String, dynamic>{
          ...local.raw,
          'errorMessage': '$error',
          'error': '$error',
        },
      );
    }
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[local]);
    await _updateSessionSummary(local);
    if (local.serverId != null) {
      schedulePostSendCatchUp(
        ownerId: local.ownerId,
        sessionUnitId: local.sessionUnitId,
      );
    }
    return local;
  }

  Future<ChatMessage?> applyRealtimePayload({
    required int ownerId,
    required String sessionUnitId,
    required Object? payload,
  }) async {
    final json = _findRealtimeMessage(payload);
    if (json == null) return null;
    final payloadSessionId = firstNonEmpty(<Object?>[
      json['sessionUnitId'],
      asMap(json['sessionUnit'])['id'],
    ]);
    if (payloadSessionId.isNotEmpty && payloadSessionId != sessionUnitId) {
      return null;
    }
    final incoming = ChatMessage.fromJson(
      json,
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
    );
    // SignalR can replay the same durable message after a reconnect. Only a
    // previously unseen incoming message may increase the local unread badge.
    final existing =
        incoming.serverId != null
            ? await _dao.findByServerId(
              ownerId: ownerId,
              sessionUnitId: sessionUnitId,
              serverId: incoming.serverId!,
            )
            : null;
    // Withdrawal events contain identity and state, not the original content.
    // Preserve the local row, sender, timestamp and media metadata.
    if (incoming.isRollbacked && existing == null) {
      // A notification cannot make a locally deleted or never-loaded message
      // visible again. The authoritative history API supplies visible rows.
      final friend = await _sessionDao?.readById(sessionUnitId);
      final last = asMap(friend?.raw['lastMessage']);
      if (incoming.serverId != null &&
          _asInt(last['id'] ?? last['messageId']) == incoming.serverId) {
        await _updateSessionSummary(incoming);
      }
      return null;
    }
    final message =
        existing != null && incoming.isRollbacked
            ? existing.copyWith(
              raw: <String, dynamic>{
                ...existing.raw,
                'isRollbacked': true,
                'rollbackTime':
                    json['rollbackTime'] ?? existing.raw['rollbackTime'],
              },
            )
            : existing?.isRollbacked == true
            ? existing!
            : incoming;
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[message]);
    final persisted =
        message.serverId == null
            ? message
            : await _dao.findByServerId(
                  ownerId: ownerId,
                  sessionUnitId: sessionUnitId,
                  serverId: message.serverId!,
                ) ??
                message;
    await _updateSessionSummary(
      persisted,
      incrementUnreadBadge:
          !persisted.isMine && existing == null && !persisted.isRollbacked,
    );
    return persisted;
  }

  /// Stores a realtime message even when its chat page is not open. The
  /// session cache supplies the authoritative local owner association.
  Future<ChatMessage?> applyRealtimePayloadFromCachedSession(
    Object? payload, {
    String? sessionUnitId,
  }) async {
    final json = _findRealtimeMessage(payload);
    if (json == null) return null;
    final resolvedSessionUnitId =
        sessionUnitId ??
        firstNonEmpty(<Object?>[
          json['sessionUnitId'],
          asMap(json['sessionUnit'])['id'],
        ]);
    if (resolvedSessionUnitId.isEmpty) return null;
    final session = await _sessionDao?.readById(resolvedSessionUnitId);
    final ownerId = session?.ownerId;
    if (ownerId == null) return null;
    return applyRealtimePayload(
      ownerId: ownerId,
      sessionUnitId: resolvedSessionUnitId,
      payload: json,
    );
  }

  Future<ChatMessage> createLocalImage({
    required int ownerId,
    required String sessionUnitId,
    required SelectedFile file,
    int? width,
    int? height,
  }) async {
    final clientId = '${DateTime.now().microsecondsSinceEpoch}';
    final maxScore = await _dao.maxScore(ownerId, sessionUnitId);
    final now = DateTime.now();
    final message = ChatMessage(
      localId: clientId,
      serverId: null,
      clientMessageId: clientId,
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      senderSessionUnitId: sessionUnitId,
      messageType: 2,
      state: 'sending',
      score: maxScore + 1,
      createdAt: now,
      raw: <String, dynamic>{
        'messageType': 2,
        'creationTime': now.toIso8601String(),
        'content': <String, dynamic>{
          'fileName': file.name,
          'contentType': file.mimeType ?? 'image/jpeg',
          'size': file.size,
          'suffix': file.extension == null ? '' : '.${file.extension}',
          if (file.originalPath != null) 'path': file.originalPath,
          if (width != null && width > 0) 'width': width,
          if (height != null && height > 0) 'height': height,
        },
      },
    );
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[message]);
    await _updateSessionSummary(message);
    return message;
  }

  Future<ChatMessage> createLocalVideo({
    required int ownerId,
    required String sessionUnitId,
    required SelectedFile file,
    int? width,
    int? height,
    int? durationMs,
    String? localThumbnailPath,
  }) async {
    final clientId = '${DateTime.now().microsecondsSinceEpoch}';
    final maxScore = await _dao.maxScore(ownerId, sessionUnitId);
    final now = DateTime.now();
    final message = ChatMessage(
      localId: clientId,
      serverId: null,
      clientMessageId: clientId,
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      senderSessionUnitId: sessionUnitId,
      messageType: 4,
      state: 'sending',
      score: maxScore + 1,
      createdAt: now,
      raw: <String, dynamic>{
        'messageType': 4,
        'creationTime': now.toIso8601String(),
        'content': <String, dynamic>{
          'fileName': file.name,
          'contentType': file.mimeType ?? 'video/mp4',
          'size': file.size,
          'suffix': file.extension == null ? '' : '.${file.extension}',
          'url': file.originalUri.toString(),
          if (file.originalPath != null) 'path': file.originalPath,
          if (width != null && width > 0) 'width': width,
          if (height != null && height > 0) 'height': height,
          if (durationMs != null && durationMs > 0) 'duration': durationMs / 1000.0,
          if (durationMs != null && durationMs > 0) 'durationMs': durationMs,
          if (localThumbnailPath != null && localThumbnailPath.isNotEmpty)
            'localThumbnailPath': localThumbnailPath,
        },
      },
    );
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[message]);
    await _updateSessionSummary(message);
    return message;
  }

  Future<ChatMessage> sendLocalImage({
    required ChatMessage local,
    required SelectedFile file,
    Map<String, Object?>? extraFields,
    void Function(int sent, int total)? onProgress,
  }) => _sendLocalUpload(
    local: local,
    file: file,
    messageType: 2,
    extraFields: extraFields,
    onProgress: onProgress,
  );

  Future<ChatMessage> sendLocalVideo({
    required ChatMessage local,
    required SelectedFile file,
    Map<String, Object?>? extraFields,
    Map<String, MultipartUploadFile>? extraFiles,
    void Function(int sent, int total)? onProgress,
  }) => _sendLocalUpload(
    local: local,
    file: file,
    messageType: 4,
    extraFields: extraFields,
    extraFiles: extraFiles,
    onProgress: onProgress,
  );

  Future<ChatMessage> _sendLocalUpload({
    required ChatMessage local,
    required SelectedFile file,
    required int messageType,
    Map<String, Object?>? extraFields,
    Map<String, MultipartUploadFile>? extraFiles,
    void Function(int sent, int total)? onProgress,
  }) async {
    var result = local;
    try {
      final response = await _api.sendUploadFile(
        sessionUnitId: local.sessionUnitId,
        fileName: file.name,
        fileLength: file.size,
        openRead: file.readAsByteStream,
        messageType: messageType,
        extraFields: extraFields,
        extraFiles: extraFiles,
        onProgress: onProgress,
        chatObjectId: local.raw['senderId']?.toString(),
        clientUploadId: local.clientMessageId,
        clientMessageId: local.clientMessageId,
      );
      final serverId = asInt(response['idText'] ?? response['id']);
      result = local.copyWith(
        serverId: serverId,
        score: serverId == null ? local.score : messageScoreFromServerId(serverId),
        state: 'sent',
        raw: <String, dynamic>{
          ...response,
          'messageType': messageType,
          'content': <String, dynamic>{
            ...local.content,
            ...asMap(response['content']),
          },
        },
      );
    } catch (error) {
      result = local.copyWith(
        state: 'failed',
        raw: <String, dynamic>{
          ...local.raw,
          'errorMessage': '$error',
          'error': '$error',
        },
      );
    }
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[result]);
    await _updateSessionSummary(result);
    if (result.serverId != null) {
      schedulePostSendCatchUp(
        ownerId: result.ownerId,
        sessionUnitId: result.sessionUnitId,
      );
    }
    return result;
  }

  Future<ChatMessage> createLocalFile({
    required int ownerId,
    required String sessionUnitId,
    required SelectedFile file,
  }) async {
    final clientId = '${DateTime.now().microsecondsSinceEpoch}';
    final maxScore = await _dao.maxScore(ownerId, sessionUnitId);
    final now = DateTime.now();
    final message = ChatMessage(
      localId: clientId,
      serverId: null,
      clientMessageId: clientId,
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      senderSessionUnitId: sessionUnitId,
      messageType: 5,
      state: 'sending',
      score: maxScore + 1,
      createdAt: now,
      raw: <String, dynamic>{
        'messageType': 5,
        'creationTime': now.toIso8601String(),
        'content': <String, dynamic>{
          'fileName': file.name,
          'contentType': file.mimeType ?? 'application/octet-stream',
          'size': file.size,
          'suffix': file.extension == null ? '' : '.${file.extension}',
          if (file.originalPath != null) 'path': file.originalPath,
        },
      },
    );
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[message]);
    await _updateSessionSummary(message);
    debugPrint(
      '[sendFile][local] session=$sessionUnitId localId=$clientId '
      'name=${file.name} size=${file.size} state=sending',
    );
    return message;
  }

  Future<ChatMessage> createLocalVoice({
    required int ownerId,
    required String sessionUnitId,
    required SelectedFile file,
    required Duration duration,
  }) async {
    final clientId = '${DateTime.now().microsecondsSinceEpoch}';
    final maxScore = await _dao.maxScore(ownerId, sessionUnitId);
    final now = DateTime.now();
    final message = ChatMessage(
      localId: clientId,
      serverId: null,
      clientMessageId: clientId,
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      senderSessionUnitId: sessionUnitId,
      messageType: 3,
      state: 'sending',
      score: maxScore + 1,
      createdAt: now,
      raw: <String, dynamic>{
        'messageType': 3,
        'creationTime': now.toIso8601String(),
        'content': <String, dynamic>{
          'fileName': file.name,
          'contentType': file.mimeType ?? 'audio/mp4',
          'size': file.size,
          'time': duration.inMilliseconds,
          'suffix': file.extension == null ? '' : '.${file.extension}',
          if (file.originalPath != null) 'path': file.originalPath,
        },
      },
    );
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[message]);
    await _updateSessionSummary(message);
    debugPrint(
      '[sendVoice][local] session=$sessionUnitId localId=$clientId '
      'durationMs=${duration.inMilliseconds} state=sending',
    );
    return message;
  }

  Future<ChatMessage> sendLocalVoice({
    required ChatMessage local,
    required SelectedFile file,
    Duration? duration,
  }) async {
    var result = local;
    final resolvedDuration = duration ?? local.audioDuration;
    final durationSeconds =
        resolvedDuration.inSeconds <= 0 && resolvedDuration.inMilliseconds > 0
            ? (resolvedDuration.inMilliseconds / 1000).ceil()
            : resolvedDuration.inSeconds;
    try {
      final response = await _api.sendUploadFile(
        sessionUnitId: local.sessionUnitId,
        fileName: file.name,
        fileLength: file.size,
        openRead: file.readAsByteStream,
        messageType: 3,
        extraFields: <String, Object?>{
          'durationMs': resolvedDuration.inMilliseconds,
        },
        chatObjectId: local.raw['senderId']?.toString(),
        clientUploadId: local.clientMessageId,
        clientMessageId: local.clientMessageId,
      );
      final serverId =
          response['id'] is num
              ? (response['id'] as num).toInt()
              : int.tryParse('${response['id']}');
      result = local.copyWith(
        serverId: serverId,
        score: serverId == null ? local.score : messageScoreFromServerId(serverId),
        state: 'sent',
        raw: <String, dynamic>{
          ...response,
          'messageType': 3,
          'content': <String, dynamic>{
            ...local.content,
            ...?response['content'] as Map<String, dynamic>?,
            'duration': durationSeconds,
            'time': resolvedDuration.inMilliseconds,
          },
        },
      );
      debugPrint(
        '[sendVoice][remote] session=${local.sessionUnitId} '
        'localId=${local.localId} serverId=$serverId duration=$durationSeconds state=sent',
      );
    } catch (error) {
      result = local.copyWith(
        state: 'failed',
        raw: <String, dynamic>{
          ...local.raw,
          'errorMessage': '$error',
          'error': '$error',
        },
      );
      debugPrint(
        '[sendVoice][failed] session=${local.sessionUnitId} '
        'localId=${local.localId} error=$error',
      );
    }
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[result]);
    await _updateSessionSummary(result);
    if (result.serverId != null) {
      schedulePostSendCatchUp(
        ownerId: result.ownerId,
        sessionUnitId: result.sessionUnitId,
      );
    }
    return result;
  }

  Future<ChatMessage> sendLocalFile({
    required ChatMessage local,
    required SelectedFile file,
  }) async {
    var result = local;
    try {
      final response = await _api.sendUploadFile(
        sessionUnitId: local.sessionUnitId,
        fileName: file.name,
        fileLength: file.size,
        openRead: file.readAsByteStream,
        chatObjectId: local.raw['senderId']?.toString(),
        clientUploadId: local.clientMessageId,
        clientMessageId: local.clientMessageId,
      );
      final serverId =
          response['id'] is num
              ? (response['id'] as num).toInt()
              : int.tryParse('${response['id']}');
      final preservedLocalPath =
          (file.originalPath != null && file.originalPath!.isNotEmpty)
              ? file.originalPath!
              : local.localFilePath;
      final responseContent =
          response['content'] is Map
              ? Map<String, dynamic>.from(response['content'] as Map)
              : <String, dynamic>{};
      if (preservedLocalPath != null && preservedLocalPath.isNotEmpty) {
        responseContent.putIfAbsent('path', () => preservedLocalPath);
      }
      final mergedRaw = <String, dynamic>{
        ...response,
        if (response['content'] is Map ||
            (preservedLocalPath != null && preservedLocalPath.isNotEmpty))
          'content': responseContent,
        if (preservedLocalPath != null && preservedLocalPath.isNotEmpty)
          'localFilePath': preservedLocalPath,
      };
      result = local.copyWith(
        serverId: serverId,
        score: serverId == null ? local.score : messageScoreFromServerId(serverId),
        state: 'sent',
        raw: mergedRaw,
      );
      debugPrint(
        '[sendFile][remote] session=${local.sessionUnitId} '
        'localId=${local.localId} serverId=$serverId state=sent',
      );
    } catch (error) {
      result = local.copyWith(
        state: 'failed',
        raw: <String, dynamic>{
          ...local.raw,
          'errorMessage': '$error',
          'error': '$error',
        },
      );
      debugPrint(
        '[sendFile][failed] session=${local.sessionUnitId} '
        'localId=${local.localId} error=$error',
      );
    }
    _checkActive();
    await _dao.upsertAll(<ChatMessage>[result]);
    await _updateSessionSummary(result);
    if (result.serverId != null) {
      schedulePostSendCatchUp(
        ownerId: result.ownerId,
        sessionUnitId: result.sessionUnitId,
      );
    }
    return result;
  }

  Future<void> _updateSessionSummary(
    ChatMessage message, {
    bool incrementUnreadBadge = false,
  }) async {
    final rawMessage = Map<String, dynamic>.from(message.raw);
    rawMessage['state'] = message.state;
    rawMessage['clientMessageId'] = message.clientMessageId;
    rawMessage['messageType'] = message.messageType;
    await _sessionDao?.updateLastMessage(
      ownerId: message.ownerId,
      sessionUnitId: message.sessionUnitId,
      message: rawMessage,
      incrementUnreadBadge: incrementUnreadBadge,
    );
    _sessionChangeBus?.publish(
      ownerId: message.ownerId,
      sessionUnitId: message.sessionUnitId,
      messageId: message.serverId,
    );
  }

  /// 唯一合法计算 latest(minMessageId) 的方法：只取最高权威连续覆盖段 S_head 的右端点（兼容旧版已落库 watermark）。
  Future<int?> resolveLatestMinMessageId({
    required int ownerId,
    required String sessionUnitId,
  }) async {
    final head = await _dao.getHeadCoverageSegment(ownerId, sessionUnitId);
    if (head != null && head.max > 0) return head.max;
    final legacyWatermark = await _dao.readMessageWatermark(ownerId, sessionUnitId);
    if (legacyWatermark != null && legacyWatermark > 0) return legacyWatermark;
    return null;
  }

  /// 一页分流：增量 <= 1 页直接拼接（appended）；> 1 页立即拉最新页替换（replaced），支持弱网降级。
  Future<MessageLatestSyncResult> syncLatestOnEnter({
    required int ownerId,
    required String sessionUnitId,
    int pageSize = 30,
  }) {
    final key = '$ownerId:$sessionUnitId';
    final existing = _syncLatestInFlight[key];
    if (existing != null) return existing;
    final future = _syncLatestOnEnterImpl(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
      pageSize: pageSize,
    );
    unawaited(
      future.then<void>((_) {
        if (!_disposed && _recoveringGaps.add(key)) {
          unawaited(
            _bridgeLatestGap(
              ownerId,
              sessionUnitId,
              pageSize,
            ).whenComplete(() => _recoveringGaps.remove(key)),
          );
        }
      }, onError: (Object _) {}),
    );
    _syncLatestInFlight[key] = future;
    future.whenComplete(() {
      if (identical(_syncLatestInFlight[key], future)) {
        _syncLatestInFlight.remove(key);
      }
    });
    return future;
  }

  // Reconnect can leave two confirmed ranges: the forward probe and the
  // recent snapshot. Resume at the lower range even after an app restart.
  Future<void> _bridgeLatestGap(int owner, String unit, int pageSize) async {
    try {
      final segments = await _dao.readCoverageSegments(owner, unit);
      if (segments.length < 2 || _disposed) return;
      segments.sort((a, b) => b.max.compareTo(a.max));
      final target = segments.first.min;
      var cursor = segments[1].max;
      // Keep first paint independent. Persist one confirmed page at a time;
      // another reconnect can resume a large or interrupted gap.
      for (var i = 0; i < 10 && cursor > 0 && cursor < target; i++) {
        _checkActive();
        final page = await _api.latest(
          ownerId: owner,
          sessionUnitId: unit,
          minMessageId: cursor,
          limit: pageSize,
        );
        _checkActive();
        final items = page.items
            .where((m) => (m.serverId ?? 0) > cursor)
            .toList();
        if (items.isEmpty) return;
        final ids = items.map((m) => m.serverId!).toList();
        final next = ids.reduce((a, b) => a > b ? a : b);
        await _dao.upsertAll(items);
        await _piggybackSenders(owner, unit, items);
        await _dao.recordCoverageSegment(owner, unit, min: cursor, max: next);
        _sessionChangeBus?.publish(
          ownerId: owner,
          sessionUnitId: unit,
          messageIds: ids,
        );
        cursor = next;
        if (page.hasMore == false) return;
      }
    } catch (error) {
      if (!_disposed) {
        debugPrint('[MessageSync] gap recovery deferred: ${error.runtimeType}');
      }
    }
  }

  Future<MessageLatestSyncResult> _syncLatestOnEnterImpl({
    required int ownerId,
    required String sessionUnitId,
    int pageSize = 30,
  }) async {
    _checkActive();
    final minId = await resolveLatestMinMessageId(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
    );

    // 1. 冷会话：直接调 history(limit=pageSize) 建段
    if (minId == null) {
      try {
        final history = await _api.history(
          ownerId: ownerId,
          sessionUnitId: sessionUnitId,
          limit: pageSize,
        );
        _checkActive();
        if (history.items.isEmpty) return const MessageLatestSyncResult.noop();
        await _dao.upsertAll(history.items);
        await _piggybackSenders(ownerId, sessionUnitId, history.items);
        final hasMore = history.hasMore ?? history.items.length >= pageSize;
        final minReturned = history.items
            .map((m) => m.serverId ?? 0)
            .where((id) => id > 0)
            .fold<int>(0, (a, b) => a == 0 || b < a ? b : a);
        final maxReturned = history.items.fold<int>(
          0,
          (max, m) => (m.serverId ?? 0) > max ? m.serverId! : max,
        );
        if (maxReturned > 0) {
          await _dao.recordCoverageSegment(
            ownerId,
            sessionUnitId,
            min: hasMore ? minReturned : 0,
            max: maxReturned,
            earliest: !hasMore,
          );
          await _dao.writeMessageWatermark(ownerId, sessionUnitId, maxReturned);
        }
        final tail = await _catchUpTailAfterSync(
          ownerId: ownerId,
          sessionUnitId: sessionUnitId,
          baseServerId: maxReturned > 0 ? maxReturned : null,
          pageSize: pageSize,
        );
        final unsent = await _dao.readUnsentMessages(ownerId, sessionUnitId);
        return MessageLatestSyncResult(
          mode: MessageLatestSyncMode.replaced,
          items: _mergeSyncItems(history.items, tail.extraItems, unsent),
          hasMoreOlder: hasMore,
          headServerId: tail.headServerId ?? (maxReturned > 0 ? maxReturned : null),
        );
      } catch (e) {
        debugPrint('[syncLatestOnEnter][cold-error] $e');
        return const MessageLatestSyncResult.noop();
      }
    }

    // 2. 热会话：从 B_head 探测一页 latest(minMessageId=minId, limit=pageSize)
    late final List<ChatMessage> probeItems;
    late final bool probeHasMore;
    try {
      final probe = await _api.latest(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: pageSize,
        minMessageId: minId,
      );
      _checkActive();
      probeItems = probe.items;
      probeHasMore = probe.hasMore ?? probe.items.length >= pageSize;
    } catch (e) {
      debugPrint('[syncLatestOnEnter][latest-error] minId=$minId error=$e');
      return const MessageLatestSyncResult.noop();
    }

    final validProbe = probeItems
        .where((m) => m.serverId != null && m.serverId! > minId)
        .toList(growable: false);

    // 分支 A：增量 <= 1 页 -> 单事务落库合并覆盖段并拼接
    if (!probeHasMore) {
      if (validProbe.isEmpty) return const MessageLatestSyncResult.noop();
      await _dao.upsertAll(validProbe);
      await _piggybackSenders(ownerId, sessionUnitId, validProbe);
      final maxProbe = validProbe.fold<int>(
        minId,
        (max, m) => (m.serverId ?? 0) > max ? m.serverId! : max,
      );
      await _dao.recordCoverageSegment(
        ownerId,
        sessionUnitId,
        min: minId,
        max: maxProbe,
      );
      await _dao.writeMessageWatermark(ownerId, sessionUnitId, maxProbe);
      return MessageLatestSyncResult(
        mode: MessageLatestSyncMode.appended,
        items: validProbe,
        hasMoreOlder: true,
        headServerId: maxProbe,
      );
    }

    // 分支 B：增量 > 1 页 -> 拉取最新一页 history(pageSize) 替换；若 history 失败，降级提交 probeItems
    Future<MessageLatestSyncResult> commitProbeFallback() async {
      if (validProbe.isEmpty) return const MessageLatestSyncResult.noop();
      await _dao.upsertAll(validProbe);
      await _piggybackSenders(ownerId, sessionUnitId, validProbe);
      final maxProbe = validProbe.fold<int>(
        minId,
        (max, m) => (m.serverId ?? 0) > max ? m.serverId! : max,
      );
      await _dao.recordCoverageSegment(
        ownerId,
        sessionUnitId,
        min: minId,
        max: maxProbe,
      );
      await _dao.writeMessageWatermark(ownerId, sessionUnitId, maxProbe);
      scheduleMessageGapRecovery(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        minMessageId: maxProbe,
        limit: pageSize,
      );
      return MessageLatestSyncResult(
        mode: MessageLatestSyncMode.appended,
        items: validProbe,
        hasMoreOlder: true,
        headServerId: maxProbe,
      );
    }

    try {
      final history = await _api.history(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: pageSize,
      );
      _checkActive();
      if (history.items.isEmpty) return await commitProbeFallback();

      var gapLowerBound = minId;
      if (validProbe.isNotEmpty) {
        await _dao.upsertAll(validProbe);
        await _piggybackSenders(ownerId, sessionUnitId, validProbe);
        final maxProbe = validProbe.fold<int>(
          minId,
          (max, m) => (m.serverId ?? 0) > max ? m.serverId! : max,
        );
        if (maxProbe > gapLowerBound) {
          gapLowerBound = maxProbe;
        }
        await _dao.recordCoverageSegment(
          ownerId,
          sessionUnitId,
          min: minId,
          max: maxProbe,
        );
      }

      await _dao.upsertAll(history.items);
      await _piggybackSenders(ownerId, sessionUnitId, history.items);
      final histHasMore = history.hasMore ?? history.items.length >= pageSize;
      final minHist = history.items
          .map((m) => m.serverId ?? 0)
          .where((id) => id > 0)
          .fold<int>(0, (a, b) => a == 0 || b < a ? b : a);
      final maxHist = history.items.fold<int>(
        0,
        (max, m) => (m.serverId ?? 0) > max ? m.serverId! : max,
      );
      if (maxHist > 0) {
        await _dao.recordCoverageSegment(
          ownerId,
          sessionUnitId,
          min: histHasMore ? minHist : 0,
          max: maxHist,
          earliest: !histHasMore,
        );
        await _dao.writeMessageWatermark(ownerId, sessionUnitId, maxHist);
      }
      if (minHist > gapLowerBound + 1) {
        unawaited(
          _backfillGapRange(
            ownerId: ownerId,
            sessionUnitId: sessionUnitId,
            lowerBoundId: gapLowerBound,
            upperCursorId: minHist,
            pageSize: pageSize,
          ),
        );
      }
      final tail = await _catchUpTailAfterSync(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        baseServerId: maxHist > 0 ? maxHist : null,
        pageSize: pageSize,
      );
      final unsent = await _dao.readUnsentMessages(ownerId, sessionUnitId);
      return MessageLatestSyncResult(
        mode: MessageLatestSyncMode.replaced,
        items: _mergeSyncItems(history.items, tail.extraItems, unsent),
        hasMoreOlder: histHasMore,
        headServerId: tail.headServerId ?? (maxHist > 0 ? maxHist : null),
      );
    } catch (e) {
      debugPrint('[syncLatestOnEnter][history-fallback] $e');
      return await commitProbeFallback();
    }
  }

  Future<void> _backfillGapRange({
    required int ownerId,
    required String sessionUnitId,
    required int lowerBoundId,
    required int upperCursorId,
    int pageSize = 30,
  }) async {
    if (_disposed || upperCursorId <= lowerBoundId + 1) return;
    final key = '$ownerId:$sessionUnitId';
    if (!_recoveringGaps.add(key)) return;
    try {
      const maxGapBackfillPages = 20;
      var cursor = upperCursorId;
      for (var pageIndex = 0; pageIndex < maxGapBackfillPages; pageIndex++) {
        if (_disposed) break;
        late final dynamic page;
        try {
          page = await _api.history(
            ownerId: ownerId,
            sessionUnitId: sessionUnitId,
            limit: pageSize,
            maxMessageId: cursor,
          );
        } catch (e) {
          debugPrint('[backfillGapRange][error] cursor=$cursor error=$e');
          break;
        }
        final List<ChatMessage> items = page.items;
        if (_disposed || items.isEmpty) break;
        await _dao.upsertAll(items);
        await _piggybackSenders(ownerId, sessionUnitId, items);
        final pageMin = items
            .map((m) => m.serverId ?? 0)
            .where((id) => id > 0)
            .fold<int>(0, (a, b) => a == 0 || b < a ? b : a);
        final bool hasMore = page.hasMore ?? items.length >= pageSize;
        if (pageMin > 0) {
          await _dao.recordCoverageSegment(
            ownerId,
            sessionUnitId,
            min: hasMore ? pageMin : 0,
            max: cursor,
            earliest: !hasMore,
          );
        }
        if (pageMin <= 0 || pageMin >= cursor || pageMin <= lowerBoundId || !hasMore) {
          break;
        }
        cursor = pageMin;
      }
    } finally {
      _recoveringGaps.remove(key);
    }
  }

  List<ChatMessage> _mergeSyncItems(
    List<ChatMessage> primary,
    List<ChatMessage> extra, [
    List<ChatMessage> unsent = const <ChatMessage>[],
  ]) {
    if (extra.isEmpty && unsent.isEmpty) return primary;
    final byKey = <String, ChatMessage>{};
    for (final m in primary) {
      byKey[m.localId] = m;
    }
    for (final m in extra) {
      byKey[m.localId] = m;
    }
    for (final m in unsent) {
      byKey.putIfAbsent(m.localId, () => m);
    }
    return byKey.values.toList(growable: false);
  }

  Future<({List<ChatMessage> extraItems, int? headServerId})> _catchUpTailAfterSync({
    required int ownerId,
    required String sessionUnitId,
    required int? baseServerId,
    int pageSize = 30,
  }) async {
    if (baseServerId == null || baseServerId <= 0) {
      return (extraItems: const <ChatMessage>[], headServerId: baseServerId);
    }
    final maxLocal = await _dao.maxServerId(ownerId, sessionUnitId);
    if (maxLocal <= baseServerId) {
      return (extraItems: const <ChatMessage>[], headServerId: baseServerId);
    }

    Future<({List<ChatMessage> extraItems, int? headServerId})> fallbackLocalTail() async {
      final recent = await _dao.readPage(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: 50,
      );
      final localTail = recent
          .where((m) => m.serverId != null && m.serverId! > baseServerId)
          .toList(growable: false);
      return (extraItems: localTail, headServerId: baseServerId);
    }

    try {
      final res = await _api.latest(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: pageSize,
        minMessageId: baseServerId,
      );
      _checkActive();
      final valid = res.items
          .where((m) => m.serverId != null && m.serverId! > baseServerId)
          .toList(growable: false);
      if (valid.isEmpty) {
        return await fallbackLocalTail();
      }
      await _dao.upsertAll(valid);
      await _piggybackSenders(ownerId, sessionUnitId, valid);
      final maxTail = valid.fold<int>(
        baseServerId,
        (max, m) => (m.serverId ?? 0) > max ? m.serverId! : max,
      );
      await _dao.recordCoverageSegment(
        ownerId,
        sessionUnitId,
        min: baseServerId,
        max: maxTail,
      );
      await _dao.writeMessageWatermark(ownerId, sessionUnitId, maxTail);
      final recent = await _dao.readPage(
        ownerId: ownerId,
        sessionUnitId: sessionUnitId,
        limit: 30,
      );
      final trailing = recent
          .where((m) => m.serverId != null && m.serverId! > maxTail)
          .toList(growable: false);
      return (
        extraItems: _mergeSyncItems(valid, trailing),
        headServerId: maxTail,
      );
    } catch (e) {
      debugPrint('[catchUpTailAfterSync][fallback] base=$baseServerId error=$e');
      return await fallbackLocalTail();
    }
  }

  int? _asInt(Object? value) =>
      value is num ? value.toInt() : int.tryParse('$value');

  /// 清除指定会话的本机已同步消息与覆盖段缓存，并立即从服务端重拉最新权威消息校准（不触碰服务端历史游标）。
  Future<MessageLatestSyncResult> resyncSessionMessages({
    required int ownerId,
    required String sessionUnitId,
  }) async {
    await _dao.clearSyncedSessionMessages(ownerId, sessionUnitId);
    final result = await syncLatestOnEnter(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
    );
    _sessionChangeBus?.publish(
      ownerId: ownerId,
      sessionUnitId: sessionUnitId,
    );
    return result;
  }
}

enum MessageLatestSyncMode { noop, appended, replaced }

class MessageLatestSyncResult {
  const MessageLatestSyncResult({
    required this.mode,
    this.items = const <ChatMessage>[],
    this.hasMoreOlder = true,
    this.headServerId,
  });

  const MessageLatestSyncResult.noop()
    : mode = MessageLatestSyncMode.noop,
      items = const <ChatMessage>[],
      hasMoreOlder = true,
      headServerId = null;

  final MessageLatestSyncMode mode;
  final List<ChatMessage> items;
  final bool hasMoreOlder;
  final int? headServerId;
}

class MessagePage {
  const MessagePage(this.items, this.hasMore);
  final List<ChatMessage> items;
  final bool hasMore;
}

class MessageSliceResult {
  const MessageSliceResult({
    required this.items,
    required this.anchor,
    required this.targetIndex,
    required this.hasMoreOlder,
    required this.hasMoreNewer,
  });

  final List<ChatMessage> items;
  final ChatMessage? anchor;
  final int targetIndex;
  final bool hasMoreOlder;
  final bool hasMoreNewer;
}

Map<String, dynamic>? _findRealtimeMessage(Object? value) {
  if (value is Map) {
    final map = Map<String, dynamic>.from(value);
    if (map['id'] != null &&
        (map['messageType'] != null || map['content'] != null)) {
      return map;
    }
    for (final child in map.values) {
      final found = _findRealtimeMessage(child);
      if (found != null) return found;
    }
  } else if (value is List) {
    for (final child in value) {
      final found = _findRealtimeMessage(child);
      if (found != null) return found;
    }
  }
  return null;
}
