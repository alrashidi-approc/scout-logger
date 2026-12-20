import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:scout_models/scout_models.dart';

List<LearnedFlow> mineFlows(
  List<List<String>> paths, {
  double minSupport = 0.02,
  int maxLength = 6,
}) {
  if (paths.isEmpty) return const [];
  final total = paths.length;
  final counts = <String, int>{};
  final completions = <String, Map<String, int>>{};

  for (final path in paths) {
    final clean = [for (final s in path) if (s.isNotEmpty) s];
    if (clean.isEmpty) continue;
    final seen = <String>{};
    final last = clean.last;
    for (var len = 1; len <= maxLength && len <= clean.length; len++) {
      for (var i = 0; i <= clean.length - len; i++) {
        final slice = clean.sublist(i, i + len);
        final key = slice.join('>');
        if (!seen.add(key)) continue;
        counts[key] = (counts[key] ?? 0) + 1;
        completions.putIfAbsent(key, () => {});
        completions[key]![last] = (completions[key]![last] ?? 0) + 1;
      }
    }
  }

  final out = <LearnedFlow>[];
  for (final e in counts.entries) {
    final support = e.value / total;
    if (support < minSupport) continue;
    final path = e.key.split('>');
    if (path.length < 2) continue;
    final done = completions[e.key] ?? const {};
    final completionTotal = done.values.fold<int>(0, (a, b) => a + b);
    final completionScreens = [
      for (final c in done.entries)
        if (completionTotal > 0 && c.value / completionTotal >= 0.5) c.key,
    ]..sort();
    final id = sha1.convert(utf8.encode(e.key)).toString().substring(0, 16);
    out.add(LearnedFlow(
      flowId: id,
      path: path,
      completionScreens: completionScreens.isEmpty ? [path.last] : completionScreens,
      support: support,
      sessions: e.value,
    ));
  }
  out.sort((a, b) => b.support.compareTo(a.support));
  return out;
}

