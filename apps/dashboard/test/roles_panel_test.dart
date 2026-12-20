import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/screens/roles_panel.dart';

void main() {
  testWidgets('roles picker has no free-text key field', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RolesPanel(
          roles: const [
            {
              'kind': 'screen',
              'key': '/login',
              'role': 'auth',
              'source': 'heuristic',
              'confidence': 0.8,
              'confirmed': false,
            },
          ],
          roleList: const ['auth', 'home', 'other'],
          onConfirm: (_) {},
        ),
      ),
    ));
    expect(find.byType(TextField), findsNothing);
    expect(find.text('/login'), findsOneWidget);
    expect(find.textContaining('Confirm a role'), findsOneWidget);
  });
}
