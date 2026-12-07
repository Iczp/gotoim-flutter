import 'dart:async';
import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gotoim_flutter/core/database/unified_database.dart';
import 'package:gotoim_flutter/core/network/api_client.dart';
import 'package:gotoim_flutter/core/realtime/signalr_gateway.dart';
import 'package:gotoim_flutter/core/services/clipboard_service.dart';
import 'package:gotoim_flutter/core/services/file/attachment_transfer_service.dart';
import 'package:gotoim_flutter/core/services/file/file_picker_service.dart';
import 'package:gotoim_flutter/core/services/media/audio_playback_service.dart';
import 'package:gotoim_flutter/core/services/media/media_service.dart';
import 'package:gotoim_flutter/features/chat/application/ai_stream_change_bus.dart';
import 'package:gotoim_flutter/features/chat/application/chat_controller.dart';
import 'package:gotoim_flutter/features/chat/data/datasources/message_api.dart';
import 'package:gotoim_flutter/features/chat/data/datasources/message_dao.dart';
import 'package:gotoim_flutter/features/chat/data/models/chat_message.dart';
import 'package:gotoim_flutter/features/chat/data/repositories/message_repository.dart';
import 'package:gotoim_flutter/features/chat_settings/data/repositories/chat_settings_repository.dart';
import 'package:gotoim_flutter/features/session/data/models/session_summary.dart';
import 'package:gotoim_flutter/features/session/data/repositories/session_repository.dart';
import 'package:gotoim_flutter/features/session/data/session_change_bus.dart';

class _Client implements ApiClient {
  final historyCalls = <Object?>[];
  Completer<Object>? delayedLatest;
  Completer<void>? latestStarted;
  bool failChanges = false;
  @override
  Future<T> get<T>(
    String path, {
    Map<String, Object?>? query,
    bool retryOnUnauthorized = true,
  }) async {
    if (path.endsWith('/history')) historyCalls.add(query);
    latestStarted?.complete();
    latestStarted = null;
    return (delayedLatest == null
            ? {'items': [], 'totalCount': 0}
            : await delayedLatest!.future)
        as T;
  }

