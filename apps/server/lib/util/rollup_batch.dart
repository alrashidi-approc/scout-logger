import 'package:postgres/postgres.dart';

/// Collects per-event rollup upserts into one row per (statement, key) and
/// applies them in sorted order, so concurrent batches lock rows in the same
/// order. Merging per parameter: [sum] adds, [max] keeps the latest DateTime,
/// [first] keeps the first event's value, anything else keeps the last non-null.
class RollupBatch {
  final _rows = <String, (String sql, Map<String, Object?> params)>{};

  void add(
    String sql,
    List<Object?> key,
    Map<String, Object?> params, {
    Set<String> sum = const {},
    Set<String> max = const {},
    Set<String> first = const {},
  }) {
    final id = '$sql\u0000${key.join('\u0000')}';
    final merged = _rows[id]?.$2;
    if (merged == null) {
      _rows[id] = (sql, {...params});
      return;
    }
    params.forEach((name, value) {
      if (sum.contains(name)) {
        merged[name] = (merged[name] as int) + (value as int);
      } else if (max.contains(name)) {
        if ((value as DateTime).isAfter(merged[name] as DateTime)) merged[name] = value;
      } else if (!first.contains(name) && value != null) {
        merged[name] = value;
      }
    });
  }

  Future<void> apply(Session conn) async {
    final groups = <String, List<(String id, Map<String, Object?> params)>>{};
    for (final id in _rows.keys.toList()..sort()) {
      final (sql, params) = _rows[id]!;
      groups.putIfAbsent(sql, () => []).add((id, params));
    }
    final order = groups.keys.toList()
      ..sort((a, b) => groups[a]!.first.$1.compareTo(groups[b]!.first.$1));
    for (final sql in order) {
      final rows = groups[sql]!;
      final many = unnestInsert(sql, [for (final row in rows) row.$2]);
      if (many != null) {
        await conn.execute(Sql.named(many.sql), parameters: many.params);
        continue;
      }
      for (final row in rows) {
        await conn.execute(Sql.named(sql), parameters: row.$2);
      }
    }
  }
}

/// One `INSERT … SELECT FROM unnest(...)` for [rows] that share [sql].
/// Returns null when [rows] is a single statement or [sql] is not a VALUES insert.
({String sql, Map<String, Object?> params})? unnestInsert(
  String sql,
  List<Map<String, Object?>> rows,
) {
  if (rows.length < 2) return null;
  final valuesAt = sql.indexOf('VALUES');
  if (valuesAt < 0) return null;
  final open = sql.indexOf('(', valuesAt);
  if (open < 0) return null;
  var depth = 0;
  var close = -1;
  for (var i = open; i < sql.length; i++) {
    final ch = sql[i];
    if (ch == '(') depth++;
    if (ch == ')') {
      depth--;
      if (depth == 0) {
        close = i;
        break;
      }
    }
  }
  if (close < 0) return null;
  final slots = _splitValues(sql.substring(open + 1, close));
  if (slots.isEmpty) return null;

  final params = <String, Object?>{};
  final selects = <String>[];
  final arrays = <String>[];
  final aliases = <String>[];
  for (var i = 0; i < slots.length; i++) {
    final slot = slots[i];
    final name = 'u$i';
    final alias = 'c$i';
    params[name] = _array([for (final row in rows) row[slot.name]], slot.cast);
    arrays.add('@$name');
    aliases.add(alias);
    selects.add(slot.cast == null ? alias : '$alias::${slot.cast}');
  }
  final rewritten = '${sql.substring(0, valuesAt)}SELECT ${selects.join(', ')} '
      'FROM unnest(${arrays.join(', ')}) AS t(${aliases.join(', ')})'
      '${sql.substring(close + 1)}';
  return (sql: rewritten, params: params);
}

List<({String name, String? cast})> _splitValues(String body) {
  final out = <({String name, String? cast})>[];
  for (final raw in body.split(',')) {
    final part = raw.trim();
    if (part.isEmpty) continue;
    final match = RegExp(r'^@([A-Za-z_][A-Za-z0-9_]*)(?:::(.+))?$').firstMatch(part);
    if (match == null) return const [];
    out.add((name: match.group(1)!, cast: match.group(2)?.trim()));
  }
  return out;
}

TypedValue _array(List<Object?> values, String? cast) {
  if (cast == 'date' || values.any((v) => v is String) || values.every((v) => v == null)) {
    if (cast != 'timestamptz' && !values.any((v) => v is DateTime) && !values.any((v) => v is int)) {
      return TypedValue(Type.textArray, [for (final v in values) v?.toString()]);
    }
  }
  if (values.any((v) => v is DateTime) || cast == 'timestamptz') {
    return TypedValue(Type.timestampTzArray, [for (final v in values) v as DateTime?]);
  }
  if (values.any((v) => v is int)) {
    return TypedValue(Type.integerArray, [for (final v in values) v as int?]);
  }
  return TypedValue(Type.textArray, [for (final v in values) v?.toString()]);
}
