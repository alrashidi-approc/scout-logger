import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('personal identifier keys match whole words only', () {
    expect(keyIsPersonalId('securityUsrId'), isTrue);
    expect(keyIsPersonalId('securityusrid'), isTrue);
    expect(keyIsPersonalId('employeeCount'), isFalse);
    expect(keyIsPersonalId('passenger'), isFalse);
  });
}
