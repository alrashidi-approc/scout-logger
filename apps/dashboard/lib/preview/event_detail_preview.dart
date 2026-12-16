import 'package:flutter/material.dart';

import '../config/brand.dart';
import '../screens/event_detail_screen.dart';
import '../theme/app_theme.dart';
import '../theme/scroll_behavior.dart';
import 'fixtures/ocr_server_failure_event.dart';

/// Local-only Event Details preview (no API / auth).
///
/// ```sh
/// cd apps/dashboard
/// flutter run -d chrome -t lib/preview/event_detail_preview.dart --web-port=5555
/// ```
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const EventDetailPreviewApp());
}

class EventDetailPreviewApp extends StatelessWidget {
  const EventDetailPreviewApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '${Brand.name} · Event preview',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light().withScoutDefaults(),
      darkTheme: AppTheme.dark().withScoutDefaults(),
      themeMode: ThemeMode.light,
      scrollBehavior: const ScoutScrollBehavior(),
      home: Scaffold(
        backgroundColor: AppTheme.bg,
        appBar: AppBar(
          title: const Text('Local preview · OCR ServerFailure'),
          backgroundColor: AppTheme.panel,
          foregroundColor: AppTheme.text,
          elevation: 0,
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(28),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Fixture event 5af988c6… — Confirm Details / Context / Raw before shipping',
                  style: TextStyle(fontSize: 12, color: AppTheme.muted),
                ),
              ),
            ),
          ),
        ),
        body: EventDetailScreen.viewOnly(initialEvent: ocrServerFailureEvent()),
      ),
    );
  }
}
