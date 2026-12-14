/// Collapses a request URL to a stable route: drops scheme/host/query/fragment,
/// percent-decodes, replaces dynamic id segments with `:id`, and strips leading
/// host/context segments before a known API root.
/// Feeds network issue fingerprints — changing output splits existing issues.
String normalizeRoute(String url) {
  if (url.isEmpty) return '';
  var path = Uri.tryParse(url)?.path ?? url.split('?').first.split('#').first;
  if (path.isEmpty) path = url.split('?').first.split('#').first;
  if (path.isEmpty) return '';
  final segs = [
    for (final s in path.split('/'))
      isDynamicSegment(s) ? ':id' : _decodeSegment(s),
  ];
  return _stripLeadingContext(segs).join('/');
}

bool isDynamicSegment(String s) {
  final d = _decodeSegment(s).trim();
  if (RegExp(r'^\d+$').hasMatch(d)) return true;
  if (RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$').hasMatch(d)) {
    return true;
  }
  final hex = d.replaceAll(RegExp(r'\s+'), '');
  return hex.length >= 16 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(hex) && RegExp(r'^[0-9a-fA-F\s]+$').hasMatch(d);
}

String _decodeSegment(String s) {
  if (!s.contains('%')) return s;
  try {
    return Uri.decodeComponent(s);
  } catch (_) {
    return s;
  }
}

/// EPA paths start at `EPAMobileAppServices`; Egypt auth keeps a leading `:id`
/// before `mob` and drops a `khadamat` context segment in between.
const _dropPrefixRoots = {'epamobileappservices'};
const _keepLeadingIdRoots = {'mob'};

List<String> _stripLeadingContext(List<String> segs) {
  final lead = segs.isNotEmpty && segs.first.isEmpty;
  final body = lead ? segs.sublist(1) : [...segs];
  for (var i = 0; i < body.length; i++) {
    final key = body[i].toLowerCase();
    if (_dropPrefixRoots.contains(key)) {
      return [if (lead) '', ...body.sublist(i)];
    }
    if (_keepLeadingIdRoots.contains(key)) {
      final keepId = body.take(i).contains(':id');
      return [if (lead) '', if (keepId) ':id', ...body.sublist(i)];
    }
  }
  return segs;
}
