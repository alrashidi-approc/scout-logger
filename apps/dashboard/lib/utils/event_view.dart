import 'dart:convert';

import 'package:scout_models/scout_models.dart';

import 'display_safe.dart';
import 'geo_source.dart';
import 'id_mask.dart';
import 'product_readable.dart';
import 'user_identity.dart';

Map<String, dynamic> asMap(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : {};

String? str(dynamic v) => v?.toString();

class EventView {
  EventView(this.event);

  final Map<String, dynamic> event;

  Map<String, dynamic> get payload => asMap(event['payload']);
  Map<String, dynamic> get enrichment => asMap(event['enrichment']);
  Map<String, dynamic> get geo => asMap(enrichment['geo']);
  Map<String, dynamic> get user => asMap(payload['user']);
  Map<String, dynamic> get device => asMap(payload['device']);
  Map<String, dynamic> get deviceGeo {
    final nested = asMap(device['geo']);
    return nested.isEmpty ? device : {...device, ...nested};
  }
  Map<String, dynamic> get screen => asMap(payload['screen']);

  /// Structured network block from the SDK, when present.
  Map<String, dynamic> get networkRaw => asMap(payload['network']);

  /// Network for display: SDK `payload.network`, else last failing network breadcrumb + context.
  Map<String, dynamic> get network {
    final raw = networkRaw;
    if (raw.isNotEmpty) return raw;
    return _networkFromTrail();
  }

  /// True when network fields came from breadcrumbs/context rather than `payload.network`.
  bool get networkInferred => networkRaw.isEmpty && network.isNotEmpty;

  /// Unmasked network-readable (owner "Show raw" / diagnostics).
  Map<String, dynamic> get networkReadableRaw =>
      network.isEmpty ? {} : networkReadableFrom(network);

  /// Display-safe network-readable (identifiers masked).
  Map<String, dynamic> get networkReadable =>
      network.isEmpty ? {} : maskNetworkReadable(networkReadableRaw);

  String get networkOutcome => str(networkReadable['faultLabel']) ?? str(networkReadable['outcomeLabel']) ?? '—';
  NetworkFaultInfo? get networkFault => NetworkFaultInfo.fromJson(networkReadableRaw['fault']);
  Map<String, dynamic> get custom => asMap(payload['custom']);
  Map<String, dynamic> get diagnosis => asMap(payload['diagnosis']);
  bool get hasDiagnosis {
    final d = diagnosis;
    return d.isNotEmpty &&
        ((str(d['summary'])?.trim().isNotEmpty ?? false) ||
            (str(d['likelyCause'])?.trim().isNotEmpty ?? false));
  }

  String get diagnosisSummary => str(diagnosis['summary']) ?? str(diagnosis['likelyCause']) ?? '';
  String? get diagnosisLikelyCause => str(diagnosis['likelyCause']);
  String? get diagnosisConfidence => str(diagnosis['confidence']);
  String? get diagnosisOperation => str(diagnosis['operation']);
  String? get diagnosisStage => str(diagnosis['stage']);
  List<Map<String, dynamic>> get diagnosisEvidence {
    final raw = diagnosis['evidence'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((e) => str(e['label']) != null)
        .toList();
  }

  List<String> get diagnosisNextSteps {
    final raw = diagnosis['nextSteps'];
    if (raw is! List) return const [];
    return raw.map((e) => e?.toString().trim()).whereType<String>().where((s) => s.isNotEmpty).toList();
  }

  Map<String, dynamic>? get issue => event['issue'] is Map ? Map<String, dynamic>.from(event['issue'] as Map) : null;

  String get type => str(event['type']) ?? 'error';
  String get level => str(payload['level']) ?? (type == 'log' ? 'info' : type);
  String get category => str(payload['category']) ?? (type == 'network' ? 'network' : type == 'crash' ? 'crashing' : '');
  String get message {
    String raw;
    if (network.isNotEmpty) {
      final title = str(networkReadable['title']);
      if (title != null) {
        raw = title;
      } else {
        raw = str(payload['message']) ?? str(asMap(payload['overview'])['title']) ?? str(event['message']) ?? type;
      }
    } else {
      raw = str(payload['message']) ?? str(asMap(payload['overview'])['title']) ?? str(event['message']) ?? type;
    }
    return safeText(raw, maxLen: 120);
  }
  String get stack => str(payload['stack']) ?? str(payload['stackTrace']) ?? str(payload['stacktrace']) ?? '';
  String get release {
    final rel = payload['release'];
    if (rel is Map) return str(rel['name']) ?? str(rel['version']) ?? '—';
    return str(event['release']) ?? str(rel) ?? '—';
  }
  String get environment => str(event['environment']) ?? str(payload['environment']) ?? '—';
  String get platform => str(device['platform']) ?? str(event['platform']) ?? '—';

  /// Semver only (no build), from event / device / release.
  String get appVersion {
    final stored = str(event['appVersion']);
    if (stored != null && stored.isNotEmpty) return _semverOnly(stored);
    final deviceAv = str(device['appVersion']);
    if (deviceAv != null && deviceAv.isNotEmpty) return _semverOnly(deviceAv);
    final releaseVer = str(asMap(payload['release'])['version']);
    if (releaseVer != null && releaseVer.isNotEmpty) return _semverOnly(releaseVer);
    return '—';
  }

  String? get buildNumber {
    final fromEvent = str(event['buildNumber']);
    if (fromEvent != null && fromEvent.isNotEmpty) return fromEvent;
    final fromDevice = str(device['buildNumber']) ?? str(device['build']);
    if (fromDevice != null && fromDevice.isNotEmpty) return fromDevice;
    final fromRelease = str(asMap(payload['release'])['buildNumber']);
    if (fromRelease != null && fromRelease.isNotEmpty) return fromRelease;
    for (final raw in [str(event['appVersion']), str(device['appVersion']), str(asMap(payload['release'])['name'])]) {
      final b = _buildFromPlus(raw);
      if (b != null) return b;
    }
    return null;
  }

  /// Display label: `1.0.2+46` when build is known.
  String get appVersionLabel {
    final ver = appVersion;
    if (ver == '—') return '—';
    if (ver.contains('+')) return ver;
    final build = buildNumber;
    if (build == null || build.isEmpty) return ver;
    return '$ver+$build';
  }

  /// True when ingest included a build number (`2.1.0+42` or device.buildNumber).
  bool get hasAppBuildNumber => buildNumber != null;

  static String _semverOnly(String v) {
    final i = v.indexOf('+');
    return i > 0 ? v.substring(0, i) : v;
  }

  static String? _buildFromPlus(String? v) {
    if (v == null) return null;
    final i = v.indexOf('+');
    if (i < 0 || i >= v.length - 1) return null;
    final b = v.substring(i + 1).trim();
    return b.isEmpty ? null : b;
  }
  String get userId => str(user['id']) ?? str(user['userId']) ?? str(event['userId']) ?? '—';
  String get userIdMasked => userId == '—' ? '—' : shortUserId(userId);
  String get userEmail => str(user['email']) ?? userEmailFromPayload(payload) ?? '—';
  String get installId => str(event['installId']) ?? installIdFromPayload(payload) ?? '—';
  bool get isGuestUser => isGuestAppUser(userId: userId == '—' ? null : userId, installId: installId == '—' ? null : installId);
  String get sessionId => str(user['sessionId']) ?? str(event['sessionId']) ?? '—';
  String get deviceName => str(device['deviceName']) ?? str(device['name']) ?? '—';
  String get route => str(screen['currentRoute']) ?? str(payload['route']) ?? str(payload['screen']) ?? '—';
  String get country {
    final name = str(geo['countryName']);
    if (name != null && name != 'Local' && name != 'Unknown') return name;
    final code = str(event['country']) ?? str(geo['country']);
    if (code == null || code == 'LO' || code == '??') return '—';
    return name ?? code;
  }

  String? get connectionCountryCode {
    final code = str(event['country']) ?? str(geo['country']);
    if (code == null || code == 'LO' || code == '??') return null;
    return code.toUpperCase();
  }

  String get localeCountry {
    final code = str(geo['localeCountry']) ?? str(deviceGeo['localeCountry']) ?? str(deviceGeo['countryCode']);
    if (code == null || code.isEmpty) {
      final locale = str(deviceGeo['locale']);
      if (locale != null && locale.contains('-')) {
        final part = locale.split('-').last;
        if (part.length == 2) return part.toUpperCase();
      }
      return '—';
    }
    return code.toUpperCase();
  }

  String get locationLabel => locationFactLabel(
        connectionCode: connectionCountryCode,
        localeCode: localeCountry != '—' ? localeCountry : null,
        city: city,
      );

  String get city => str(event['city']) ?? str(geo['city']) ?? '—';
  String get geoSource => str(geo['source']) ?? 'ip';
  String get method => str(network['method']) ?? str(payload['method']) ?? '';
  String get url => str(network['url']) ?? str(network['path']) ?? str(payload['url']) ?? '';
  String get statusCode =>
      str(network['statusCode']) ??
      str(context['status_code']) ??
      str(payload['statusCode']) ??
      '';

  /// True when payload includes a dedicated `breadcrumbs` array (not only screenTrail).
  bool get hasActivityBreadcrumbs {
    final raw = payload['breadcrumbs'];
    return raw is List && raw.isNotEmpty;
  }

  /// Activity breadcrumbs (network / lifecycle / errors). Not the screen route trail.
  List<Map<String, dynamic>> get breadcrumbs {
    if (hasActivityBreadcrumbs) {
      return (payload['breadcrumbs'] as List)
          .whereType<Map>()
          .map((e) => _normalizeCrumb(Map<String, dynamic>.from(e)))
          .toList();
    }
    // Older payloads only sent screenTrail / userFlow.
    return screenTrail;
  }

  /// Screen / route trail when the SDK sends `screenTrail` (or legacy `userFlow`).
  List<Map<String, dynamic>> get screenTrail {
    final raw = payload['screenTrail'] ?? payload['userFlow'];
    if (raw is! List) return [];
    return raw.whereType<Map>().map((e) => _normalizeCrumb(Map<String, dynamic>.from(e))).toList();
  }

  static Map<String, dynamic> _normalizeCrumb(Map<String, dynamic> step) {
    final route = str(step['route']);
    final screenName = str(step['screenName']);
    final message = str(step['message']);
    final label = str(step['label']) ?? str(step['name']) ?? screenName ?? message ?? route ?? 'step';
    final at = str(step['timestamp']) ?? str(step['at']) ?? str(step['time']);
    final nav = parseNavTransition(step);
    return {
      ...step,
      'label': label,
      'name': label,
      if (route != null) 'route': route,
      'navigationType': nav.isKnown ? nav.wire : str(step['navigationType']),
      'navigationLabel': nav.label,
      'hasNavigationType': nav.isKnown,
      if (at != null) ...{'timestamp': at, 'at': at},
    };
  }

  bool get breadcrumbsMissingNavType =>
      screenTrail.isNotEmpty && screenTrail.any((s) => s['hasNavigationType'] != true);

  Map<String, dynamic> get overview => asMap(payload['overview']);
  Map<String, dynamic> get context => asMap(payload['context']);

  String? get errorCode => str(context['error_code']) ?? str(custom['error_code']);
  String? get errorMessage => str(context['error_message']) ?? str(custom['error_message']);
  String? get failureOutcome => str(context['outcome']) ?? str(custom['outcome']);
  String? get failureArea => str(context['area']) ?? str(custom['area']);

  /// Build a network map from the last failing network breadcrumb + context fields.
  Map<String, dynamic> _networkFromTrail() {
    Map<String, dynamic>? failing;
    for (final step in breadcrumbs) {
      if (str(step['type']) != 'network') continue;
      final code = int.tryParse('${step['statusCode'] ?? ''}');
      final level = str(step['level']);
      final failed = level == 'error' || (code != null && code >= 400);
      if (!failed) continue;
      if (str(step['url']) == null && str(step['path']) == null) continue;
      failing = step;
    }
    if (failing == null) return const {};

    final ctxStatus = int.tryParse('${context['status_code'] ?? ''}');
    final crumbStatus = int.tryParse('${failing['statusCode'] ?? ''}');
    final status = crumbStatus ?? ctxStatus;
    final err = errorMessage ?? str(failing['error']) ?? str(failing['message']);

    return {
      'method': failing['method'] ?? 'REQUEST',
      'url': failing['url'] ?? failing['path'],
      if (status != null) 'statusCode': status,
      'hasResponse': status != null,
      if (failing['durationMs'] != null) 'durationMs': failing['durationMs'],
      if (failing['errorType'] != null) 'errorType': failing['errorType'],
      if (err != null && err.isNotEmpty) 'error': err,
      if (failing['slowThresholdMs'] != null) 'slowThresholdMs': failing['slowThresholdMs'],
      if (failing['slow'] == true) 'slow': true,
      'inferredFrom': 'breadcrumb',
    };
  }

  List<DetailField> releaseFields() => [
        DetailField('Release', release, mono: true, highlight: true),
        DetailField('Environment', environment, highlight: true),
        DetailField('Platform', platform),
        DetailField('App version', appVersionLabel, highlight: true),
        if (buildNumber != null) DetailField('Build number', buildNumber!, highlight: true),
        DetailField('Package / bundle', str(payload['packageName']) ?? str(payload['bundleId']) ?? str(asMap(payload['release'])['bundleId']) ?? '—', mono: true),
        DetailField('Event ID', str(event['id']) ?? '—', mono: true),
        DetailField('Occurred', str(event['occurredAt']) ?? '—'),
        DetailField('Received', str(enrichment['receivedAt']) ?? str(event['createdAt']) ?? '—'),
      ];

  List<DetailField> deviceFields() => [
        DetailField('Device name', str(device['deviceName']) ?? '—', highlight: true),
        DetailField('Platform', platform, highlight: true),
        DetailField('OS version', str(device['osVersion']) ?? '—'),
        DetailField('Model', '${str(device['manufacturer']) ?? ''} ${str(device['deviceModel']) ?? ''}'.trim().isEmpty ? '—' : '${str(device['manufacturer']) ?? ''} ${str(device['deviceModel']) ?? ''}'.trim()),
        if (device['isSimulator'] == true) DetailField('Simulator', 'Yes'),
        if (device['ramTotalMb'] != null) DetailField('RAM', '${device['ramFreeMb'] ?? '?'}/${device['ramTotalMb']} MB'),
        if (device['diskFreeMb'] != null) DetailField('Disk free', '${device['diskFreeMb']} MB'),
        DetailField('Dark mode', device['darkMode'] == true ? 'Yes' : 'No'),
        if (deviceGeo['timezone'] != null) DetailField('Timezone', str(deviceGeo['timezone'])!),
        if (deviceGeo['locale'] != null) DetailField('Locale', str(deviceGeo['locale'])!),
        if (deviceGeo['languageCode'] != null) DetailField('Language', str(deviceGeo['languageCode'])!),
        if (deviceGeo['localeCountry'] != null || deviceGeo['countryCode'] != null)
          DetailField('Locale region', str(deviceGeo['localeCountry']) ?? str(deviceGeo['countryCode'])!),
        if (deviceGeo['country'] != null && deviceGeo['countrySource'] != null)
          DetailField('Geo package', '${deviceGeo['country']} (${str(deviceGeo['countrySource'])})'),
        if (device['installId'] != null) DetailField('Install ID', str(device['installId'])!, mono: true),
        if (device['anonymousId'] != null && device['anonymousId'] != device['installId'])
          DetailField('Anonymous ID', str(device['anonymousId'])!, mono: true),
        if (device['launchCount'] != null) DetailField('Launch #', '${device['launchCount']}'),
        if (device['daysSinceInstall'] != null) DetailField('Days since install', '${device['daysSinceInstall']}'),
        DetailField('Device ID', str(device['id']) ?? str(device['deviceId']) ?? '—', mono: true),
        DetailField('App version', appVersionLabel, highlight: true),
        if (buildNumber != null) DetailField('Build number', buildNumber!),
        DetailField('Battery', str(device['batteryLevel']) != null ? '${((double.tryParse(device['batteryLevel'].toString()) ?? 0) * 100).round()}%' : '—'),
        DetailField('Online', str(device['isOnline']) ?? str(asMap(device['connectivity'])['isOnline']) ?? '—'),
        if (_connectivityLabel() != null) DetailField('Connectivity', _connectivityLabel()!, highlight: true),
      ];

  String? _connectivityLabel() {
    final c = device['connectivity'];
    if (c is List && c.isNotEmpty) {
      return c.map((e) => e.toString()).where((s) => s.isNotEmpty).join(', ');
    }
    if (c is Map) {
      final type = str(c['type']) ?? str(c['name']);
      if (type != null && type.isNotEmpty) return type;
    }
    final s = str(c);
    if (s == null || s.isEmpty || s == '—') return null;
    return s;
  }

  List<DetailField> userFields() => [
        DetailField('User ID', userIdMasked, mono: true, highlight: true),
        if (userEmail != '—') DetailField('Email', userEmail, highlight: true),
        if (installId != '—') DetailField('Install ID', installId, mono: true),
        if (isGuestUser) DetailField('Account', 'Guest (device id)', highlight: true),
        DetailField('Session ID', sessionId, mono: true),
        DetailField('Connection country', country),
        if (localeCountry != '—' && localeCountry != connectionCountryCode)
          DetailField('Locale region', localeCountry),
        DetailField('City', city),
        DetailField('IP hash', str(enrichment['clientIpHash']) ?? '—', mono: true),
        ..._extraMap(user, skip: {'id', 'userId', 'sessionId', 'email', 'installId', 'anonymousId'}),
      ];

  Map<String, dynamic> get sessionSummary =>
      payload['summary'] is Map ? Map<String, dynamic>.from(payload['summary'] as Map) : {};

  List<DetailField> screenFields() => [
        DetailField('Current screen', route == '—' ? route : safeText(route), highlight: true),
        if (screen['currentScreenMs'] != null) DetailField('Time on screen', '${screen['currentScreenMs']} ms'),
        DetailField('Level', level.toUpperCase(), highlight: true),
        if (category.isNotEmpty) DetailField('Category', category, highlight: true),
        if (type == 'session' && str(payload['durationMs']) != null)
          DetailField('Session duration', _fmtDuration(payload['durationMs']), highlight: true),
        if (type == 'session' && str(payload['action']) != null)
          DetailField('Session action', str(payload['action'])!, highlight: true),
        if (type == 'session' && sessionSummary.isNotEmpty) ...[
          if (sessionSummary['screensVisited'] != null)
            DetailField('Screens visited', '${sessionSummary['screensVisited']}'),
          if (sessionSummary['networkCalls'] != null)
            DetailField('Network calls', '${sessionSummary['networkCalls']}'),
          if (sessionSummary['errors'] != null) DetailField('Errors', '${sessionSummary['errors']}'),
          if (sessionSummary['actions'] != null) DetailField('User actions', '${sessionSummary['actions']}'),
          if (sessionSummary['longestScreen'] != null)
            DetailField('Longest screen', '${sessionSummary['longestScreen']} (${sessionSummary['longestScreenMs']} ms)'),
        ],
        DetailField('Transport type', type),
        DetailField('Message', message),
      ];

  List<String> networkSummaryLines() {
    if (network.isEmpty) return [];
    final lines = networkReadable['lines'];
    if (lines is List) return lines.whereType<String>().toList();
    return [
      if (method.isNotEmpty || url.isNotEmpty)
        'Network: ${method.isEmpty ? '' : '$method '}${url.isEmpty ? '' : safeText(url)}'
            '${statusCode.isEmpty ? '' : ' → $statusCode'}',
    ];
  }

  List<DetailField> failureFields() {
    final msg = errorMessage;
    final code = errorCode;
    final status = statusCode.isNotEmpty ? statusCode : null;
    final outcome = failureOutcome;
    final area = failureArea;
    if (msg == null && code == null && status == null && outcome == null && area == null) {
      return const [];
    }
    return [
      if (msg != null && msg.isNotEmpty) DetailField('Error message', msg, highlight: true, block: true),
      if (code != null && code.isNotEmpty) DetailField('Error code', code, highlight: true, mono: true),
      if (status != null) DetailField('HTTP status', status, highlight: true),
      if (outcome != null && outcome.isNotEmpty)
        DetailField('Outcome', prettyProductScalar(outcome), highlight: true),
      if (area != null && area.isNotEmpty) DetailField('Area', prettyProductScalar(area)),
    ];
  }

  List<DetailField> networkFields() {
    if (method.isEmpty && url.isEmpty && statusCode.isEmpty && type != 'network') return [];
    final hasResponse = network['hasResponse'] == true || statusCode.isNotEmpty;
    final responseText = _networkResponseText();
    return [
      if (method.isNotEmpty) DetailField('Method', method, highlight: true),
      if (url.isNotEmpty) DetailField('URL / path', safeText(url), mono: true, highlight: true),
      if (statusCode.isNotEmpty) DetailField('Status code', statusCode, highlight: true),
      if (!hasResponse && type == 'network') DetailField('Response', 'No response received', highlight: true),
      if (network['errorType'] != null) DetailField('Error type', str(network['errorType'])!, highlight: true),
      if (network['error'] != null) DetailField('Error', str(network['error'])!),
      if (responseText != null) DetailField('Network response', responseText, mono: true, block: true),
      if (network['durationMs'] != null) DetailField('Duration', '${network['durationMs']} ms'),
      if (network['slow'] == true)
        DetailField('Slow request', 'Yes (≥ ${network['slowThresholdMs'] ?? '—'} ms)', highlight: true),
      if (networkInferred) DetailField('Source', 'Inferred from session trail', highlight: true),
      if (network['traceId'] != null) DetailField('Trace ID', str(network['traceId'])!, mono: true),
      if (network['curl'] != null) DetailField('cURL', safeText(str(network['curl'])!), mono: true),
    ];
  }

  String? _networkResponseText() {
    final resp = asMap(network['response']);
    if (resp.isEmpty) return null;

    final out = <String, dynamic>{...resp};
    final body = out.remove('body');
    if (body != null) out['body'] = _parseBody(body);

    if (out.isEmpty) return null;
    try {
      return const JsonEncoder.withIndent('  ').convert(out);
    } catch (_) {
      return out.toString();
    }
  }

  static dynamic _parseBody(dynamic body) {
    if (body is! String) return body;
    final trimmed = body.trim();
    if (trimmed.isEmpty) return body;
    try {
      return jsonDecode(trimmed);
    } catch (_) {
      return body;
    }
  }

  List<DetailField> issueFields() {
    final i = issue;
    if (i == null) return [];
    return [
      DetailField('Issue title', str(i['title']) ?? '—', highlight: true),
      DetailField('Status', str(i['status']) ?? '—'),
      DetailField('Events in group', str(i['eventCount']) ?? '—'),
      DetailField('Issue group', str(i['fingerprint']) ?? '—', mono: true),
      DetailField('First seen', str(i['firstSeenAt']) ?? '—'),
      DetailField('Last seen', str(i['lastSeenAt']) ?? '—'),
    ];
  }

  /// Product tags (`custom` / `context` / unknown payload keys). Later keys win.
  Map<String, dynamic> productFieldsMap() {
    const known = {
      'message', 'stack', 'stackTrace', 'stacktrace', 'release', 'environment', 'level', 'category',
      'user', 'device', 'screen', 'network', 'method', 'url', 'statusCode', 'route', 'breadcrumbs',
      'userFlow', 'screenTrail', 'custom', 'context', 'overview', 'session', 'sessionId',
      'diagnosis', 'diagnosisContext',
    };
    final out = <String, dynamic>{};
    for (final e in payload.entries) {
      if (known.contains(e.key)) continue;
      out[e.key] = e.value;
    }
    out.addAll(custom);
    out.addAll(context);
    return out;
  }

  Map<String, dynamic> get productReadable => productReadableFrom(productFieldsMap());

  List<DetailField> customFields() {
    final out = <DetailField>[];
    for (final e in productFieldsMap().entries) {
      out.add(DetailField(e.key, _fmt(e.value), mono: e.value is Map || e.value is List));
    }
    return out;
  }

  List<String> summaryLines() => [
        if (hasDiagnosis && diagnosisSummary.isNotEmpty) 'Diagnosis: $diagnosisSummary',
        'Level: ${level.toUpperCase()}${category.isNotEmpty ? ' · $category' : ''}',
        if (environment != '—') 'Environment: $environment',
        if (errorCode != null) 'Error code: $errorCode',
        if (errorMessage != null && errorMessage!.isNotEmpty) 'Error: $errorMessage',
        if (statusCode.isNotEmpty) 'HTTP status: $statusCode',
        if (failureOutcome != null) 'Outcome: ${prettyProductScalar(failureOutcome)}',
        if (failureArea != null) 'Area: ${prettyProductScalar(failureArea)}',
        if (route != '—') 'User was on screen: ${maskIdentifiers(route)}',
        if (screenTrail.isNotEmpty) 'Screen trail: ${screenTrail.length} steps',
        if (breadcrumbsMissingNavType)
          'Note: navigation type (push/pop/…) not recorded — update scout_logger_plus screenTrail',
        if (platform != '—') 'Platform: $platform · $appVersionLabel',
        if (str(device['deviceModel']) != null) 'Device: ${device['deviceModel']}',
        if (_connectivityLabel() != null) 'Connectivity: ${_connectivityLabel()}',
        if (userId != '—') 'User ID: $userId',
        if (country != '—')
          'Location: $locationLabel (${eventGeoSourceLabel(geoSource)})',
        ...networkSummaryLines(),
        if (issue != null) 'Grouped with ${issue!['eventCount']} similar events',
      ];

  List<DetailField> _extraMap(Map<String, dynamic> map, {Set<String> skip = const {}}) {
    final out = <DetailField>[];
    for (final e in map.entries) {
      if (skip.contains(e.key)) continue;
      out.add(DetailField(e.key, _fmt(e.value), mono: e.value is Map || e.value is List));
    }
    return out;
  }

  static String _fmt(dynamic v) {
    if (v == null) return '—';
    if (v is Map || v is List) return const JsonEncoder.withIndent('  ').convert(v);
    return v.toString();
  }

  static String _fmtDuration(dynamic ms) {
    final totalSec = ((ms is num ? ms.toInt() : int.tryParse('$ms')) ?? 0) ~/ 1000;
    if (totalSec < 60) return '${totalSec}s';
    final m = totalSec ~/ 60;
    final s = totalSec % 60;
    if (m < 60) return s == 0 ? '${m}m' : '${m}m ${s}s';
    final h = m ~/ 60;
    final rm = m % 60;
    return rm == 0 ? '${h}h' : '${h}h ${rm}m';
  }
}

class DetailField {
  DetailField(this.label, this.value, {this.mono = false, this.highlight = false, this.block = false});
  final String label;
  final String value;
  final bool mono;
  final bool highlight;
  /// Full-width stacked layout (e.g. network response body).
  final bool block;
}

String prettyJson(dynamic v) {
  if (v == null) return '';
  try {
    return const JsonEncoder.withIndent('  ').convert(v);
  } catch (_) {
    return v.toString();
  }
}

String bugReport(EventView v, String projectId) {
  final buf = StringBuffer()
    ..writeln('Scout Logger — Bug Report')
    ..writeln('Project: $projectId')
    ..writeln('Event: ${v.event['id']}')
    ..writeln('Time: ${v.event['occurredAt']}')
    ..writeln()
    ..writeln('## Summary')
    ..writeln(v.message)
    ..writeln()
    ..writeln('## Environment')
    ..writeln('Release: ${v.release}')
    ..writeln('Platform: ${v.platform} ${v.appVersionLabel}')
    ..writeln('User: ${v.userId}')
    ..writeln();
  if (v.stack.isNotEmpty) {
    buf.writeln('## Stack trace');
    buf.writeln(v.stack);
    buf.writeln();
  }
  buf.writeln('## Payload');
  buf.writeln(maskIdentifiers(prettyJson(v.payload)));
  return buf.toString();
}
