import 'dart:async';

/// Waits briefly for an optional startup dependency and falls back on failure.
Future<T> resolveStartupFuture<T>(
  Future<T> future, {
  required Duration timeout,
  required T Function() onFailure,
}) async {
  try {
    return await future.timeout(timeout);
  } catch (_) {
    return onFailure();
  }
}
