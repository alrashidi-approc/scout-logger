import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:scout_models/scout_models.dart'
    show inferNetworkFailureKind, isClientSideFailureKind, networkFailureLabel, normalizeRoute;

import 'insights.dart';

String newId() {
  final r = Random.secure();
  final bytes = List<int>.generate(16, (_) => r.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Stable id for ingest dedupe: client `id` when present, else hash of project+type+ts+payload.
String ingestEventId({
  String? clientId,
  required String projectId,
  required String type,
  required String timestamp,
  required Map<String, dynamic> payload,
}) {
  final client = clientId?.trim();
  if (client != null && client.isNotEmpty) return client;
  return sha256
      .convert(utf8.encode('$projectId|$type|$timestamp|${jsonEncode(payload)}'))
      .toString()
      .substring(0, 32);
}

String slugify(String input) {
  final s = input.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'-+'), '-');
  return s.replaceAll(RegExp(r'^-|-$'), '');
}

String hashIngestKey(String rawKey) => sha256.convert(utf8.encode(rawKey)).toString();

String generateIngestKey() => 'sk_live_${newId()}';

String buildDsn({required String publicUrl, required String projectId, required String rawKey}) {
  final uri = Uri.parse(publicUrl.replaceAll(RegExp(r'/+$'), ''));
  return '${uri.scheme}://$rawKey@${uri.host}:${uri.port}/$projectId';
}

/// Normalized route of a network event (`/api/orders/:id`), '' without a URL.
String networkRoute(Map<String, dynamic> payload) {
  final network = payload['network'] is Map ? payload['network'] as Map : const {};
  return normalizeRoute((network['url'] ?? payload['url'] ?? payload['path'] ?? '').toString());
}

/// Fingerprint group for a network call: 4xx status, `5xx`, client, or failure kind.
String networkFailureGroup(Map network) {
  final readable = network['readable'] is Map ? Map<String, dynamic>.from(network['readable'] as Map) : const <String, dynamic>{};
  final kind = readable['failureKind']?.toString() ?? inferNetworkFailureKind(network);
  if (isClientSideFailureKind(kind)) return 'client';
  final status = int.tryParse('${network['statusCode'] ?? ''}');
  if (status != null && status >= 500) return '5xx';
  if (status != null && status >= 400) return '$status';
  if (kind == null || kind.isEmpty) return 'unknown';
  return kind;
}

String eventFingerprint(String type, Map<String, dynamic> payload, {List<String>? inAppPackages}) {
  if (type == 'network') {
    final network = payload['network'] is Map ? Map<String, dynamic>.from(payload['network'] as Map) : <String, dynamic>{};
    final method = (network['method']?.toString() ?? 'GET').toUpperCase();
    return 'v3:${sha256.convert(utf8.encode('network|$method|${networkRoute(payload)}|${networkFailureGroup(network)}'))}';
  }
  // v3: in-app frames only. Generic exceptions hash type + message + top file.
  // Stable signatures (PlatformException code, Invalid image data) omit frames.
  final category = payload['category']?.toString() ?? '';
  final raw = payload['message']?.toString() ?? '';
  final message = normalizeMessage(raw);
  final packages = inAppPackages ?? inferInAppPackages(stackFromPayload(payload));
  final frames = stackFrames(stackFromPayload(payload), inAppPackages: packages);
  final framePart = !fingerprintUsesStack(message)
      ? ''
      : isGenericException(raw, message) || frames.isEmpty
          ? (culpritPath(stackFromPayload(payload), inAppPackages: packages) ?? '')
          : frames.take(3).map((f) => f.key).join('|');
  return 'v3:${sha256.convert(utf8.encode('$type|$category|$message|$framePart'))}';
}

