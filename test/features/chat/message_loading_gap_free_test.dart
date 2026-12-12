import 'dart:async';
import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gotoim_flutter/core/database/unified_database.dart';
import 'package:gotoim_flutter/core/network/api_client.dart';
import 'package:gotoim_flutter/features/chat/data/datasources/message_api.dart';
import 'package:gotoim_flutter/features/chat/data/datasources/message_dao.dart';
import 'package:gotoim_flutter/features/chat/data/models/chat_message.dart';
import 'package:gotoim_flutter/features/chat/data/repositories/message_repository.dart';

class _StubApiClient implements ApiClient {
  _StubApiClient({required this.onGet});

  final Future<dynamic> Function(String path, Map<String, Object?>? query) onGet;

  @override
  Future<T> get<T>(
    String path, {
    Map<String, Object?>? query,
    bool retryOnUnauthorized = true,
  }) async {
    return (await onGet(path, query)) as T;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _rawMessage(int id) => {
  'id': id,
  'sessionUnitId': 'unit-1',
  'senderSessionUnitId': 'peer-1',
  'messageType': 0,
  'content': {'text': 'Msg #$id'},
  'creationTime': DateTime.utc(2026, 12, 5).add(Duration(seconds: id)).toIso8601String(),
};

ChatMessage _localMessage(int id, {String state = 'sent'}) => ChatMessage(
  localId: 'scope:1:unit-1:$id',
  serverId: id,
  clientMessageId: 'srv_$id',
  ownerId: 1,
  sessionUnitId: 'unit-1',
  senderSessionUnitId: 'peer-1',
  messageType: 0,
  state: state,
  score: id * 1000000,
  createdAt: DateTime.utc(2026, 12, 5).add(Duration(seconds: id)),
  raw: _rawMessage(id),
);

void main() {
  const ownerId = 1;
  const unitId = 'unit-1';

  late UnifiedDatabase db;
  late MessageDao dao;

  setUp(() {
    db = UnifiedDatabase(DatabaseConnection(NativeDatabase.memory()));
    dao = MessageDao(db);
  });

  tearDown(() async {
    await db.close();
  });

  test(
    'reconnect fills disjoint probe and history without scrolling',
    () async {
      await dao.upsertAll([_localMessage(100)]);
      await dao.recordCoverageSegment(ownerId, unitId, min: 1, max: 100);
      final repo = MessageRepository(
        api: MessageApi(
          _StubApiClient(
            onGet: (path, query) async {
              if (path.endsWith('/history')) {
                return {
                  'items': [for (var i = 200; i >= 171; i--) _rawMessage(i)],
                  'extra': {'hasMore': true},
                };
              }
              final min = (query!['minMessageId'] as num).toInt();
              return {
                'items': [
                  for (var i = min + 1; i <= 200 && i <= min + 30; i++)
                    _rawMessage(i),
                ],
                'extra': {'hasMore': min + 30 < 200},
              };
            },
          ),
        ),
        dao: dao,
      );
      addTearDown(repo.dispose);
      final result = await repo.syncLatestOnEnter(
        ownerId: ownerId,
        sessionUnitId: unitId,
      );
      expect(result.mode, MessageLatestSyncMode.replaced);
      for (var i = 0; i < 100; i++) {
        if (await dao.hasCoverageRange(ownerId, unitId, minId: 100, maxId: 200)) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        await dao.hasCoverageRange(ownerId, unitId, minId: 100, maxId: 200),
        isTrue,
      );
      for (var id = 100; id <= 200; id++) {
        final row = await dao.findByServerId(
          ownerId: ownerId,
          sessionUnitId: unitId,
          serverId: id,
        );
        expect(row?.serverId, id, reason: 'Missing persisted message $id');
      }
    },
  );

  test('cold session: resolveLatestMinMessageId is null and uses history(30) instead of latest(0)', () async {
    var latestCalls = 0;
    var historyCalls = 0;
    final repo = MessageRepository(
      api: MessageApi(
        _StubApiClient(
          onGet: (path, query) async {
            if (path.endsWith('/message/latest')) {
              latestCalls++;
              return {'items': <dynamic>[], 'extra': {'hasMore': false}};
            }
            if (path.endsWith('/message/history')) {
              historyCalls++;
              return {
                'items': [for (var i = 100; i >= 71; i--) _rawMessage(i)],
                'extra': {'hasMore': true},
              };
            }
            return {};
          },
        ),
      ),
      dao: dao,
    );

    expect(
      await repo.resolveLatestMinMessageId(ownerId: ownerId, sessionUnitId: unitId),
      isNull,
    );

    final res = await repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId);
    expect(latestCalls, 0);
    expect(historyCalls, 1);
    expect(res.mode, MessageLatestSyncMode.replaced);
    expect(res.items.length, 30);
    expect(res.headServerId, 100);
    expect(res.hasMoreOlder, isTrue);
    expect(
      await repo.resolveLatestMinMessageId(ownerId: ownerId, sessionUnitId: unitId),
      100,
    );
  });

  test('stray realtime message above certified segment does NOT advance minMessageId', () async {
    final latestMinIds = <int>[];
    final repo = MessageRepository(
      api: MessageApi(
        _StubApiClient(
          onGet: (path, query) async {
            if (path.endsWith('/message/latest')) {
              final minId = (query?['minMessageId'] as num?)?.toInt() ?? 0;
              latestMinIds.add(minId);
              return {
                'items': [for (var i = 201; i <= 205; i++) _rawMessage(i)],
                'extra': {'hasMore': false},
              };
            }
            return {'items': <dynamic>[], 'extra': {'hasMore': false}};
          },
        ),
      ),
      dao: dao,
    );

    await dao.upsertAll([for (var i = 100; i <= 200; i++) _localMessage(i)]);
    await dao.recordCoverageSegment(ownerId, unitId, min: 100, max: 200);
    // Stray out-of-order push #505
    await dao.upsertAll([_localMessage(505)]);

    expect(
      await repo.resolveLatestMinMessageId(ownerId: ownerId, sessionUnitId: unitId),
      200,
    );

    final res = await repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId);
    expect(latestMinIds, [200]);
    expect(res.mode, MessageLatestSyncMode.appended);
    expect(
      await repo.resolveLatestMinMessageId(ownerId: ownerId, sessionUnitId: unitId),
      205,
    );
  });

