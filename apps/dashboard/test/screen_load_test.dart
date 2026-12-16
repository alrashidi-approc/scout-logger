import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/screen_load.dart';
import 'package:scout_dashboard/widgets/page_header.dart';

void main() {
  test('formatLoadError prefers HTTP status over transport wording', () {
    expect(formatLoadError(const ApiException('Transport failure', statusCode: 502)), 'HTTP 502 · Transport failure');
    expect(formatLoadError(Exception('API 500: boom')), 'HTTP 500 · boom');
    expect(formatLoadError(const ScreenLoadTimeout()), contains('Server is slow'));
  });

  test('withScreenLoadTimeout throws ScreenLoadTimeout', () async {
    expect(
      () => withScreenLoadTimeout(Future<void>.delayed(const Duration(seconds: 30)), timeout: const Duration(milliseconds: 20)),
      throwsA(isA<ScreenLoadTimeout>()),
    );
  });
}
