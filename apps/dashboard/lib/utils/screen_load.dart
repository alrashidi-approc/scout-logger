import 'dart:async';

/// Max wait for a screen's primary load before showing a failed state.
const screenLoadTimeout = Duration(seconds: 10);

/// Heavier insights / funnel / retention / api-hits / waf endpoints.
const heavyScreenLoadTimeout = Duration(seconds: 25);

/// Avoid blanking the UI when reloading a screen that already has data.
void beginScreenLoad({
  required bool hasData,
  required void Function({required bool loading, required bool refreshing, Object? error}) apply,
}) {
  apply(loading: !hasData, refreshing: hasData, error: null);
}

/// Thrown when a screen's primary fetch exceeds [screenLoadTimeout].
class ScreenLoadTimeout implements Exception {
  const ScreenLoadTimeout([this.limit = screenLoadTimeout]);
  final Duration limit;

  @override
  String toString() => 'Timed out after ${limit.inSeconds}s';
}

/// API / HTTP failure with an explicit status for UI copy.
class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() {
    if (statusCode != null) return 'HTTP $statusCode · $message';
    return message;
  }
}

Future<T> withScreenLoadTimeout<T>(Future<T> future, {Duration timeout = screenLoadTimeout}) {
  return future.timeout(
    timeout,
    onTimeout: () => throw ScreenLoadTimeout(timeout),
  );
}
