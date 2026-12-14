const _masked = '[masked]';

final _email = RegExp(r'[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}', caseSensitive: false);
final _jwt = RegExp(r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+');
final _bearer = RegExp(r'Bearer\s+\S+', caseSensitive: false);
final _secretJson = RegExp(
  r'("(?:password|token|secret)"\s*:\s*)("(?:\\.|[^"\\])*"|[^,}\s]+)',
  caseSensitive: false,
);
final _egId = RegExp(r'(?<!\d)\d{14}(?!\d)');
final _kwId = RegExp(r'(?<!\d)\d{12}(?!\d)');
final _card = RegExp(r'(?<!\d)(?:\d[ -]*?){13,19}(?!\d)');
final _phone = RegExp(r'(?:\+|00)?\d[\d\s().-]{7,18}\d');

String scrubSecrets(String text) {
  var out = text.replaceAllMapped(_secretJson, (m) => '${m[1]}"$_masked"');
  out = out.replaceAll(_jwt, _masked);
  out = out.replaceAll(_bearer, 'Bearer $_masked');
  out = out.replaceAll(_email, '[email]');
  out = out.replaceAll(_egId, '[id]');
  out = out.replaceAll(_kwId, '[id]');
  out = out.replaceAllMapped(_card, (m) {
    final digits = m[0]!.replaceAll(RegExp(r'\D'), '');
    return _luhn(digits) ? '[card]' : m[0]!;
  });
  return out.replaceAllMapped(_phone, (m) {
    final digits = m[0]!.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 10) return m[0]!;
    return '[phone]';
  });
}

bool _luhn(String digits) {
  if (digits.length < 13 || digits.length > 19) return false;
  var sum = 0;
  var alt = false;
  for (var i = digits.length - 1; i >= 0; i--) {
    var n = digits.codeUnitAt(i) - 48;
    if (n < 0 || n > 9) return false;
    if (alt) {
      n *= 2;
      if (n > 9) n -= 9;
    }
    sum += n;
    alt = !alt;
  }
  return sum % 10 == 0;
}

Map<String, dynamic> applyNetworkBodyPolicy(
  Map<String, dynamic> payload, {
  bool captureFailedBodies = true,
  bool captureSuccessBodies = false,
  int maxFailedBodyBytes = 2048,
  bool networkCaptureBodies = true,
}) {
  if (payload['network'] is! Map) return payload;
  final network = Map<String, dynamic>.from(payload['network'] as Map);
  final status = int.tryParse('${network['statusCode'] ?? ''}');
  final failed = network['hasResponse'] != true ||
      (status != null && status >= 400) ||
      ((network['error']?.toString().isNotEmpty ?? false) && (status == null || status >= 400));
  final keep = networkCaptureBodies && (failed ? captureFailedBodies : captureSuccessBodies);

  void scrubPart(String key) {
    final part = network[key];
    if (part is! Map) return;
    final next = Map<String, dynamic>.from(part);
    final body = next['body'];
    if (body == null) {
      network[key] = next;
      return;
    }
    if (!keep) {
      next.remove('body');
      network[key] = next;
      return;
    }
    var text = body is String ? body : body.toString();
    if (failed && text.length > maxFailedBodyBytes) {
      text = text.substring(0, maxFailedBodyBytes);
    }
    var scrubbed = scrubSecrets(text);
    if (failed && scrubbed.length > maxFailedBodyBytes) {
      scrubbed = scrubbed.substring(0, maxFailedBodyBytes);
    }
    next['body'] = scrubbed;
    if (scrubbed != text) network['bodyMasked'] = true;
    network[key] = next;
  }

  scrubPart('request');
  scrubPart('response');
  if (network['responseBody'] != null) {
    if (!keep) {
      network.remove('responseBody');
    } else {
      var text = network['responseBody'].toString();
      if (failed && text.length > maxFailedBodyBytes) text = text.substring(0, maxFailedBodyBytes);
      var scrubbed = scrubSecrets(text);
      if (failed && scrubbed.length > maxFailedBodyBytes) {
        scrubbed = scrubbed.substring(0, maxFailedBodyBytes);
      }
      network['responseBody'] = scrubbed;
      if (scrubbed != text) network['bodyMasked'] = true;
    }
  }
  return {...payload, 'network': network};
}
