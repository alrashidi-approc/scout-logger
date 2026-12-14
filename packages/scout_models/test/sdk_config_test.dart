import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('normalizeEnabledLevels keeps known order', () {
    expect(normalizeEnabledLevels(['success', 'error']), ['error', 'success']);
    expect(normalizeEnabledLevels(['bogus']), ProjectSdkConfig.defaultEnabledLevels);
  });

  test('normalizeNetworkLogScope accepts wire and snake_case', () {
    expect(normalizeNetworkLogScope('all'), 'all');
    expect(normalizeNetworkLogScope('errorsOnly'), 'errorsOnly');
    expect(normalizeNetworkLogScope('errors_only'), 'errorsOnly');
    expect(normalizeNetworkLogScope('slowOnly'), 'slowOnly');
    expect(normalizeNetworkLogScope('bogus'), 'all');
    expect(normalizeNetworkLogScope('errorsAndSlow'), 'errorsAndSlow');
  });

  test('new-project privacy defaults are errorsAndSlow and no success bodies', () {
    final sdk = ProjectSdkConfig.privacyDefaults();
    expect(sdk.networkLogScope, 'errorsAndSlow');
    expect(sdk.captureSuccessBodies, isFalse);
    expect(sdk.captureFailedBodies, isTrue);
  });

  test('normalizeStatusCodes filters valid HTTP codes', () {
    expect(normalizeStatusCodes([401, '404', 99, 600, 'bad']), [401, 404]);
    expect(normalizeStatusCodes([]), isEmpty);
  });

  test('normalizeNetworkFaultByStatusCode keeps valid overrides', () {
    expect(normalizeNetworkFaultByStatusCode({'401': 'user', '404': 'critical', 99: 'auth'}), {401: 'user', 404: 'critical'});
    expect(normalizeNetworkFaultByStatusCode({'bogus': 'nope'}), isEmpty);
  });

  test('ProjectSdkConfig mergePatch updates sdk fields', () {
    const base = ProjectSdkConfig(enabledLevels: ['error', 'info']);
    final merged = base.mergePatch({
      'sdk': {'enabledLevels': ['error', 'warning'], 'trackNavigation': false},
    });
    expect(merged.enabledLevels, ['error', 'warning']);
    expect(merged.trackNavigation, false);
    expect(merged.enableFlutterHooks, isNull);
  });

  test('ProjectRemoteConfig round trip', () {
    final settings = ProjectRemoteConfig(
      configVersion: 2,
      updatedAt: '2026-06-21T00:00:00Z',
      sdk: const ProjectSdkConfig(enabledLevels: ['error'], networkCaptureBodies: false),
    ).toSettingsJson();
    final parsed = ProjectRemoteConfig.fromSettings(settings);
    expect(parsed.configVersion, 2);
    expect(parsed.sdk.resolved().enabledLevels, ['error']);
    expect(parsed.sdk.resolved().networkCaptureBodies, false);
  });

  test('resolved body capture defaults keep failed bodies and drop success', () {
    final sdk = const ProjectSdkConfig().resolved();
    expect(sdk.captureFailedBodies, isTrue);
    expect(sdk.captureSuccessBodies, isFalse);
    expect(sdk.maxFailedBodyBytes, 2048);
    expect(sdk.toClientJson()['captureSuccessBodies'], isFalse);
  });
}
