import 'network_failure.dart';
import 'network_fault.dart';
import 'route.dart';

/// Prefer the payload URL; otherwise turn a stored `host/path` route into `/path`.
String canonicalNetworkRoute({String? url, String? storedRoute}) {
  final payload = url?.trim() ?? '';
  final raw = payload.isNotEmpty ? payload : (storedRoute?.trim() ?? '');
  if (raw.isEmpty) return '';
  var path = raw;
  if (!raw.contains('://') && !raw.startsWith('/')) {
    final slash = raw.indexOf('/');
    if (slash >= 0) path = raw.substring(slash);
  }
  return normalizeRoute(path);
}

/// One definition of "this request is not a problem" for findings, Friction, and sessions.
bool isExpectedByProject({
  required List<ExpectedNetworkResponse> rules,
  Iterable<String> ignoredEndpoints = const [],
  Iterable<int> ignoredStatusCodes = const [],
  Map<int, NetworkFaultClass>? faultOverrides,
  String? method,
  String? url,
  String? storedRoute,
  int? status,
  String? failureKind,
  String? errorType,
  String? error,
  bool? hasResponse,
}) {
  final route = canonicalNetworkRoute(url: url, storedRoute: storedRoute);
  for (final ignored in ignoredEndpoints) {
    final other = canonicalNetworkRoute(url: ignored, storedRoute: ignored);
    if (other.isEmpty || route.isEmpty) continue;
    if (route == other || _expectedPathsMatch(route.startsWith('/') ? route : '/$route', other.startsWith('/') ? other : '/$other')) {
      return true;
    }
  }
  if (status != null && ignoredStatusCodes.contains(status)) return true;
  if (matchExpectedNetworkResponse(
        rules: rules,
        method: method,
        url: route.isEmpty ? (url ?? storedRoute) : (route.startsWith('/') ? route : '/$route'),
        statusCode: status,
        hasResponse: hasResponse,
        errorType: errorType,
        error: error,
        failureKind: failureKind,
      ) !=
      null) {
    return true;
  }
  if (status != null && faultOverrides != null && faultOverrides.containsKey(status)) {
    final cls = faultOverrides[status]!;
    if (cls != NetworkFaultClass.critical && cls != NetworkFaultClass.success) return true;
  }
  return false;
}

/// True when a current expected rule covers this method+route, even if status is unknown.
bool routeCoveredByExpectedRules({
  required List<ExpectedNetworkResponse> rules,
  String? method,
  String? route,
}) {
  final got = canonicalNetworkRoute(url: route, storedRoute: route);
  if (got.isEmpty) return false;
  final m = (method ?? '*').trim().toUpperCase();
  for (final rule in rules) {
    final path = canonicalNetworkRoute(url: rule.path, storedRoute: rule.path);
    if (path.isEmpty || !_expectedPathsMatch(got.startsWith('/') ? got : '/$got', path.startsWith('/') ? path : '/$path')) {
      continue;
    }
    if (rule.method != '*' && m != '*' && rule.method != m) continue;
    return true;
  }
  return false;
}

const expectedOutcomeKinds = {
  'transport',
  'timeout',
  'any',
  ...kNetworkFailureKinds,
};

/// Per-route rules: treat matching HTTP responses as expected business outcomes
/// (not engineering incidents). Example: POST …/empCardImageM → 404 = no image.
class ExpectedNetworkResponse {
  const ExpectedNetworkResponse({
    required this.path,
    this.method = '*',
    this.statusCodes = const [],
    this.outcomes = const [],
    this.note = '',
    this.label = '',
  });

  /// Route path (query stripped / ids normalized when matching).
  final String path;

  /// HTTP method or `*` for any.
  final String method;

  /// Matching status codes; empty with empty [outcomes] = any outcome on this route.
  final List<int> statusCodes;

  /// Status codes plus `transport` / `timeout` / `any`. Empty = derive from [statusCodes].
  final List<String> outcomes;

  /// Optional human note shown in readable payload / settings.
  final String note;

  /// Business label, e.g. "Employee has no photo". Falls back to [note].
  final String label;

  String get displayLabel => label.trim().isNotEmpty ? label.trim() : note.trim();

  List<String> get resolvedOutcomes {
    if (outcomes.isNotEmpty) return outcomes;
    if (statusCodes.isEmpty) return const [];
    return [for (final c in statusCodes) '$c'];
  }

