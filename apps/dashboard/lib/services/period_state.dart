import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/date_range.dart';

/// Global dashboard time range — default 24h, persisted, shared across screens.
class PeriodState extends ChangeNotifier {
  PeriodState._();

  static final instance = PeriodState._();

  static const _prefsKey = 'scout_global_period';
  static const defaultPeriod = PeriodFilter.days(1);

  PeriodFilter _period = defaultPeriod;
  bool _ready = false;

  PeriodFilter get period => _period;
  bool get isReady => _ready;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw != null && raw.isNotEmpty) {
      _period = _decode(raw) ?? defaultPeriod;
    }
    _ready = true;
    notifyListeners();
  }

  Future<void> setPeriod(PeriodFilter next) async {
    if (next == _period) return;
    _period = next;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, _encode(next));
  }

  /// Prefer explicit URL period; otherwise the saved global range.
  PeriodFilter resolve(Map<String, String> query) {
    return PeriodFilter.parseOptional(query) ?? _period;
  }

  static String _encode(PeriodFilter p) {
    final q = p.toQuery();
    return q.entries.map((e) => '${e.key}=${e.value}').join('&');
  }

  static PeriodFilter? _decode(String raw) {
    final q = <String, String>{};
    for (final part in raw.split('&')) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      q[part.substring(0, i)] = part.substring(i + 1);
    }
    return PeriodFilter.parseOptional(q);
  }
}
