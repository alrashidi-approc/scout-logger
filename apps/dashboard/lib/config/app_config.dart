import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Loaded at startup from the server (`/api/dashboard/config`).
class AppConfig {
  AppConfig._({
    required this.apiBaseUrl,
    required this.authRequired,
    required this.emailVerification,
    required this.signupEnabled,
  });

  static AppConfig? _instance;

  static AppConfig get I {
    final v = _instance;
    if (v == null) throw StateError('Call AppConfig.load() before runApp()');
    return v;
  }

  final String apiBaseUrl;
  final bool authRequired;
  final bool emailVerification;
  final bool signupEnabled;

  static Future<void> load() async {
    // Dashboard is always served by the Scout server — use the page origin.
    // Optional override: `--dart-define=SCOUT_API_BASE=http://localhost:8080`.
    const defined = String.fromEnvironment('SCOUT_API_BASE');
    final origins = <String>[
      if (defined.trim().isNotEmpty) defined.trim().replaceAll(RegExp(r'/+$'), ''),
      Uri.base.origin,
    ];

    Object? lastError;
    for (final origin in origins.toSet()) {
      try {
        final res = await http.get(Uri.parse('$origin/api/dashboard/config'));
        if (res.statusCode != 200) continue;
        final json = jsonDecode(res.body) as Map<String, dynamic>;
        final base = json['apiBaseUrl'] as String? ?? '';
        _instance = AppConfig._(
          apiBaseUrl: base.isNotEmpty ? base.replaceAll(RegExp(r'/+$'), '') : origin,
          authRequired: json['authRequired'] != false,
          emailVerification: json['emailVerification'] == true,
          signupEnabled: json['signupEnabled'] != false,
        );
        return;
      } catch (e) {
        lastError = e;
      }
    }
    throw StateError('Could not load /api/dashboard/config ($lastError)');
  }

  @visibleForTesting
  static void debugInstall({String apiBaseUrl = ''}) {
    _instance = AppConfig._(
      apiBaseUrl: apiBaseUrl,
      authRequired: false,
      emailVerification: false,
      signupEnabled: false,
    );
  }
}