  bool get matchesAnyFailure => resolvedOutcomes.contains('any') || resolvedOutcomes.isEmpty;

  bool coversStatus(int code) =>
      matchesAnyFailure || resolvedOutcomes.contains('$code') || statusCodes.contains(code);

  factory ExpectedNetworkResponse.fromJson(Map<String, dynamic> json) {
    final codes = <int>{};
    void addCode(dynamic item) {
      final n = item is int ? item : int.tryParse(item.toString());
      if (n != null && n >= 100 && n <= 599) codes.add(n);
    }

    final raw = json['statusCodes'];
    if (raw is List) {
      for (final item in raw) {
        addCode(item);
      }
    }
    final outcomes = <String>{};
    final rawOut = json['outcomes'];
    if (rawOut is List) {
      for (final item in rawOut) {
        final s = item.toString().trim().toLowerCase();
        if (expectedOutcomeKinds.contains(s)) {
          outcomes.add(s);
        } else {
          addCode(s);
          final n = int.tryParse(s);
          if (n != null && n >= 100 && n <= 599) outcomes.add('$n');
        }
      }
    }
    var method = (json['method']?.toString() ?? '*').trim().toUpperCase();
    if (method.isEmpty) method = '*';
    final label = json['label']?.toString().trim() ?? '';
    final note = json['note']?.toString().trim() ?? '';
    return ExpectedNetworkResponse(
      path: json['path']?.toString().trim() ?? '',
      method: method,
      statusCodes: codes.toList()..sort(),
      outcomes: _sortedOutcomes(outcomes, codes),
      note: note,
      label: label,
    );
  }

  Map<String, dynamic> toJson() => {
        'method': method,
        'path': path,
        'statusCodes': statusCodes.isNotEmpty
            ? statusCodes
            : [
                for (final o in resolvedOutcomes)
                  if (int.tryParse(o) != null) int.parse(o),
              ],
        if (outcomes.isNotEmpty) 'outcomes': outcomes,
        if (note.isNotEmpty) 'note': note,
        if (label.isNotEmpty) 'label': label,
      };

  bool get isValid => normalizeRoute(path).isNotEmpty;
}

List<String> _sortedOutcomes(Set<String> outcomes, Set<int> codes) {
  if (outcomes.isEmpty) return const [];
  final out = {...outcomes, for (final c in codes) '$c'};
  final nums = [for (final o in out) if (int.tryParse(o) != null) int.parse(o)]..sort();
  return [
    ...nums.map((n) => '$n'),
    for (final k in ['transport', 'timeout', 'any', ...kNetworkFailureKinds])
      if (out.contains(k)) k,
  ];
}

List<ExpectedNetworkResponse> normalizeExpectedNetworkResponses(dynamic raw) {
  if (raw is! List || raw.isEmpty) return const [];
  final out = <ExpectedNetworkResponse>[];
  final seen = <String>{};
  for (final item in raw) {
    final ExpectedNetworkResponse rule;
    if (item is ExpectedNetworkResponse) {
      rule = item;
    } else if (item is Map) {
      rule = ExpectedNetworkResponse.fromJson(Map<String, dynamic>.from(item));
    } else {
      continue;
    }
    if (!rule.isValid) continue;
    final key = _ruleKey(rule);
    if (!seen.add(key)) continue;
    out.add(ExpectedNetworkResponse(
      path: normalizeRoute(rule.path),
      method: rule.method,
      statusCodes: rule.statusCodes,
      outcomes: rule.outcomes,
      note: rule.note,
      label: rule.label,
    ));
  }
  return out;
}

String _ruleKey(ExpectedNetworkResponse rule) =>
    '${rule.method}|${normalizeRoute(rule.path)}|${rule.resolvedOutcomes.join(',')}';

ExpectedNetworkResponse? matchExpectedNetworkResponse({
  required List<ExpectedNetworkResponse> rules,
  required String? method,
  required String? url,
  required int? statusCode,
  bool? hasResponse,
  String? errorType,
  String? error,
  String? failureKind,
}) {
  if (rules.isEmpty) return null;
  final route = canonicalNetworkRoute(url: url);
  if (route.isEmpty) return null;
  final m = (method ?? '*').trim().toUpperCase();
  final responded = hasResponse ?? statusCode != null;
  final kind = failureKind ??
      inferNetworkFailureKind({
        if (statusCode != null) 'statusCode': statusCode,
        'hasResponse': responded,
        if (errorType != null) 'errorType': errorType,
        if (error != null) 'error': error,
      });
  for (final rule in rules) {
    final rulePath = normalizeRoute(rule.path);
    if (rulePath.isEmpty || !_expectedPathsMatch(route, rulePath)) continue;
    if (rule.method != '*' && rule.method != m) continue;
    if (!_outcomeMatches(
      rule,
      statusCode: statusCode,
      hasResponse: responded,
      errorType: errorType,
      error: error,
      failureKind: kind,
    )) {
      continue;
    }
    return rule;
  }
  return null;
}