/// Pre-v3 error fingerprint — used only to find a predecessor on insert.
String v2Fingerprint(String type, Map<String, dynamic> payload) {
  if (type == 'network') {
    final network = payload['network'] is Map ? payload['network'] as Map : const {};
    final method = (network['method']?.toString() ?? 'GET').toUpperCase();
    return sha256.convert(utf8.encode('network|$method|${_legacyNetworkRoute(payload)}')).toString();
  }
  final category = payload['category']?.toString() ?? '';
  final message = _legacyNormalizeMessage(payload['message']?.toString() ?? '');
  final frames = _legacyUsesStack(message)
      ? _legacyStackFrames(stackFromPayload(payload)).take(3).map((f) => f.key).join('|')
      : '';
  return 'v2:${sha256.convert(utf8.encode('$type|$category|$message|$frames'))}';
}

/// I11 secondary grouping: `context.failure_layer` + `platform_code` + normalized message, only
/// when the app sent either key. Feeds similar issues (I10) — never the fingerprint.
String? issueGroupHint(Map<String, dynamic> payload) {
  final context = payload['context'] is Map ? payload['context'] as Map : const {};
  final layer = context['failure_layer']?.toString().trim() ?? '';
  final code = context['platform_code']?.toString().trim() ?? '';
  if (layer.isEmpty && code.isEmpty) return null;
  return sha256.convert(utf8.encode('$layer|$code|${normalizeMessage(payload['message']?.toString() ?? '')}')).toString();
}

/// The v1 error / crash fingerprint (raw message + first stack line) — finds a v2 issue's predecessor.
String legacyFingerprint(String type, Map<String, dynamic> payload) {
  final frame = (stackFromPayload(payload) ?? '').split('\n').where((l) => l.trim().isNotEmpty).firstOrNull ?? '';
  return sha256.convert(utf8.encode('$type|${payload['category'] ?? ''}|${payload['message'] ?? ''}|$frame')).toString();
}

