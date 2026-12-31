import 'package:scout_models/scout_models.dart';

import '../util/event_filters.dart';
import '../util/issue_rules.dart';

class JourneyEvent {
  const JourneyEvent({
    required this.type,
    required this.at,
    this.receivedAt,
    this.screen,
    this.method,
    this.route,
    this.status,
    this.failureKind,
    this.isError = false,
    this.inferred = false,
    this.confidence,
    this.offline = false,
    this.issueId,
    this.message,
    this.eventId,
    this.release,
    this.platform,
    this.country,
    this.slow = false,
    this.navigationType,
  });

  final String type;
  final DateTime at;
  final DateTime? receivedAt;
  final String? screen;
  final String? method;
  final String? route;
  final int? status;
  final String? failureKind;
  final bool isError;
  final bool inferred;
  final String? confidence;
  final bool offline;
  final String? issueId;
  final String? message;
  final String? eventId;
  final String? release;
  final String? platform;
  final String? country;
  final bool slow;
  final String? navigationType;

  String? key(String name) => switch (name) {
        'screen' => screen,
        'network.method' => method,
        'network.route' => route,
        'network.status' => status?.toString(),
        'network.failureKind' => failureKind,
        'release' => release,
        'platform' => platform,
        'country' => country,
        'issue' => issueId,
        _ => null,
      };
}

class JourneyContext {
  JourneyContext({
    required this.expected,
    required this.faultOverrides,
    required this.issueRules,
    required this.ignoredIssueIds,
    required this.criticalScreens,
    required this.slowThresholdMs,
    this.inference = const InferenceThresholds(),
    this.flows = const [],
    this.roleScreens = const {},
    this.roleEndpoints = const {},
    this.ignoredEndpoints = const {},
    this.ignoredStatusCodes = const {},
  });

  final List<ExpectedNetworkResponse> expected;
  final Map<int, NetworkFaultClass> faultOverrides;
  final IssueRules issueRules;
  final Set<String> ignoredIssueIds;
  final List<String> criticalScreens;
  final int slowThresholdMs;
  final InferenceThresholds inference;
  final List<LearnedFlow> flows;
  final Map<String, Set<String>> roleScreens;
  final Map<String, Set<String>> roleEndpoints;
  final Set<String> ignoredEndpoints;
  final Set<int> ignoredStatusCodes;

  bool isProblemSignal(JourneyEvent e) {
    if (e.issueId != null && ignoredIssueIds.contains(e.issueId)) return false;
    if (e.message != null && issueRules.ignoreReason(texts: [e.message]) != null) return false;
    if (e.screen != null && isUnnamedScreenRoute(e.screen!)) return false;
    if (e.type == 'crash' || e.type == 'error') return true;
    if (e.inferred && (e.type == 'stuck' || e.type == 'empty' || e.type == 'flow_abandoned' || e.type == 'repeat_request')) {
      if (e.route != null &&
          isExpectedByProject(
            rules: expected,
            ignoredEndpoints: ignoredEndpoints,
            ignoredStatusCodes: ignoredStatusCodes,
            faultOverrides: faultOverrides,
            method: e.method,
            url: e.route,
            storedRoute: e.route,
            status: e.status,
            failureKind: e.failureKind,
            hasResponse: e.status != null,
          )) {
        return false;
      }
      return e.type != 'repeat_request';
    }
    if (e.type != 'network') return false;
    if (!e.isError) return false;
    return !isExpectedByProject(
      rules: expected,
      ignoredEndpoints: ignoredEndpoints,
      ignoredStatusCodes: ignoredStatusCodes,
      faultOverrides: faultOverrides,
      method: e.method,
      url: e.route,
      storedRoute: e.route,
      status: e.status,
      hasResponse: e.status != null,
      failureKind: e.failureKind,
    );
  }
}

