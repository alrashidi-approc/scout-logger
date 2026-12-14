import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/widgets/privacy_defaults_banner.dart';

void main() {
  testWidgets('banner shows volume cost and one-click switch', (tester) async {
    var switched = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PrivacyDefaultsBanner(
          networkLogScope: 'all',
          captureSuccessBodies: true,
          successEvents: 12000,
          onSwitch: () => switched = true,
        ),
      ),
    ));
    expect(find.textContaining('all'), findsWidgets);
    expect(find.textContaining('12000'), findsWidgets);
    await tester.tap(find.text('Switch to privacy defaults'));
    expect(switched, isTrue);
  });

  testWidgets('banner hides when privacy defaults already on', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: PrivacyDefaultsBanner(
          networkLogScope: 'errorsAndSlow',
          captureSuccessBodies: false,
          successEvents: 10,
        ),
      ),
    ));
    expect(find.text('Switch to privacy defaults'), findsNothing);
  });
}