/// [message] with dynamic parts (URLs, emails, ids, quoted tokens, numbers)
/// replaced by placeholders, so one failure groups regardless of its values.
///
/// PlatformException keeps type + code only (plugin detail / versions dropped).
/// Image-decode noise collapses to a fixed `Invalid image data` signature.
String normalizeMessage(String message) {
  final trimmed = message.trim();
  final platform = RegExp(r'^PlatformException\(\s*([^,)]+)').firstMatch(trimmed);
  if (platform != null) {
    return 'PlatformException(${platform.group(1)!.trim()})';
  }
  if (RegExp(r'Invalid image data', caseSensitive: false).hasMatch(trimmed)) {
    return 'Invalid image data';
  }
  final attest = RegExp(
    r'^(BootstrapApiException)\([^)]*code:\s*([A-Za-z0-9_]+)',
    caseSensitive: false,
  ).firstMatch(trimmed);
  if (attest != null) return '${attest.group(1)}(${attest.group(2)})';
  return trimmed
      .replaceAll(RegExp(r'\b\d+:\d{2}:\d{2}(?:\.\d+)?\b'), '<duration>')
      .replaceAll(RegExp(r'\b[a-z][a-z0-9+.-]*://\S+', caseSensitive: false), '<url>')
      .replaceAll(RegExp(r'[\w.+-]+@[\w-]+(\.[\w-]+)+'), '<email>')
      .replaceAll(RegExp(r'\S*X-Amz-\S+', caseSensitive: false), '<url>')
      .replaceAll(RegExp(r'\b(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s]*)?', caseSensitive: false), '<url>')
      .replaceAll(RegExp(r'(?:%[0-9A-Fa-f]{2})+\S*'), '<enc>')
      .replaceAll(
        RegExp(r'\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', caseSensitive: false),
        '<id>',
      )
      .replaceAll(RegExp(r'\b(0x[0-9a-f]+|(?=[0-9a-f]*\d)[0-9a-f]{8,})\b', caseSensitive: false), '<id>')
      .replaceAll(RegExp(r'''(['"`])[^\s'"`]{1,200}\1'''), '<str>')
      .replaceAll(RegExp(r'(?<![A-Za-z_])\d+(\.\d+)?'), '<num>')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

bool isGenericException(String raw, String normalized) {
  final hay = '${raw.toLowerCase()} ${normalized.toLowerCase()}';
  const needles = [
    'timeoutexception',
    'null check operator used on a null value',
    'rangeerror',
    'ui_stuck_loading',
    'firebase app check',
    'clientexception',
    'httpexception',
    'socketexception',
  ];
  return needles.any(hay.contains);
}

/// Stable exception signatures hash without stack frames (see [eventFingerprint]).
bool fingerprintUsesStack(String normalizedMessage) {
  if (normalizedMessage.startsWith('PlatformException(')) return false;
  if (normalizedMessage.startsWith('BootstrapApiException(')) return false;
  if (normalizedMessage == 'Invalid image data') return false;
  return true;
}

/// Issue title: diagnosis summary → SDK overview title → `METHOD route · faultLabel`
/// → `culpritFile: normalized message` → message → `category · type`.
String eventTitle(String type, Map<String, dynamic> payload) {
  final summary = _diagnosis(payload)['summary']?.toString().trim() ?? '';
  if (summary.isNotEmpty) return _clip(summary);

  final overview = payload['overview'] is Map ? Map<String, dynamic>.from(payload['overview'] as Map) : <String, dynamic>{};
  final overviewTitle = overview['title']?.toString();
  if (overviewTitle != null && overviewTitle.isNotEmpty) return _clip(overviewTitle);

  if (type == 'network') {
    final network = payload['network'] is Map ? Map<String, dynamic>.from(payload['network'] as Map) : payload;
    final method = network['method'] ?? 'GET';
    final url = (network['url'] ?? network['path'] ?? '/').toString();
    final readable = network['readable'] is Map ? network['readable'] as Map : const {};
    final stored = readable['failureLabel']?.toString().trim() ?? '';
    final fault = readable['faultLabel']?.toString() ?? '';
    final kind = readable['failureKind']?.toString() ?? inferNetworkFailureKind(network);
    final status = int.tryParse('${network['statusCode'] ?? ''}');
    final label = stored.isNotEmpty
        ? stored
        : (fault.isNotEmpty
            ? fault
            : (kind != null && kind != 'unknown' ? networkFailureLabel(kind, statusCode: status) : ''));
    return '$method ${normalizeRoute(url)}${label.isEmpty ? '' : ' · $label'}';
  }
  final message = payload['message']?.toString() ?? '';
  final culprit = stackFrames(stackFromPayload(payload)).firstOrNull?.key;
  final file = culprit == null ? null : RegExp(r'([\w-]+\.dart)').firstMatch(culprit)?.group(1);
  if (message.isNotEmpty) {
    final normalized = normalizeMessage(message);
    return _clip(file == null ? normalized : '$file: $normalized');
  }
  final category = payload['category']?.toString();
  if (category != null && category.isNotEmpty) return '$category · $type';
  return type;
}

/// How much to trust [eventTitle]: 0 heuristic, 1–3 diagnosis confidence
/// low / medium (or unset) / high. A stored title is only replaced by an equal or higher rank.
int titleRank(Map<String, dynamic> payload) {
  final diagnosis = _diagnosis(payload);
  if ((diagnosis['summary']?.toString().trim() ?? '').isEmpty) return 0;
  return switch (diagnosis['confidence']?.toString().toLowerCase()) { 'high' => 3, 'low' => 1, _ => 2 };
}

/// Clipped `diagnosis.summary` / `likelyCause`, only when the SDK sent a summary.
({String summary, String? likelyCause})? diagnosisBrief(Map<String, dynamic> payload) {
  final d = _diagnosis(payload);
  final summary = d['summary']?.toString().trim() ?? '';
  final cause = d['likelyCause']?.toString().trim() ?? '';
  return summary.isEmpty ? null : (summary: _clip(summary), likelyCause: cause.isEmpty ? null : _clip(cause));
}

Map _diagnosis(Map<String, dynamic> payload) => payload['diagnosis'] is Map ? payload['diagnosis'] as Map : const {};

String _clip(String s) => s.length > 200 ? '${s.substring(0, 200)}…' : s;

/// `release` wins as sent (name before version — stored in events / releases);
/// otherwise falls back to `release.id`, then non-blank `app.version` / `app.build`.
String? releaseFromPayload(Map<String, dynamic> payload) {
  final raw = payload['release'];
  final direct = raw is Map ? raw['name'] ?? raw['version'] ?? raw['id'] : raw;
  if (direct != null) return direct.toString();
  final app = payload['app'];
  final v = app is Map ? (app['version'] ?? app['build'])?.toString().trim() : null;
  return v != null && v.isNotEmpty ? v : null;
}

String _legacyNetworkRoute(Map<String, dynamic> payload) {
  final network = payload['network'] is Map ? payload['network'] as Map : const {};
  final url = (network['url'] ?? payload['url'] ?? payload['path'] ?? '').toString();
  if (url.isEmpty) return '';
  var path = Uri.tryParse(url)?.path ?? url.split('?').first.split('#').first;
  if (path.isEmpty) path = url.split('?').first.split('#').first;
  if (path.isEmpty) return '';
  return path.split('/').map((s) {
    if (RegExp(r'^\d+$').hasMatch(s)) return ':id';
    if (RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$').hasMatch(s)) {
      return ':id';
    }
    if (RegExp(r'^[0-9a-fA-F]{16,}$').hasMatch(s)) return ':id';
    return s;
  }).join('/');
}

String _legacyNormalizeMessage(String message) {
  final trimmed = message.trim();
  final platform = RegExp(r'^PlatformException\(\s*([^,)]+)').firstMatch(trimmed);
  if (platform != null) return 'PlatformException(${platform.group(1)!.trim()})';
  if (RegExp(r'Invalid image data', caseSensitive: false).hasMatch(trimmed)) return 'Invalid image data';
  return trimmed
      .replaceAll(RegExp(r'\b[a-z][a-z0-9+.-]*://\S+', caseSensitive: false), '<url>')
      .replaceAll(RegExp(r'[\w.+-]+@[\w-]+(\.[\w-]+)+'), '<email>')
      .replaceAll(
        RegExp(r'\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', caseSensitive: false),
        '<id>',
      )
      .replaceAll(RegExp(r'\b(0x[0-9a-f]+|(?=[0-9a-f]*\d)[0-9a-f]{8,})\b', caseSensitive: false), '<id>')
      .replaceAll(RegExp(r'''(['"`])[^\s'"`]{1,200}\1'''), '<str>')
      .replaceAll(RegExp(r'(?<![A-Za-z_])\d+(\.\d+)?'), '<num>')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

bool _legacyUsesStack(String normalizedMessage) {
  if (normalizedMessage.startsWith('PlatformException(')) return false;
  if (normalizedMessage == 'Invalid image data') return false;
  return true;
}

List<({String raw, String key})> _legacyStackFrames(String? trace) {
  final dartSdk = RegExp(r'(^|[\s(])dart:');
  bool inApp(String lower) =>
      !lower.contains(dartSdk) &&
      !lower.contains('package:flutter/') &&
      !lower.contains('package:flutter_') &&
      (lower.startsWith('#') || lower.contains('.dart') || lower.contains('package:'));
  String key(String line) => line
      .replaceFirst(RegExp(r'^#\d+\s+'), '')
      .replaceAll(RegExp(r'\.?<anonymous closure>|\.<fn>'), '')
      .replaceAll(RegExp(r'(?<=\.dart)(:\d+)+|(?<=\.dart)\s+\d+:\d+'), '')
      .replaceAll(RegExp(r'\s+'), ' ');
  return [
    for (final line in (trace ?? '').split('\n').map((l) => l.trim()))
      if (inApp(line.toLowerCase())) (raw: line, key: key(line)),
  ];
}