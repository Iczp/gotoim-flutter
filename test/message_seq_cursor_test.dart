import 'package:flutter_test/flutter_test.dart';
import 'package:gotoim_flutter/core/network/api_client.dart';
import 'package:gotoim_flutter/features/chat/data/datasources/message_api.dart';

class _SeqTestApiClient implements ApiClient {
  String? lastPath;
  Map<String, Object?>? lastQuery;

  @override
  Future<T> get<T>(
    String path, {
    Map<String, Object?>? query,
    bool retryOnUnauthorized = true,
  }) async {
    lastPath = path;
    lastQuery = query;
    if (path.endsWith('/message/latest')) {
      return <String, dynamic>{
        'totalCount': 2,
        'items': [
          {
            'id': 9007199254740992,
            'sessionId': '00000000-0000-0000-0000-000000000001',
            'sessionSeq': 11,
            'sessionUnitId': 'unit',
            'senderSessionUnitId': 'other',
            'content': {'text': 'm1'},
          },
          {
            'id': 9007199254740993,
            'sessionId': '00000000-0000-0000-0000-000000000001',
            'sessionSeq': 12,
            'sessionUnitId': 'unit',
            'senderSessionUnitId': 'other',
            'content': {'text': 'm2'},
          },
        ],
        'extra': {
          'hasMore': true,
          'nextCursorSeq': '12',
          'scannedThroughSeq': '12',
        },
      } as T;
    }

    return <String, dynamic>{
      'totalCount': 1,
      'items': [
        {
          'id': 9007199254740993,
          'sessionId': '00000000-0000-0000-0000-000000000001',
          'sessionSeq': 19,
          'sessionUnitId': 'unit',
          'senderSessionUnitId': 'other',
          'content': {'text': 'm3'},
        },
      ],
      'extra': {'hasMore': false},
    } as T;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('MessageApi.latest and history pass Seq cursors and preserve 64-bit IDs', () async {
    final client = _SeqTestApiClient();
    final api = MessageApi(client);

    final latest = await api.latest(
      ownerId: 1,
      sessionUnitId: 'unit',
      limit: 20,
      minMessageId: 0,
      afterSeq: 10,
      throughSeq: 20,
    );

    expect(client.lastPath, '/api/chat/message/latest');
    expect(client.lastQuery?['afterSeq'], 10);
    expect(client.lastQuery?['throughSeq'], 20);
    expect(latest.items.map((e) => e.serverId).toList(), [9007199254740992, 9007199254740993]);

    final history = await api.history(
      ownerId: 1,
      sessionUnitId: 'unit',
      limit: 20,
      beforeSeq: 20,
    );

    expect(client.lastPath, '/api/chat/message/history');
    expect(client.lastQuery?['beforeSeq'], 20);
    expect(history.items.single.serverId, 9007199254740993);
  });
}