  test('31..60 new messages: latest(30) + history(30) auto-fuses into single gap-free segment', () async {
    var historyRound = 0;
    final repo = MessageRepository(
      api: MessageApi(
        _StubApiClient(
          onGet: (path, query) async {
            if (path.endsWith('/message/latest')) {
              return {
                'items': [for (var i = 201; i <= 230; i++) _rawMessage(i)],
                'extra': {'hasMore': true},
              };
            }
            if (path.endsWith('/message/history')) {
              historyRound++;
              if (historyRound == 1) {
                return {
                  'items': [for (var i = 200; i >= 171; i--) _rawMessage(i)],
                  'extra': {'hasMore': true},
                };
              }
              return {
                'items': [for (var i = 245; i >= 216; i--) _rawMessage(i)],
                'extra': {'hasMore': true},
              };
            }
            return {};
          },
        ),
      ),
      dao: dao,
    );

    await repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId); // [171..200]
    final res = await repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId);
    expect(res.mode, MessageLatestSyncMode.replaced);
    expect(
      await repo.resolveLatestMinMessageId(ownerId: ownerId, sessionUnitId: unitId),
      245,
    );
    expect(
      await dao.hasCoverageRange(ownerId, unitId, minId: 171, maxId: 245),
      isTrue,
    );
  });

  test('> 60 new messages: replaces with latest 30, preserves unsent, and stitches on upward loadHistory', () async {
    var historyCalls = 0;
    final repo = MessageRepository(
      api: MessageApi(
        _StubApiClient(
          onGet: (path, query) async {
            if (path.endsWith('/message/latest')) {
              return {
                'items': [for (var i = 201; i <= 230; i++) _rawMessage(i)],
                'extra': {'hasMore': true},
              };
            }
            if (path.endsWith('/message/history')) {
              historyCalls++;
              final maxId = (query?['maxMessageId'] as num?)?.toInt();
              if (maxId == null) {
                return {
                  'items': [for (var i = 300; i >= 271; i--) _rawMessage(i)],
                  'extra': {'hasMore': true},
                };
              }
              final from = (maxId - 30).clamp(1, maxId);
              return {
                'items': [for (var i = maxId - 1; i >= from; i--) _rawMessage(i)],
                'extra': {'hasMore': from > 1},
              };
            }
            return {};
          },
        ),
      ),
      dao: dao,
    );

    await dao.upsertAll([
      for (var i = 100; i <= 200; i++) _localMessage(i),
      ChatMessage(
        localId: 'scope:1:unit-1:cmsg_failed',
        serverId: null,
        clientMessageId: 'cmsg_failed',
        ownerId: ownerId,
        sessionUnitId: unitId,
        senderSessionUnitId: unitId,
        messageType: 0,
        state: 'failed',
        score: 500 * 1000000,
        createdAt: DateTime.utc(2026, 12, 5, 1),
        raw: const {'content': {'text': 'unsent'}},
      ),
    ]);
    await dao.recordCoverageSegment(ownerId, unitId, min: 100, max: 200);

    final res = await repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId);
    expect(res.mode, MessageLatestSyncMode.replaced);
    expect(res.items.any((m) => m.localId == 'scope:1:unit-1:cmsg_failed'), isTrue);

    // First-paint loadInitialLocal must truncate before the gap (230, 271)
    final initial = await repo.loadInitialLocal(
      ownerId: ownerId,
      sessionUnitId: unitId,
      limit: 50,
    );
    expect(initial.hasMore, isTrue);
    expect(initial.items.where((m) => m.serverId != null).last.serverId, 271);

    // Scroll up: 271 -> fetches 241..270
    final p1 = await repo.loadHistory(
      ownerId: ownerId,
      sessionUnitId: unitId,
      beforeScore: 271 * 1000000,
      limit: 30,
    );
    expect(p1.items.first.serverId, 270);
    expect(p1.items.last.serverId, 241);

    // Scroll up: 241 -> fetches 211..240, touching [100..230] and fusing [100..300]!
    final p2 = await repo.loadHistory(
      ownerId: ownerId,
      sessionUnitId: unitId,
      beforeScore: 241 * 1000000,
      limit: 30,
    );
    expect(p2.items.last.serverId, 211);
    expect(
      await dao.hasCoverageRange(ownerId, unitId, minId: 100, maxId: 300),
      isTrue,
    );

    // Next scroll up (211 -> 181..210) MUST hit pure local SQLite with 0 remote calls
    final callsBeforeLocal = historyCalls;
    final p3 = await repo.loadHistory(
      ownerId: ownerId,
      sessionUnitId: unitId,
      beforeScore: 211 * 1000000,
      limit: 30,
    );
    expect(historyCalls, callsBeforeLocal);
    expect(p3.items.first.serverId, 210);
    expect(p3.items.last.serverId, 181);
  });

  test('weak network: latest timeout keeps cursor; history failure commits probeItems safely and resumes', () async {
    var failLatest = true;
    var failHistory = true;
    final repo = MessageRepository(
      api: MessageApi(
        _StubApiClient(
          onGet: (path, query) async {
            if (path.endsWith('/message/latest')) {
              if (failLatest) throw Exception('ETIMEDOUT');
              final minId = (query?['minMessageId'] as num?)?.toInt() ?? 0;
              if (minId == 200) {
                return {
                  'items': [for (var i = 201; i <= 230; i++) _rawMessage(i)],
                  'extra': {'hasMore': true},
                };
              }
              return {
                'items': [for (var i = 231; i <= 240; i++) _rawMessage(i)],
                'extra': {'hasMore': false},
              };
            }
            if (path.endsWith('/message/history')) {
              if (failHistory) throw Exception('ECONNRESET');
              return {
                'items': [for (var i = 240; i >= 211; i--) _rawMessage(i)],
                'extra': {'hasMore': true},
              };
            }
            return {};
          },
        ),
      ),
      dao: dao,
    );

    await dao.upsertAll([for (var i = 180; i <= 200; i++) _localMessage(i)]);
    await dao.recordCoverageSegment(ownerId, unitId, min: 180, max: 200);

    // 1. latest times out -> noop, cursor stays 200
    final r1 = await repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId);
    expect(r1.mode, MessageLatestSyncMode.noop);
    expect(await repo.resolveLatestMinMessageId(ownerId: ownerId, sessionUnitId: unitId), 200);

    // 2. latest succeeds (hasMore=true), history fails -> safely commits 201..230
    failLatest = false;
    final r2 = await repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId);
    expect(r2.mode, MessageLatestSyncMode.appended);
    expect(await repo.resolveLatestMinMessageId(ownerId: ownerId, sessionUnitId: unitId), 230);

    // 3. Network recovers -> resumes from 230 and completes 231..240
    failHistory = false;
    final r3 = await repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId);
    expect(r3.mode, MessageLatestSyncMode.appended);
    expect(await repo.resolveLatestMinMessageId(ownerId: ownerId, sessionUnitId: unitId), 240);
    expect(await dao.hasCoverageRange(ownerId, unitId, minId: 180, maxId: 240), isTrue);
  });

  test('catches up concurrent send receipt (#702) and intervening peer (#701) after history replace', () async {
    final historyGate = Completer<void>();
    var latestCalls = 0;

    final repo = MessageRepository(
      api: MessageApi(
        _StubApiClient(
          onGet: (path, query) async {
            if (path.contains('/latest')) {
              latestCalls++;
              if (latestCalls == 1) {
                return {
                  'items': [for (var i = 501; i <= 530; i++) _rawMessage(i)],
                  'hasMore': true,
                };
              }
              return {
                'items': [_rawMessage(701), _rawMessage(702)],
                'hasMore': false,
              };
            }
            if (path.contains('/history')) {
              await historyGate.future;
              return {
                'items': [for (var i = 700; i >= 671; i--) _rawMessage(i)],
                'hasMore': true,
              };
            }
            return {'items': <dynamic>[]};
          },
        ),
      ),
      dao: dao,
    );

    await dao.upsertAll([for (var i = 480; i <= 500; i++) _localMessage(i)]);
    await dao.recordCoverageSegment(ownerId, unitId, min: 480, max: 500);

    final syncFuture = repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // Concurrent send receipt #702 lands in SQLite while history(30) is in flight
    await dao.upsertAll([_localMessage(702)]);

    historyGate.complete();
    final res = await syncFuture;

    expect(res.mode, MessageLatestSyncMode.replaced);
    final ids = res.items.map((m) => m.serverId).toSet();
    expect(ids.containsAll([671, 700, 701, 702]), isTrue);
    expect(res.headServerId, 702);
    expect(await repo.resolveLatestMinMessageId(ownerId: ownerId, sessionUnitId: unitId), 702);
    repo.dispose();
  });

  test('preserves concurrent local receipt (#702) even when post-sync tail catch-up fails on weak network', () async {
    final historyGate = Completer<void>();
    var latestCalls = 0;

    final repo = MessageRepository(
      api: MessageApi(
        _StubApiClient(
          onGet: (path, query) async {
            if (path.contains('/latest')) {
              latestCalls++;
              if (latestCalls == 1) {
                return {
                  'items': [for (var i = 501; i <= 530; i++) _rawMessage(i)],
                  'hasMore': true,
                };
              }
              throw Exception('weak network tail timeout');
            }
            if (path.contains('/history')) {
              await historyGate.future;
              return {
                'items': [for (var i = 700; i >= 671; i--) _rawMessage(i)],
                'hasMore': true,
              };
            }
            return {'items': <dynamic>[]};
          },
        ),
      ),
      dao: dao,
    );

    await dao.upsertAll([for (var i = 480; i <= 500; i++) _localMessage(i)]);
    await dao.recordCoverageSegment(ownerId, unitId, min: 480, max: 500);

    final syncFuture = repo.syncLatestOnEnter(ownerId: ownerId, sessionUnitId: unitId);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await dao.upsertAll([_localMessage(702)]);

    historyGate.complete();
    final res = await syncFuture;

    expect(res.mode, MessageLatestSyncMode.replaced);
    final ids = res.items.map((m) => m.serverId).toSet();
    expect(ids.containsAll([671, 700, 702]), isTrue);
    repo.dispose();
  });

  test('first-paint loadInitialLocal preserves S_head beyond 90 unverified SignalR pushes', () async {
    final repo = MessageRepository(
      api: MessageApi(_StubApiClient(onGet: (_, _) async => {'items': <dynamic>[]})),
      dao: dao,
    );

    await dao.upsertAll([for (var i = 671; i <= 700; i++) _localMessage(i)]);
    await dao.recordCoverageSegment(ownerId, unitId, min: 671, max: 700);
    // More unverified pushes than the old 90-row scan must not hide S_head.
    await dao.upsertAll([for (var i = 701; i <= 820; i++) _localMessage(i)]);

    final firstPaint = await repo.loadInitialLocal(
      ownerId: ownerId,
      sessionUnitId: unitId,
      limit: 30,
    );

    expect(firstPaint.items.length, 30);
    expect(firstPaint.items.first.serverId, 700);
    expect(firstPaint.items.last.serverId, 671);
    repo.dispose();
  });

  test('caps disjoint coverage_segments per session at 20 and cleans legacy message-history rows', () async {
    // Seed legacy per-cursor rows in Settings
    await dao.writeHistoryCoverage(ownerId, unitId, null, {'min': 1, 'max': 10, 'earliest': false});
    await dao.writeHistoryCoverage(ownerId, unitId, 10000000, {'min': 1, 'max': 5, 'earliest': false});
    expect(await dao.readHistoryCoverage(ownerId, unitId, null), isNotNull);
    expect(await dao.readHistoryCoverage(ownerId, unitId, 10000000), isNotNull);

    for (var i = 1; i <= 25; i++) {
      final minId = i * 100;
      await dao.recordCoverageSegment(ownerId, unitId, min: minId, max: minId + 10);
    }

    final segments = await dao.readCoverageSegments(ownerId, unitId);
    expect(segments.length, MessageDao.maxCoverageSegmentsPerSession);
    expect(segments.first.max, 610);
    expect(segments.last.max, 2510);

    // Legacy message-history rows should have been pruned
    expect(await dao.readHistoryCoverage(ownerId, unitId, null), isNull);
    expect(await dao.readHistoryCoverage(ownerId, unitId, 10000000), isNull);
  });

  test('loadHistory and loadNewerMessages do not create legacy per-cursor message-history rows', () async {
    final repo = MessageRepository(
      api: MessageApi(
        _StubApiClient(
          onGet: (path, query) async {
            if (path.contains('/history')) {
              return {
                'items': [_rawMessage(50), _rawMessage(49)],
                'hasMore': true,
              };
            }
            if (path.contains('/latest')) {
              return {
                'items': [_rawMessage(51)],
                'hasMore': false,
              };
            }
            return {'items': <dynamic>[]};
          },
        ),
      ),
      dao: dao,
    );

    await repo.loadHistory(ownerId: ownerId, sessionUnitId: unitId, limit: 2);
    await repo.loadNewerMessages(
      ownerId: ownerId,
      sessionUnitId: unitId,
      afterScore: 50 * 1000000,
      afterServerId: 50,
      limit: 30,
    );

    expect(await dao.readHistoryCoverage(ownerId, unitId, null), isNull);
    expect(await dao.readHistoryCoverage(ownerId, unitId, 50 * 1000000), isNull);
    expect(await dao.hasCoverageRange(ownerId, unitId, minId: 49, maxId: 51), isTrue);
    repo.dispose();
  });
}
