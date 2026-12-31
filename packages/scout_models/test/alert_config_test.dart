import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('alert settings default to preview', () {
    const s = ProjectAlertSettings();
    expect(s.mode, 'preview');
    expect(s.live, isFalse);
    expect(ProjectAlertSettings.fromJson(null).mode, 'preview');
    expect(ProjectAlertSettings.fromJson({'mode': 'live'}).mode, 'live');
    expect(ProjectAlertSettings.fromJson({'mode': 'nope'}).mode, 'preview');
  });
}
