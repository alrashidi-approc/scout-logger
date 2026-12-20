import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:scout_dashboard/services/environment_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await EnvironmentState.instance.load();
    EnvironmentState.instance.bindProject(null);
  });

  test('defaults to All (null)', () {
    EnvironmentState.instance.bindProject('p1');
    expect(EnvironmentState.instance.environment, isNull);
  });

  test('resolve prefers URL over saved state', () async {
    EnvironmentState.instance.bindProject('p1');
    await EnvironmentState.instance.setEnvironment('production');
    expect(
      EnvironmentState.instance.resolve('p1', {'environment': 'staging'}),
      'staging',
    );
    expect(EnvironmentState.instance.resolve('p1', {}), 'production');
  });

  test('remembers per project', () async {
    EnvironmentState.instance.bindProject('p1');
    await EnvironmentState.instance.setEnvironment('production');
    EnvironmentState.instance.bindProject('p2');
    await EnvironmentState.instance.setEnvironment('staging');
    EnvironmentState.instance.bindProject('p1');
    expect(EnvironmentState.instance.environment, 'production');
    EnvironmentState.instance.bindProject('p2');
    expect(EnvironmentState.instance.environment, 'staging');
  });

  test('persists across load', () async {
    EnvironmentState.instance.bindProject('p1');
    await EnvironmentState.instance.setEnvironment('release');
    await EnvironmentState.instance.load();
    EnvironmentState.instance.bindProject('p1');
    expect(EnvironmentState.instance.environment, 'release');
  });

  test('setOptions clears invalid saved env', () async {
    EnvironmentState.instance.bindProject('p1');
    await EnvironmentState.instance.setEnvironment('gone');
    await EnvironmentState.instance.setOptions(['production', 'staging']);
    expect(EnvironmentState.instance.environment, isNull);
    expect(EnvironmentState.instance.options, ['production', 'staging']);
  });

  test('empty setOptions does not clear saved env', () async {
    EnvironmentState.instance.bindProject('p1');
    await EnvironmentState.instance.setEnvironment('production');
    await EnvironmentState.instance.setOptions([]);
    expect(EnvironmentState.instance.environment, 'production');
  });

  test('replaceInQuery keeps unrelated params', () {
    final q = EnvironmentState.replaceInQuery(
      {'environment': 'old', 'days': '7', 'q': 'x'},
      'production',
    );
    expect(q['environment'], 'production');
    expect(q['days'], '7');
    expect(q['q'], 'x');

    final cleared = EnvironmentState.replaceInQuery(q, null);
    expect(cleared.containsKey('environment'), isFalse);
    expect(cleared['days'], '7');
  });
}