bool findingHiddenByCurrentSettings(Map<String, dynamic> payload, Map<String, dynamic> settings) {
  final scope = payload['scope'] is Map ? Map<String, dynamic>.from(payload['scope'] as Map) : <String, dynamic>{};
  final screen = '${scope['screen'] ?? ''}';
  if (screen.isNotEmpty && isUnnamedScreenRoute(screen)) return true;
  final method = '${scope['method'] ?? scope['network.method'] ?? ''}';
  final route = '${scope['route'] ?? scope['network.route'] ?? ''}';
  if (route.isEmpty) return false;
  final sdk = ProjectSdkConfig.fromJson(settings['sdk'] is Map ? Map<String, dynamic>.from(settings['sdk'] as Map) : null);
  final ignores = journeyIgnoresFromSettings(settings);
  final status = int.tryParse('${scope['status'] ?? scope['network.status'] ?? ''}');
  return isExpectedByProject(
    rules: sdk.expectedNetworkRules,
    ignoredEndpoints: ignores.endpoints,
    ignoredStatusCodes: ignores.statusCodes,
    faultOverrides: sdk.networkFaultOverrides,
    method: method.isEmpty ? null : method,
    url: route,
    storedRoute: route,
    status: status,
    hasResponse: status != null,
  );
}

({Set<String> endpoints, Set<int> statusCodes}) journeyIgnoresFromSettings(Map<String, dynamic> settings) {
  final sdk = ProjectSdkConfig.fromJson(settings['sdk'] is Map ? Map<String, dynamic>.from(settings['sdk'] as Map) : null);
  final friction = settings['friction'] is Map ? Map<String, dynamic>.from(settings['friction'] as Map) : const <String, dynamic>{};
  return (
    endpoints: {
      for (final e in (friction['ignoredEndpoints'] is List ? friction['ignoredEndpoints'] as List : const []))
        if (canonicalNetworkRoute(url: '$e', storedRoute: '$e') case final r when r.isNotEmpty) r,
    },
    statusCodes: {...?sdk.networkIgnoreStatusCodes},
  );
}

String? namedScreenOrNull(String? raw) {
  if (raw == null || raw.isEmpty || isUnnamedScreenRoute(raw)) return null;
  final key = normalizeScreenKey(raw);
  return key.isEmpty || isUnnamedScreenRoute(key) ? null : key;
}

