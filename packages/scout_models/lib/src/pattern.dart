const patternGroupBy = {
  'screen',
  'network.method',
  'network.route',
  'network.status',
  'network.failureKind',
  'release',
  'platform',
  'country',
  'issue',
  'role',
};

const _statuses = {'disabled', 'candidate', 'shadow', 'eligible'};
const _families = {'journey', 'aggregate'};
const _kinds = {
  'journey.sequence',
  'aggregate.ratio',
  'aggregate.count',
  'aggregate.quantile',
  'aggregate.new_key',
  'plugin',
};
const _origins = {'starter', 'project', 'mined', 'shared'};
const _templateVars = {
  'method',
  'route',
  'screen',
  'sessions',
  'share',
  'percent',
  'observed',
  'expected',
  'window',
  'baselineShare',
  'topFailureKind',
  'country',
  'release',
  'platform',
  'role',
};
const _banned = {'user_id', 'userid', 'install_id', 'installid', 'ip', 'email', 'message'};
final _nestedQuantifier = RegExp(r'\([^)]*[+*}][^)]*\)\s*[+*{]');
final _templateToken = RegExp(r'\{\{\s*([a-zA-Z0-9_.]+)\s*\}\}');

class PatternStep {
  const PatternStep({
    required this.id,
    this.where = const {},
    this.count = 1,
    this.within,
    this.sameKey = const [],
    this.after,
    this.absent = false,
    this.then,
  });

  final String id;
  final Map<String, dynamic> where;
  final int count;
  final String? within;
  final List<String> sameKey;
  final String? after;
  final bool absent;
  final String? then;
}

class PatternMatch {
  const PatternMatch({this.steps = const []});
  final List<PatternStep> steps;
}

class PatternDef {
  const PatternDef({
    required this.id,
    required this.version,
    required this.family,
    required this.kind,
    required this.status,
    required this.origin,
    this.requires = const [],
    this.title = '',
    this.titleEn = '',
    this.titleAr = '',
    this.hintEn = '',
    this.hintAr = '',
    this.actionEn = '',
    this.actionAr = '',
    this.groupBy = const [],
    this.environments = const [],
    this.match = const PatternMatch(),
    this.exclude = const {},
    this.source = const {},
    this.windows = const ['1h'],
    this.exposure = 'sessions_active',
    this.minSample = const {},
    this.coldStart = const {},
    this.baseline = const {},
    this.trigger = const {},
    this.severity = const [],
    this.dedupe = const {},
    this.plugin,
    this.fixtures,
    this.raw = const {},
  });

  final String id;
  final int version;
  final String family;
  final String kind;
  final String status;
  final String origin;
  final List<String> requires;
  final String title;
  final String titleEn;
  final String titleAr;
  final String hintEn;
  final String hintAr;
  final String actionEn;
  final String actionAr;
  final List<String> groupBy;
  final List<String> environments;
  final PatternMatch match;
  final Map<String, dynamic> exclude;
  final Map<String, dynamic> source;
  final List<String> windows;
  final String exposure;
  final Map<String, dynamic> minSample;
  final Map<String, dynamic> coldStart;
  final Map<String, dynamic> baseline;
  final Map<String, dynamic> trigger;
  final List<Map<String, dynamic>> severity;
  final Map<String, dynamic> dedupe;
  final String? plugin;
  final String? fixtures;
  final Map<String, dynamic> raw;
}

String? validatePattern(Map<String, dynamic> json) {
  final id = json['id']?.toString() ?? '';
  if (id.isEmpty) return 'id required';
  if (json['status']?.toString() == 'live') return 'status live is not allowed';
  final status = json['status']?.toString() ?? 'shadow';
  if (!_statuses.contains(status)) return 'status invalid';
  final family = json['family']?.toString() ?? '';
  if (family.isNotEmpty && !_families.contains(family)) return 'family invalid';
  final kind = json['kind']?.toString() ?? '';
  if (!_kinds.contains(kind)) return 'kind invalid';
  final origin = json['origin']?.toString() ?? 'starter';
  if (!_origins.contains(origin)) return 'origin invalid';

  final scope = json['scope'] is Map ? Map<String, dynamic>.from(json['scope'] as Map) : const <String, dynamic>{};
  final groupBy = scope['groupBy'];
  if (groupBy is List) {
    for (final g in groupBy) {
      final key = g.toString();
      if (_banned.contains(key.toLowerCase()) || !patternGroupBy.contains(key)) {
        return 'groupBy $key is not allowed';
      }
    }
  }

  for (final field in ['title', 'title_en', 'title_ar', 'hint', 'hint_en', 'hint_ar', 'action', 'action_en', 'action_ar']) {
    final text = json[field]?.toString();
    if (text == null) continue;
    for (final m in _templateToken.allMatches(text)) {
      final v = m.group(1)!;
      if (_banned.contains(v.toLowerCase()) || !_templateVars.contains(v)) {
        return 'template variable $v is not allowed';
      }
    }
  }

  final match = json['match'] is Map ? Map<String, dynamic>.from(json['match'] as Map) : const <String, dynamic>{};
  final steps = match['steps'];
  if (steps is List) {
    if (steps.length > 5) return 'match.steps max 5';
    for (final raw in steps) {
      if (raw is! Map) return 'step must be an object';
      final err = _validateWhere(raw['where']);
      if (err != null) return err;
    }
  }
  return null;
}

