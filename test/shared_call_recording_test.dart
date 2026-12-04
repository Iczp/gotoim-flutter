import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gotoim_flutter/features/call/data/call_api.dart';
import 'package:gotoim_flutter/features/call/presentation/shared_call_recording.dart';

class _CallApi extends Fake implements CallApi {
  int attempts = 0;
  final retry = Completer<(Map<String, dynamic>, String)>();

  @override
  Future<(Map<String, dynamic>, String)> sharedRecordingAccess(
    String id,
    String unit,
  ) {
    attempts++;
    if (attempts == 1) return Future.error(StateError('unavailable'));
    return retry.future;
  }
}

void main() {
  testWidgets('failed first access can be retried without duplicate requests', (
    tester,
  ) async {
    final api = _CallApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [callApiProvider.overrideWithValue(api)],
        child: const MaterialApp(
          home: Scaffold(
            body: SharedCallRecordingButton(
              shareId: 'share',
              sessionUnitId: 'unit',
              apiBaseUrl: 'https://example.com',
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('查看分享的通话录制'));
    await tester.pumpAndSettle();
    expect(find.text('录制不可用，授权可能已撤销或过期'), findsOneWidget);
    expect(api.attempts, 1);

    await tester.tap(find.text('重新验证授权'));
    await tester.pump();
    expect(api.attempts, 2);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('重新验证授权'), findsNothing);

    api.retry.completeError(StateError('still unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('重新验证授权'), findsOneWidget);
    expect(api.attempts, 2);
  });
}
