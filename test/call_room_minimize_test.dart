import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gotoim_flutter/features/call/data/call_models.dart';
import 'package:gotoim_flutter/features/call/presentation/call_room_page.dart';

void main() {
  for (final mediaType in [1, 2]) {
    testWidgets('minimizing media type $mediaType keeps the same call state', (
      tester,
    ) async {
      const permissions = MethodChannel(
        'flutter.baseflow.com/permissions/methods',
      );
      final pendingPermission = Completer<Object?>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            permissions,
            (_) => pendingPermission.future,
          );

      final result = CallJoinResultDto.fromJson({
        'callId': 'test-call',
        'mediaType': mediaType,
      });
      var hangups = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              const Text('聊天会话'),
              CallRoomPage(
                joinResult: result,
                peerName: '测试联系人',
                onHangup: () async => hangups++,
                heartbeat: () async => CallHeartbeatResultDto.fromJson({}),
                refreshCredentials: () async => result,
                ended: const Stream.empty(),
                onClose: () {},
              ),
            ],
          ),
        ),
      );
      final page = find.byType(CallRoomPage);
      final callState = tester.state(page);

      await tester.tap(find.byTooltip('缩小通话窗口'));
      await tester.pump();
      expect(find.byTooltip('缩小通话窗口'), findsNothing);
      expect(find.textContaining('测试联系人 ·'), findsOneWidget);
      expect(tester.state(page), same(callState));
      expect(hangups, 0);

      final floatingLabel = find.textContaining('测试联系人 ·');
      final originalPosition = tester.getTopLeft(floatingLabel);
      await tester.drag(floatingLabel, const Offset(-80, 80));
      await tester.pump();
      final movedPosition = tester.getTopLeft(floatingLabel);
      expect(movedPosition.dx, lessThan(originalPosition.dx));
      expect(movedPosition.dy, greaterThan(originalPosition.dy));

      await tester.tap(floatingLabel);
      await tester.pump();
      expect(find.byTooltip('缩小通话窗口'), findsOneWidget);
      expect(tester.state(page), same(callState));
      expect(hangups, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
