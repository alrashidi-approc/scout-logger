import 'route.dart';

final _ws = RegExp(r'[\s\u00A0\u2000-\u200A]+');
final _sep = RegExp(r'[_\-\s]+');
const _suffixes = ['screen', 'page', 'view'];

/// Canonical screen key for a project's discovered-screens catalog.
/// Does not reuse [normalizeRoute]: that function strips host/context
/// segments used by network issue fingerprints.
String normalizeScreenKey(String raw) {
  var s = raw.trim().replaceAll(_ws, ' ');
  if (s.isEmpty) return '';
  s = s.split('?').first.split('#').first;
  if (s.length > 1 && s.endsWith('/')) s = s.substring(0, s.length - 1);
  final lead = s.startsWith('/');
  final segs = [
    for (final part in s.split('/'))
      if (part.isNotEmpty) _canonSegment(part),
  ];
  final joined = segs.join('/');
  if (joined.isEmpty) return lead ? '/' : '';
  return lead ? '/$joined' : joined;
}

String _canonSegment(String s) {
  var d = s.contains('%') ? _decode(s) : s;
  d = d.trim().replaceAll(_ws, ' ');
  if (d == ':id' || d == '{id}' || isDynamicSegment(d)) return ':id';
  return d.toLowerCase();
}

String _decode(String s) {
  try {
    return Uri.decodeComponent(s);
  } catch (_) {
    return s;
  }
}

/// Owner-confirmed merge candidates. Never applied automatically.
List<({String a, String b})> screenMergeSuggestions(Iterable<String> keys) {
  final list = keys.map(normalizeScreenKey).where((k) => k.isNotEmpty).toSet().toList()..sort();
  final out = <({String a, String b})>[];
  for (var i = 0; i < list.length; i++) {
    for (var j = i + 1; j < list.length; j++) {
      if (_nearDuplicate(list[i], list[j])) out.add((a: list[i], b: list[j]));
    }
  }
  return out;
}

bool _nearDuplicate(String a, String b) {
  if (a == b) return false;
  if (_foldSep(a) == _foldSep(b)) return true;
  if (_stripSuffix(a) == _stripSuffix(b) && _stripSuffix(a).isNotEmpty) return true;
  if (_pluralTwin(a, b)) return true;
  if (a.length >= 6 && b.length >= 6 && _damerau(a, b) == 1) return true;
  return false;
}

String _foldSep(String s) => s.replaceAll(_sep, '');

String _stripSuffix(String s) {
  var t = s;
  for (final suf in _suffixes) {
    if (t.endsWith(suf) && t.length > suf.length) {
      t = t.substring(0, t.length - suf.length);
      t = t.replaceAll(RegExp(r'[_\-\s/]+$'), '');
    }
  }
  return t;
}

bool _pluralTwin(String a, String b) {
  String stem(String s) {
    if (s.endsWith('es') && s.length > 3) return s.substring(0, s.length - 2);
    if (s.endsWith('s') && s.length > 2) return s.substring(0, s.length - 1);
    return s;
  }

  return stem(a) == stem(b) && a != b;
}

int _damerau(String a, String b) {
  final m = a.length, n = b.length;
  if ((m - n).abs() > 1) return 2;
  final d = List.generate(m + 1, (_) => List<int>.filled(n + 1, 0));
  for (var i = 0; i <= m; i++) {
    d[i][0] = i;
  }
  for (var j = 0; j <= n; j++) {
    d[0][j] = j;
  }
  for (var i = 1; i <= m; i++) {
    for (var j = 1; j <= n; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      d[i][j] = [
        d[i - 1][j] + 1,
        d[i][j - 1] + 1,
        d[i - 1][j - 1] + cost,
      ].reduce((x, y) => x < y ? x : y);
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
        final t = d[i - 2][j - 2] + 1;
        if (t < d[i][j]) d[i][j] = t;
      }
    }
  }
  return d[m][n];
}
