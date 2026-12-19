/// UI copy + one-line tooltips (spec §4). API keys stay unchanged.
class UiLabel {
  const UiLabel(this.label, [this.tooltip = '']);

  final String label;
  final String tooltip;
}

abstract final class Labels {
  static const home = UiLabel('Home', 'Your app health right now, on one page.');
  static const hideNoise = UiLabel(
    'Hide noise & expected',
    'Hides known, expected, and noise issues so you see what needs attention.',
  );
  static const ignored = UiLabel(
    'Ignored (expected/noise)',
    'Issues marked expected or noise from project settings.',
  );
  static const needsAttention = UiLabel(
    'Needs attention',
    'Open issues that are not expected or noise.',
  );
  static const needsAttentionTriage = UiLabel(
    'Needs attention',
    'New, returning, or high-priority issues that need a decision.',
  );
  static const newSinceRelease = UiLabel(
    'New since last release',
    'Issues first seen after the latest release.',
  );
  static const usersAffected = UiLabel(
    'Users affected',
    'Count of users who hit an error (count only).',
  );
  static const storedEvents = UiLabel(
    'Stored events (Settings)',
    'Raw events currently stored under retention.',
  );
  static const crashFreeSessions = UiLabel(
    'Crash-free sessions',
    'Percent of sessions that finished without a crash.',
  );
  static const detectionsLabs = UiLabel(
    'Detections (Labs)',
    'Experimental detections logged for review only — no alerts sent.',
  );
  static const expectedResponses = UiLabel(
    'Expected responses',
    'Responses treated as normal (for example 404 on a missing upload), not errors.',
  );
  static const blockedRequestsWaf = UiLabel(
    'Blocked requests (WAF)',
    'Requests the firewall blocked before they reached the app.',
  );
  static const apiTraffic = UiLabel('API traffic', 'All API requests and their status.');
  static const summary = UiLabel(
    'Summary',
    'Short likely-cause summary when a matching rule applies.',
  );
  static const enhancedDetails = UiLabel(
    'Enhanced details',
    'Plain-language verdict, evidence, and next checks for this event.',
  );
  static const onlyOneInstall = UiLabel(
    'Only 1 install affected',
    'Whether the problem is on one device or widespread.',
  );
  static const whereItHappens = UiLabel(
    'Where it happens',
    'The endpoint or screen responsible.',
  );
  static const projectKey = UiLabel('Project key', 'Key the SDK uses to send events.');
  static const userFriction = UiLabel(
    'User friction',
    'Sessions with friction (retries, stuck screens…) without a crash.',
  );
  static const uptime = UiLabel('Uptime', 'Whether servers respond, and from which region.');
  static const dashboardLogsLabs = UiLabel(
    'Dashboard logs (Labs)',
    'Errors in the dashboard itself, not your apps.',
  );
  static const errorsOnly = UiLabel('Errors only', 'Event list view: errors and crashes only.');
  static const allEvents = UiLabel('All events', 'Event list view: every stored event.');
  static const grouped = UiLabel('Grouped', 'Event list view: grouped by issue group or key.');
  static const breakdowns = UiLabel('Breakdowns', 'Event breakdowns (in Insights).');
  static const infoTag = UiLabel('Info', 'Event kind and priority in words.');
  static const networkTag = UiLabel('Network', 'Event kind and priority in words.');
  static const highTag = UiLabel('High', 'Event kind and priority in words.');

  // Overview StatCards not in the rename table — still need tooltips.
  static const errorRate = UiLabel('Error rate', 'Share of events that are errors in this range.');
  static const apiTrafficErrorRate = UiLabel(
    'Error rate',
    'Failed API calls ÷ API hits on calendar days (local midnight–midnight). '
        'Home error rate is errors ÷ all events in the rolling range, so the two numbers are not the same.',
  );
  static const eventsReceived = UiLabel('Events received', 'Events ingested in this range.');
  static const errors = UiLabel('Errors', 'Error events in this range.');
  static const peakHour = UiLabel('Peak hour', 'Hour (UTC) with the most events.');
  static const peakErrorHour = UiLabel('Peak error hour', 'Hour (UTC) with the most errors.');
  static const loggedInUsers = UiLabel('Logged-in users', 'Identified accounts active in this range.');
  static const sessions = UiLabel('Sessions', 'Completed sessions in this range.');
  static const frictionSessions = UiLabel(
    'User friction',
    'Sessions with friction (retries, stuck screens…) without a crash.',
  );
  static const crashes = UiLabel('Crashes', 'Fatal crash events in this range.');
  static const highSeverity = UiLabel('High severity', 'Open issues marked high severity.');
  static const liveSessions = UiLabel('Live sessions', 'Sessions seen as active right now.');

  static String widespreadInstalls(Object? installs) => 'Widespread: $installs installs';

  static String routeHealthTitle(Map routeHealth) {
    final verdict = routeHealth['verdict']?.toString() ?? 'isolated';
    final installs = routeHealth['installs'] ?? 0;
    if (verdict == 'isolated' || installs == 1) return onlyOneInstall.label;
    return widespreadInstalls(installs);
  }
}
