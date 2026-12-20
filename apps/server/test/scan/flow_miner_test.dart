import 'package:scout_server/scan/flow_miner.dart';
import 'package:test/test.dart';

void main() {
  test('mines a frequent path and its completion screen', () {
    final paths = [
      for (var i = 0; i < 30; i++) ['/login', '/home', '/pay', '/done'],
      for (var i = 0; i < 70; i++) ['/home'],
    ];
    final flows = mineFlows(paths, minSupport: 0.02, maxLength: 6);
    final pay = flows.firstWhere((f) => f.path.join('>') == '/login>/home>/pay');
    expect(pay.completionScreens, contains('/done'));
    expect(pay.support, greaterThanOrEqualTo(0.02));
  });

  test('drops paths below 2% support', () {
    final paths = [
      ['/rare', '/x'],
      for (var i = 0; i < 99; i++) ['/home'],
    ];
    expect(mineFlows(paths).any((f) => f.path.first == '/rare'), isFalse);
  });
}