bool _outcomeMatches(
  ExpectedNetworkResponse rule, {
  required int? statusCode,
  required bool hasResponse,
  String? errorType,
  String? error,
  String? failureKind,
}) {
  final outcomes = rule.resolvedOutcomes;
  final transport = !hasResponse || statusCode == null;
  if (outcomes.isEmpty) return true;
  if (outcomes.contains('any')) {
    return transport || statusCode >= 400;
  }
  if (statusCode != null && outcomes.contains('$statusCode')) return true;
  if (failureKind != null && outcomes.contains(failureKind)) return true;
  if (transport && outcomes.contains('transport')) return true;
  if (outcomes.contains('timeout') && isNetworkTimeout(statusCode: statusCode, errorType: errorType, error: error)) {
    return true;
  }
  return false;
}

bool isNetworkTimeout({int? statusCode, String? errorType, String? error}) {
  if (statusCode == 408 || statusCode == 504) return true;
  final t = '${errorType ?? ''} ${error ?? ''}'.toLowerCase();
  return t.contains('timeout') || t.contains('timed out');
}

/// Exact path, or rule path as a trailing path suffix (paste short / full).
bool _expectedPathsMatch(String route, String rulePath) {
  if (route == rulePath) return true;
  final rule = rulePath.startsWith('/') ? rulePath : '/$rulePath';
  if (route == rule) return true;
  // e.g. /app/services/empCard matches rule /services/empCard
  return route.length > rule.length && route.endsWith(rule);
}

/// Routes whose expected-404 rule overrides a Critical 404 mapping.
int expected404OverrideRouteCount(
  List<ExpectedNetworkResponse> rules, {
  Map<int, NetworkFaultClass>? faultOverrides,
}) {
  final cls = faultOverrides?[404] ?? NetworkFaultClass.critical;
  if (cls != NetworkFaultClass.critical) return 0;
  final routes = <String>{};
  for (final rule in rules) {
    if (!rule.coversStatus(404) && !rule.matchesAnyFailure) continue;
    if (rule.coversStatus(404) || rule.resolvedOutcomes.contains('any') || rule.resolvedOutcomes.isEmpty) {
      routes.add('${rule.method}|${normalizeRoute(rule.path)}');
    }
  }
  return routes.length;
}

/// Fault forced when an expected-response rule matches.
NetworkFaultInfo expectedNetworkFaultInfo({String note = ''}) {
  final hint = note.trim().isEmpty
      ? 'Configured as an expected API response for this project — not an engineering incident.'
      : note.trim();
  return NetworkFaultInfo(
    faultClass: NetworkFaultClass.user,
    kind: 'expected',
    label: note.trim().isEmpty ? 'Expected response' : 'Expected: ${note.trim()}',
    actionHint: hint,
    alertWorthy: false,
    issueWorthy: false,
    operationalError: false,
  );
}

/// Merge [rule] into [existing] (idempotent by method+path+outcomes).
List<ExpectedNetworkResponse> upsertExpectedNetworkResponse(
  List<ExpectedNetworkResponse> existing,
  ExpectedNetworkResponse rule,
) {
  if (!rule.isValid) return existing;
  final normalized = ExpectedNetworkResponse(
    path: normalizeRoute(rule.path),
    method: rule.method.trim().isEmpty ? '*' : rule.method.trim().toUpperCase(),
    statusCodes: List<int>.from(rule.statusCodes)..sort(),
    outcomes: rule.outcomes,
    note: rule.note,
    label: rule.label,
  );
  final key = _ruleKey(normalized);
  final out = <ExpectedNetworkResponse>[];
  var replaced = false;
  for (final e in existing) {
    if (_ruleKey(e) == key) {
      out.add(normalized);
      replaced = true;
    } else {
      out.add(e);
    }
  }
  if (!replaced) out.add(normalized);
  return normalizeExpectedNetworkResponses(out.map((e) => e.toJson()).toList());
}