List<JourneyEvent> buildJourney({
  required List<Map<String, dynamic>> events,
  required JourneyContext ctx,
  String? endedAt,
}) {
  final inferred = inferSessionSteps(
    events: events,
    endedAt: endedAt,
    thresholds: InferenceThresholds(
      inactivityGap: ctx.inference.inactivityGap,
      bounceWindow: ctx.inference.bounceWindow,
      repeatRequestWindow: ctx.inference.repeatRequestWindow,
      repeatActionWindow: ctx.inference.repeatActionWindow,
      stuckMs: ctx.inference.stuckMs,
      leaveSec: ctx.inference.leaveSec,
      emptyBytes: ctx.inference.emptyBytes,
      stuckMarkers: ctx.inference.stuckMarkers,
      slowThresholdMs: ctx.slowThresholdMs,
    ),
    criticalScreens: ctx.criticalScreens,
    flows: ctx.flows,
    expected: ctx.expected,
    ignoredEndpoints: ctx.ignoredEndpoints,
    ignoredStatusCodes: ctx.ignoredStatusCodes,
    faultOverrides: ctx.faultOverrides,
  );

  final out = <JourneyEvent>[];
  for (final e in events) {
    final type = (e['type'] ?? '').toString();
    if (type == 'session' && (e['payload'] is Map) && (e['payload'] as Map)['action'] == 'heartbeat') {
      continue;
    }
    final payload = e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : <String, dynamic>{};
    final at = DateTime.tryParse('${e['occurredAt'] ?? ''}')?.toUtc() ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final received = DateTime.tryParse('${e['receivedAt'] ?? e['occurredAt'] ?? ''}')?.toUtc();
    final screenRaw = payload['screen'] is Map ? (payload['screen'] as Map)['currentRoute']?.toString() : null;
    final screen = namedScreenOrNull(screenRaw);
    final issueId = e['issueId']?.toString() ?? e['issue_id']?.toString();
    final message = payload['message']?.toString();

    if (type == 'network') {
      final n = payload['network'] is Map ? Map<String, dynamic>.from(payload['network'] as Map) : <String, dynamic>{};
      final method = (n['method'] ?? e['method'] ?? 'GET').toString().toUpperCase();
      final url = (n['url'] ?? n['path'] ?? '').toString();
      final stored = e['route']?.toString();
      final route = canonicalNetworkRoute(url: url, storedRoute: stored);
      final status = int.tryParse('${n['statusCode'] ?? e['statusCode'] ?? ''}');
      final kind = inferNetworkFailureKind(n) ?? e['failureKind']?.toString();
      if (isExpectedByProject(
        rules: ctx.expected,
        ignoredEndpoints: ctx.ignoredEndpoints,
        ignoredStatusCodes: ctx.ignoredStatusCodes,
        faultOverrides: ctx.faultOverrides,
        method: method,
        url: url,
        storedRoute: stored,
        status: status,
        hasResponse: n['hasResponse'] == true || status != null,
        errorType: n['errorType']?.toString(),
        error: n['error']?.toString(),
        failureKind: kind,
      )) {
        continue;
      }
      final fault = classifyNetworkFault(n, faultOverrides: ctx.faultOverrides);
      final duration = n['durationMs'] is num ? (n['durationMs'] as num).toInt() : int.tryParse('${n['durationMs'] ?? ''}');
      final slow = n['slow'] == true || (duration != null && duration >= ctx.slowThresholdMs);
      final isError = fault.operationalError || isErrorEvent('network', payload);
      out.add(JourneyEvent(
        type: 'network',
        at: at,
        receivedAt: received,
        screen: screen,
        method: method,
        route: route,
        status: status,
        failureKind: kind,
        isError: isError,
        offline: kind == 'device_offline' || kind == 'no_route',
        issueId: issueId,
        message: message,
        eventId: e['id']?.toString(),
        release: e['release']?.toString(),
        platform: e['platform']?.toString(),
        country: e['country']?.toString(),
        slow: slow,
      ));
      continue;
    }

    if (issueId != null && ctx.ignoredIssueIds.contains(issueId)) continue;
    if (message != null && ctx.issueRules.ignoreReason(texts: [message]) != null) continue;

    out.add(JourneyEvent(
      type: type,
      at: at,
      receivedAt: received,
      screen: screen,
      isError: type == 'error' || type == 'crash' || isErrorEvent(type, payload),
      issueId: issueId,
      message: message,
      eventId: e['id']?.toString(),
      release: e['release']?.toString(),
      platform: e['platform']?.toString(),
      country: e['country']?.toString(),
    ));
  }

  for (final s in inferred) {
    if (s.type == 'screen_view') {
      out.add(JourneyEvent(
        type: 'screen_view',
        at: s.at,
        screen: s.screen,
        inferred: false,
        navigationType: s.navigationType,
      ));
      continue;
    }
    if (s.screen != null && namedScreenOrNull(s.screen) == null && s.type != 'repeat_request') continue;
    if ((s.type == 'repeat_request' || s.type == 'stuck' || s.type == 'empty') &&
        s.route != null &&
        isExpectedByProject(
          rules: ctx.expected,
          ignoredEndpoints: ctx.ignoredEndpoints,
          ignoredStatusCodes: ctx.ignoredStatusCodes,
          faultOverrides: ctx.faultOverrides,
          method: s.method,
          url: s.route,
          storedRoute: s.route,
          status: s.status,
          hasResponse: s.status != null,
        )) {
      continue;
    }
    out.add(JourneyEvent(
      type: s.type,
      at: s.at,
      screen: namedScreenOrNull(s.screen),
      method: s.method,
      route: s.route,
      status: s.status,
      inferred: s.inferred,
      confidence: s.confidence,
      offline: s.offline,
      isError: s.type == 'stuck' || s.type == 'empty' || s.type == 'session_end',
    ));
  }

  out.sort((a, b) => a.at.compareTo(b.at));
  return out;
}