  @override
  Future<T> post<T>(
    String path, {
    Map<String, Object?>? query,
    Object? data,
    Map<String, String>? headers,
    bool retryOnUnauthorized = true,
  }) async {
    if (path.endsWith('/changes/heads')) {
      if (failChanges) throw StateError('sync temporarily unavailable');
      return {
            'items': [
              {
                'sessionUnitId': 'unit',
                'epoch': 'epoch-1',
                'headSeq': '1',
                'minSeq': '0',
              },
            ],
          }
          as T;
    }
    if (path.endsWith('/changes/incremental')) {
      if (failChanges) throw StateError('sync temporarily unavailable');
      return {
            'epoch': 'epoch-1',
            'headSeq': '1',
            'minSeq': '0',
            'nextSeq': '1',
            'hasMore': false,
            'resetRequired': false,
            'items': [],
          }
          as T;
    }
    if (path.endsWith('/by-ids')) {
      return {'items': []} as T;
    }
    if (path.endsWith('/sync-items')) return <Object>[] as T;
    if (path.endsWith('/changes/query')) {
      if (failChanges) throw StateError('sync temporarily unavailable');
      final scope = ((data as Map)['sessions'] as List).single as Map;
      return [
            {
              'sessionUnitId': 'unit',
              'nextCursor': 'cursor',
              'snapshotCursor': 'cursor',
              'resetRequired': scope['cursor'] == null,
              'hasMore': false,
              'items': [],
            },
          ]
          as T;
    }
    return <String, Object?>{} as T;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sessions implements SessionRepository {
  final friend = SessionSummary.fromJson({
    'id': 'unit',
    'ownerId': 1,
    'readMessageId': 100000,
    'destination': {'objectType': 1},
  });
  @override
  Future<SessionSummary?> loadLocalFriendDetail(String unit) async => friend;
  @override
  Future<SessionSummary> loadRemoteFriendDetail({
    required int ownerId,
    required String sessionUnitId,
  }) async => friend;
  @override
  Future<Map<String, dynamic>?> loadActiveAiRun({
    required String sessionUnitId,
  }) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Gateway implements SignalRGateway {
  @override
  Stream<SignalRAppEvent> get events => const Stream.empty();
  @override
  SignalRConnectionState get connectionState =>
      SignalRConnectionState.connected;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Transfer extends ChangeNotifier implements AttachmentTransferService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio extends ChangeNotifier implements AudioPlaybackService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Files implements FilePickerService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Media implements MediaService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Clipboard implements ClipboardService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings implements ChatSettingsRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'returning to latest opens the newer certified page after reading old history',
    () async {
      final database = UnifiedDatabase(
        DatabaseConnection(NativeDatabase.memory()),
      );
      addTearDown(database.close);
      final dao = MessageDao(database);
      ChatMessage message(int id) => ChatMessage.fromJson(
        {
          'id': id,
          'content': {'text': 'message $id'},
        },
        ownerId: 1,
        sessionUnitId: 'unit',
      );
      await dao.upsertAll([message(1), message(2)]);
      await dao.recordCoverageSegment(1, 'unit', min: 1, max: 2);
      final bus = SessionChangeBus();
      addTearDown(bus.dispose);
      final controller = ChatController(
        MessageRepository(
          api: MessageApi(_Client()),
          dao: dao,
          sessionChangeBus: bus,
        ),
        _Sessions(),
        filePickerService: _Files(),
        attachmentTransferService: _Transfer(),
        mediaService: _Media(),
        audioPlaybackService: _Audio(),
        sessionChangeBus: bus,
        clipboardService: _Clipboard(),
        chatSettingsRepository: _Settings(),
        aiStreamChangeBus: AiStreamChangeBus(),
        signalRGateway: _Gateway(),
        ownerId: 1,
        sessionUnitId: 'unit',
        initialTitle: 'cached',
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      controller.setViewingLatest(false);
      await dao.upsertAll(List.generate(30, (index) => message(100 + index)));
      await dao.recordCoverageSegment(1, 'unit', min: 100, max: 129);
      expect(controller.messageByServerId(129), isNull);
      await controller.jumpToLatest();
      expect(controller.messages.first.serverId, 129);
      expect(controller.messageByServerId(1), isNull);
      expect(controller.hasMore, isTrue);
    },
  );
  test(
    'a realtime message above certified coverage is displayed in an open chat',
    () async {
      final database = UnifiedDatabase(
        DatabaseConnection(NativeDatabase.memory()),
      );
      addTearDown(database.close);
      final dao = MessageDao(database);
      await dao.upsertAll([
        ChatMessage.fromJson(
          {
            'id': 5,
            'content': {'text': 'cached'},
          },
          ownerId: 1,
          sessionUnitId: 'unit',
        ),
      ]);
      await dao.recordCoverageSegment(1, 'unit', min: 5, max: 5);
      final bus = SessionChangeBus();
      addTearDown(bus.dispose);
      final repo = MessageRepository(
        api: MessageApi(_Client()),
        dao: dao,
        sessionChangeBus: bus,
      );
      final controller = ChatController(
        repo,
        _Sessions(),
        filePickerService: _Files(),
        attachmentTransferService: _Transfer(),
        mediaService: _Media(),
        audioPlaybackService: _Audio(),
        sessionChangeBus: bus,
        clipboardService: _Clipboard(),
        chatSettingsRepository: _Settings(),
        aiStreamChangeBus: AiStreamChangeBus(),
        signalRGateway: _Gateway(),
        ownerId: 1,
        sessionUnitId: 'unit',
        initialTitle: 'cached',
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      await repo.applyRealtimePayload(
        ownerId: 1,
        sessionUnitId: 'unit',
        payload: {
          'id': 6,
          'senderSessionUnitId': 'peer',
          'content': {'text': 'live'},
        },
      );
      for (var i = 0; i < 100 && controller.messageByServerId(6) == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.messageByServerId(6)?.text, 'live');
      expect((await dao.getHeadCoverageSegment(1, 'unit'))?.max, 5);
    },
  );
  test('cached chat entry displays the latest 30 local messages', () async {
    final database = UnifiedDatabase(
      DatabaseConnection(NativeDatabase.memory()),
    );
    addTearDown(database.close);
    final dao = MessageDao(database);
    await dao.upsertAll(
      List.generate(
        35,
        (index) => ChatMessage.fromJson(
          {
            'id': index + 1,
            'content': {'text': 'cached $index'},
          },
          ownerId: 1,
          sessionUnitId: 'unit',
        ),
      ),
    );
    final bus = SessionChangeBus();
    addTearDown(bus.dispose);
    final client = _Client();
    final controller = ChatController(
      MessageRepository(
        api: MessageApi(client),
        dao: dao,
        sessionChangeBus: bus,
      ),
      _Sessions(),
      filePickerService: _Files(),
      attachmentTransferService: _Transfer(),
      mediaService: _Media(),
      audioPlaybackService: _Audio(),
      sessionChangeBus: bus,
      clipboardService: _Clipboard(),
      chatSettingsRepository: _Settings(),
      aiStreamChangeBus: AiStreamChangeBus(),
      signalRGateway: _Gateway(),
      ownerId: 1,
      sessionUnitId: 'unit',
      initialTitle: 'cached',
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.messages, hasLength(30));
    expect(
      controller.messages.map((message) => message.serverId).toSet(),
      Set<int>.from(List.generate(30, (index) => index + 6)),
    );
  });
  test(
    'cached chat entry uses the change journal and a late latest response cannot restore a deleted bubble',
    () async {
      final database = UnifiedDatabase(
        DatabaseConnection(NativeDatabase.memory()),
      );
      addTearDown(database.close);
      final dao = MessageDao(database);
      final original = ChatMessage.fromJson(
        {
          'id': 5,
          'content': {'text': 'cached'},
        },
        ownerId: 1,
        sessionUnitId: 'unit',
      );
      await dao.upsertAll([original]);
      await dao.recordCoverageSegment(1, 'unit', min: 5, max: 5);
      final bus = SessionChangeBus();
      addTearDown(bus.dispose);
      final client = _Client()..latestStarted = Completer<void>();
      final started = client.latestStarted!.future;
      final repo = MessageRepository(
        api: MessageApi(client),
        dao: dao,
        sessionChangeBus: bus,
      );
      final controller = ChatController(
        repo,
        _Sessions(),
        filePickerService: _Files(),
        attachmentTransferService: _Transfer(),
        mediaService: _Media(),
        audioPlaybackService: _Audio(),
        sessionChangeBus: bus,
        clipboardService: _Clipboard(),
        chatSettingsRepository: _Settings(),
        aiStreamChangeBus: AiStreamChangeBus(),
        signalRGateway: _Gateway(),
        ownerId: 1,
        sessionUnitId: 'unit',
        initialTitle: 'cached',
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      await started.timeout(const Duration(seconds: 5));
      expect(client.historyCalls, isEmpty);
      expect(controller.messages.single.serverId, 5);
      client.delayedLatest = Completer<Object>();
      client.failChanges = true;
      client.latestStarted = Completer<void>();
      final nextStarted = client.latestStarted!.future;
      // Finish any initial asynchronous UI notification before this new pull.
      while (controller.isLoadingLatest) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final late = controller.loadLatest(refreshRecent: true);
      await nextStarted;
      await repo.deleteRemote(original);
      client.delayedLatest!.complete({
        'items': [original.raw],
        'totalCount': 1,
      });
      await late;
      expect(controller.messages, isEmpty);
      expect(
        await dao.findByServerId(
          ownerId: 1,
          sessionUnitId: 'unit',
          serverId: 5,
        ),
        isNull,
      );
      expect(client.historyCalls, isEmpty);
    },
  );
}
