import 'dart:convert';

import 'pattern.dart';
import 'screen_key.dart';
import 'semantic_role.dart';

const _bannedKeys = {
  'message',
  'session_id',
  'sessionId',
  'user_id',
  'install_id',
  'email',
  'ip',
};

final _httpPath = RegExp(r'^(GET|POST|PUT|PATCH|DELETE|HEAD)\s+/');

String? validateSharedShape(Map<String, dynamic> shape) {
  if (shape['origin'] != null && shape['origin'] != 'shared') {
    return 'origin must be shared';
  }
  final walkErr = _walkReject(shape);
  if (walkErr != null) return walkErr;
  return validatePattern({
    ...shape,
    'origin': 'shared',
    'status': 'shadow',
  });
}

Map<String, dynamic>? generalizePattern({
  required Map<String, dynamic> definition,
  required Map<String, String> confirmedRoles,
}) {
  final shape = jsonDecode(jsonEncode(definition)) as Map<String, dynamic>;
  if (!_replaceLiterals(shape, confirmedRoles)) return null;
  _dropPrivate(shape);
  final minSample = shape['minSample'];
  if (minSample is Map) {
    minSample.remove('sessions');
    minSample.remove('exposure');
    minSample.remove('denominator');
  }
  final coldStart = shape['coldStart'];
  if (coldStart is Map) {
    coldStart.remove('minSessions');
    coldStart.remove('minDenominator');
  }
  final originalId = shape['id']?.toString() ?? 'pattern';
  shape['id'] = originalId.startsWith('shared_') ? originalId : 'shared_$originalId';
  shape['origin'] = 'shared';
  shape['status'] = 'shadow';
  shape.remove('title');
  shape.remove('hint');
  shape.remove('action');
  final templates = sharedTemplates(shape);
  for (final key in templates.keys) {
    final current = shape[key]?.toString();
    if (current == null || current.isEmpty) shape[key] = templates[key];
  }
  if (validateSharedShape(shape) != null) return null;
  return shape;
}

Map<String, String> sharedTemplates(Map<String, dynamic> shape) {
  final role = _firstRole(shape);
  final kind = shape['kind']?.toString() ?? 'pattern';
  final label = role ?? kind;
  return {
    'title_en': role == null ? 'Shared $kind pattern' : 'Shared $role pattern',
    'title_ar': role == null ? 'نمط مشترك $kind' : 'نمط مشترك لدور $role',
    'hint_en': 'This shared shape matched on $label. Review the related screens and endpoints.',
    'hint_ar': 'طابق هذا النمط المشترك على $label. راجع الشاشات ونقاط النهاية المرتبطة.',
    'action_en': 'Confirm roles for $label, then inspect the failing flow.',
    'action_ar': 'أكد أدوار $label ثم افحص المسار الذي فشل.',
  };
}

String? _walkReject(dynamic node) {
  if (node is Map) {
    for (final entry in node.entries) {
      final key = entry.key.toString();
      if (_bannedKeys.contains(key)) return 'banned key $key';
      final err = _walkReject(entry.value);
      if (err != null) return err;
    }
    return null;
  }
  if (node is List) {
    for (final item in node) {
      final err = _walkReject(item);
      if (err != null) return err;
    }
    return null;
  }
  if (node is String && _originLooking(node)) return 'origin path $node';
  return null;
}

bool _originLooking(String s) {
  if (s.startsWith(r'$role.') || s == r'$screen.critical' || s.startsWith(r'$settings.')) {
    return false;
  }
  if (s.startsWith('/') && (s.length == 1 || s[1] != r'$')) return true;
  return _httpPath.hasMatch(s);
}

bool _replaceLiterals(Map<String, dynamic> shape, Map<String, String> confirmedRoles) {
  final match = shape['match'];
  if (match is Map && match['steps'] is List) {
    for (final step in match['steps'] as List) {
      if (step is Map && !_replaceWhere(step['where'], confirmedRoles)) return false;
    }
  }
  final exclude = shape['exclude'];
  if (exclude is Map && exclude.containsKey('where')) {
    if (!_replaceWhere(exclude['where'], confirmedRoles)) return false;
  }
  return true;
}

bool _replaceWhere(dynamic where, Map<String, String> confirmedRoles) {
  if (where is! Map) return true;
  for (final key in ['any', 'all']) {
    final nested = where[key];
    if (nested is List) {
      for (final item in nested) {
        if (!_replaceWhere(item, confirmedRoles)) return false;
      }
    }
  }
  for (final field in ['screen', 'network.route', 'route']) {
    final value = where[field];
    if (value is! String || value.startsWith(r'$')) continue;
    final lookup = field == 'screen'
        ? 'screen:${normalizeScreenKey(value)}'
        : 'endpoint:$value';
    final role = confirmedRoles[lookup];
    if (role == null) return false;
    where[field] = '\$role.$role';
  }
  return true;
}

void _dropPrivate(dynamic node) {
  if (node is Map) {
    node.remove('regex');
    node.remove('fixtures');
    node.remove('message');
    for (final value in node.values) {
      _dropPrivate(value);
    }
  } else if (node is List) {
    for (final item in node) {
      _dropPrivate(item);
    }
  }
}

String? _firstRole(dynamic node) {
  if (node is String) return roleToken(node);
  if (node is Map) {
    for (final value in node.values) {
      final found = _firstRole(value);
      if (found != null) return found;
    }
  } else if (node is List) {
    for (final item in node) {
      final found = _firstRole(item);
      if (found != null) return found;
    }
  }
  return null;
}
