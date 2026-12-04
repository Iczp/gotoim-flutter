import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gotoim_flutter/core/realtime/signalr_gateway.dart';
import 'package:gotoim_flutter/features/auth/application/auth_controller.dart';
import 'package:gotoim_flutter/features/call/data/call_api.dart';
import 'package:gotoim_flutter/features/call/presentation/call_host.dart';
import 'package:gotoim_flutter/app/application_providers.dart';
import 'package:gotoim_flutter/core/notifications/local_notification_contract.dart';

class _Notifications extends Fake implements LocalNotificationService {
  @override
  Future<void> cancel(int id) async {}
}

class _Auth extends ChangeNotifier implements AuthController {
  @override
  AuthStatus get status => AuthStatus.authenticated;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Gateway extends Fake implements SignalRGateway {
  final controller = StreamController<SignalRAppEvent>.broadcast();

  @override
  Stream<SignalRAppEvent> get events => controller.stream;
}

class _CallApi extends Fake implements CallApi {
  final rejections = <({String callId, String unit, int round})>[];

  @override
  Future<Map<String, dynamic>> active([String? sessionId]) async => {
    'incomingCalls': [],
  };

  @override
  Future<void> reject({
    required String requestId,
    required String callId,
    required String sessionUnitId,
    required int inviteRound,
    String? reason,
  }) async {
    rejections.add((callId: callId, unit: sessionUnitId, round: inviteRound));
  }
}

void main() {
  testWidgets(
    'top-level incoming banner renders and rejects without an ancestor Overlay',
    (tester) async {
      final gateway = _Gateway();
      final api = _CallApi();
      addTearDown(gateway.controller.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith((ref) => _Auth()),
            signalRGatewayProvider.overrideWithValue(gateway),
            callApiProvider.overrideWithValue(api),
            localNotificationServiceProvider.overrideWithValue(
              _Notifications(),
            ),
          ],
          child: MaterialApp(
            home: const Scaffold(body: Text('主界面')),
            builder: (_, child) => Stack(children: [child!, const CallHost()]),
          ),
        ),
      );
      await tester.pumpAndSettle();

      gateway.controller.add(
        SignalRCommandEvent(
          command: SignalRCommand.callInvited,
          receivedAt: DateTime.now(),
          envelope: {
            'scopes': [
              {'sessionUnitId': 'receiver'},
            ],
            'payload': {
              'callId': 'call-a',
              'targetUnitIds': ['receiver'],
              'inviteRound': 1,
              'initiatorName': '张三',
              'initiatorAvatar': 'https://example.invalid/avatar.png',
              'callMode': 2,
              'mediaType': 2,
            },
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('张三 发起群视频通话'), findsOneWidget);
      expect(find.text('接听'), findsOneWidget);
      final reject = find.widgetWithText(TextButton, '拒接');
      expect(reject, findsOneWidget);
      expect(Overlay.maybeOf(tester.element(reject)), isNull);
      await tester.tap(reject);
      await tester.pumpAndSettle();
      expect(api.rejections, [(callId: 'call-a', unit: 'receiver', round: 1)]);
      expect(find.text('接听'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
