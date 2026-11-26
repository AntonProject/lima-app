import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/utils/startup_future.dart';

void main() {
  test(
    'returns the startup result when dependency completes in time',
    () async {
      final result = await resolveStartupFuture<String>(
        Future.value('ready'),
        timeout: const Duration(seconds: 1),
        onFailure: () => 'fallback',
      );

      expect(result, 'ready');
    },
  );

  test('uses fallback when startup dependency times out', () async {
    final result = await resolveStartupFuture<String>(
      Completer<String>().future,
      timeout: const Duration(milliseconds: 1),
      onFailure: () => 'fallback',
    );

    expect(result, 'fallback');
  });

  test('uses fallback when startup dependency throws', () async {
    final result = await resolveStartupFuture<String>(
      Future<String>.error(StateError('plugin failed')),
      timeout: const Duration(seconds: 1),
      onFailure: () => 'fallback',
    );

    expect(result, 'fallback');
  });
}