String? _validateWhere(dynamic where) {
  if (where == null) return null;
  if (where is! Map) return 'where must be an object';
  final map = Map<String, dynamic>.from(where);
  final regex = map['regex']?.toString();
  if (regex != null) {
    if (regex.length > 200) return 'regex max 200 chars';
    if (_nestedQuantifier.hasMatch(regex)) return 'regex nested quantifier';
    try {
      RegExp(regex);
    } catch (_) {
      return 'regex invalid';
    }
  }
  for (final key in ['any', 'all']) {
    final v = map[key];
    if (v is List) {
      for (final item in v) {
        final err = _validateWhere(item);
        if (err != null) return err;
      }
    }
  }
  return null;
}

PatternDef parsePattern(Map<String, dynamic> json) {
  final err = validatePattern(json);
  if (err != null) throw FormatException(err);
  final scope = json['scope'] is Map ? Map<String, dynamic>.from(json['scope'] as Map) : const <String, dynamic>{};
  final matchRaw = json['match'] is Map ? Map<String, dynamic>.from(json['match'] as Map) : const <String, dynamic>{};
  final steps = <PatternStep>[];
  final rawSteps = matchRaw['steps'];
  if (rawSteps is List) {
    for (final s in rawSteps) {
      if (s is! Map) continue;
      final m = Map<String, dynamic>.from(s);
      steps.add(PatternStep(
        id: m['id']?.toString() ?? '',
        where: m['where'] is Map ? Map<String, dynamic>.from(m['where'] as Map) : const {},
        count: m['count'] is num ? (m['count'] as num).toInt() : 1,
        within: m['within']?.toString(),
        sameKey: m['sameKey'] is List ? [for (final k in m['sameKey'] as List) k.toString()] : const [],
        after: m['after']?.toString(),
        absent: m['absent'] == true,
        then: m['then']?.toString(),
      ));
    }
  }
  final aggregate = json['aggregate'] is Map ? Map<String, dynamic>.from(json['aggregate'] as Map) : const <String, dynamic>{};
  return PatternDef(
    id: json['id'].toString(),
    version: json['version'] is num ? (json['version'] as num).toInt() : 1,
    family: json['family']?.toString() ?? (json['kind'].toString().startsWith('journey') ? 'journey' : 'aggregate'),
    kind: json['kind'].toString(),
    status: json['status']?.toString() ?? 'shadow',
    origin: json['origin']?.toString() ?? 'starter',
    requires: json['requires'] is List ? [for (final r in json['requires'] as List) r.toString()] : const [],
    title: json['title']?.toString() ?? json['title_en']?.toString() ?? json['id'].toString(),
    titleEn: json['title_en']?.toString() ?? json['title']?.toString() ?? '',
    titleAr: json['title_ar']?.toString() ?? '',
    hintEn: json['hint_en']?.toString() ?? json['hint']?.toString() ?? '',
    hintAr: json['hint_ar']?.toString() ?? '',
    actionEn: json['action_en']?.toString() ?? json['action']?.toString() ?? '',
    actionAr: json['action_ar']?.toString() ?? '',
    groupBy: scope['groupBy'] is List ? [for (final g in scope['groupBy'] as List) g.toString()] : const [],
    environments: scope['environments'] is List ? [for (final e in scope['environments'] as List) e.toString()] : const [],
    match: PatternMatch(steps: steps),
    exclude: json['exclude'] is Map ? Map<String, dynamic>.from(json['exclude'] as Map) : const {},
    source: json['source'] is Map ? Map<String, dynamic>.from(json['source'] as Map) : const {},
    windows: (json['windows'] ?? aggregate['windows']) is List
        ? [for (final w in (json['windows'] ?? aggregate['windows']) as List) w.toString()]
        : const ['1h'],
    exposure: aggregate['exposure']?.toString() ?? 'sessions_active',
    minSample: json['minSample'] is Map ? Map<String, dynamic>.from(json['minSample'] as Map) : const {},
    coldStart: json['coldStart'] is Map ? Map<String, dynamic>.from(json['coldStart'] as Map) : const {},
    baseline: json['baseline'] is Map ? Map<String, dynamic>.from(json['baseline'] as Map) : const {},
    trigger: json['trigger'] is Map ? Map<String, dynamic>.from(json['trigger'] as Map) : const {},
    severity: json['severity'] is List
        ? [
            for (final s in json['severity'] as List)
              if (s is Map) Map<String, dynamic>.from(s),
          ]
        : const [],
    dedupe: json['dedupe'] is Map ? Map<String, dynamic>.from(json['dedupe'] as Map) : const {},
    plugin: json['plugin']?.toString(),
    fixtures: json['fixtures']?.toString(),
    raw: json,
  );
}
