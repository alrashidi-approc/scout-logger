/// Personal-identifier keys such as `securityUsrId` or `emp_no`.
///
/// Whole-word match after decoding and splitting camelCase, acronyms, digits,
/// and `_-. ` separators. Concatenated lowercase keys are accepted only when
/// they are optional known prefixes plus a person+suffix pair.
library;

const _personWords = {
  'user',
  'usr',
  'users',
  'usrs',
  'emp',
  'emps',
  'employee',
  'staff',
  'cust',
  'customer',
  'member',
  'patient',
  'citizen',
  'person',
};

const _idSuffixes = {
  'id',
  'ids',
  'uid',
  'no',
  'num',
  'number',
  'nbr',
  'nr',
  'code',
  'name',
  'username',
  'login',
};

const _concatPrefixes = [
  'security',
  'secur',
  'current',
  'login',
  'auth',
  'api',
  'app',
  'sec',
  'x',
];

final _camelSplit = RegExp(r'[A-Z]?[a-z]+|[A-Z]+(?![a-z])|\d+');
final _sepSplit = RegExp(r'[_\-.\s]+');

String _decodeKey(String key) {
  if (!key.contains('%')) return key;
  try {
    return Uri.decodeQueryComponent(key);
  } catch (_) {
    return key;
  }
}

List<String> _keyWords(String decoded) {
  final out = <String>[];
  for (final part in decoded.split(_sepSplit)) {
    if (part.isEmpty) continue;
    final camel = _camelSplit
        .allMatches(part)
        .map((m) => m.group(0)!.toLowerCase())
        .where((w) => w.isNotEmpty)
        .toList();
    if (camel.isNotEmpty) {
      out.addAll(camel);
    } else {
      out.add(part.toLowerCase());
    }
  }
  return out;
}

bool _personSuffix(String compact) {
  for (final person in _personWords) {
    if (!compact.startsWith(person)) continue;
    final rest = compact.substring(person.length);
    if (_idSuffixes.contains(rest)) return true;
  }
  return false;
}

bool _standaloneUsr(String compact) => compact == 'usr' || compact == 'usrs';

bool _reverseIdPerson(String compact) {
  if (!compact.startsWith('id') || compact.length <= 2) return false;
  return _personWords.contains(compact.substring(2));
}

bool _concatPersonal(String compact) {
  bool match(String s) {
    if (s.isEmpty) return false;
    if (_standaloneUsr(s) || _personSuffix(s) || _reverseIdPerson(s)) {
      return true;
    }
    for (final p in _concatPrefixes) {
      if (s.startsWith(p) &&
          s.length > p.length &&
          match(s.substring(p.length))) {
        return true;
      }
    }
    return false;
  }

  return match(compact);
}

/// True when [key] names a person identifier and its value should be hidden.
bool keyIsPersonalId(String key) {
  final decoded = _decodeKey(key).trim();
  if (decoded.isEmpty) return false;
  final words = _keyWords(decoded);
  if (words.any((w) => w == 'usr' || w == 'usrs')) return true;
  for (var i = 0; i < words.length - 1; i++) {
    if (_personWords.contains(words[i]) && _idSuffixes.contains(words[i + 1])) {
      return true;
    }
  }
  if (words.length >= 2 &&
      words.first == 'id' &&
      _personWords.contains(words[1])) {
    return true;
  }
  final compact = decoded.toLowerCase().replaceAll(RegExp(r'[_\-.\s]'), '');
  if (compact.isEmpty) return false;
  if (RegExp(r'^[a-z0-9]+$').hasMatch(compact) &&
      compact == compact.toLowerCase() &&
      decoded == decoded.toLowerCase()) {
    return _concatPersonal(compact);
  }
  return false;
}
