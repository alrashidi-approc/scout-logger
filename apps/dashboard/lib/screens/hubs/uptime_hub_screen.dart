import 'package:flutter/material.dart';

import '../health_check_screen.dart';

/// Uptime hub — health-check screen (probe badges refined in T-16).
class UptimeHubScreen extends StatelessWidget {
  const UptimeHubScreen({super.key, required this.projectId});

  final String projectId;

  @override
  Widget build(BuildContext context) => HealthCheckScreen(projectId: projectId);
}
