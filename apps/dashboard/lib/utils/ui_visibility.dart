/// Labs UI visibility flags — default hidden for the simplified product surface.
library;

import 'package:flutter/foundation.dart';
import 'package:scout_models/scout_models.dart';

/// Stable keys stored under project `settings.uiVisibility`.
abstract final class UiVisibilityKeys {
  static const devicesPage = 'show.devicesPage';
  static const usersPage = 'show.usersPage';
  static const advancedSearch = 'show.advancedSearch';
  static const uiErrors = 'show.uiErrors';
  static const problems = 'show.problems';
  static const reportsPage = 'show.reportsPage';
  static const uptimeHistory = 'show.uptimeHistory';
  static const sdkQualityCard = 'show.sdkQualityCard';

  static const all = [
    devicesPage,
    usersPage,
    advancedSearch,
    uiErrors,
    problems,
    reportsPage,
    uptimeHistory,
    sdkQualityCard,
  ];
}

class UiVisibilityFlag {
  const UiVisibilityFlag({required this.key, required this.label, required this.hint});

  final String key;
  final String label;
  final String hint;
}

const uiVisibilityCatalog = [
  UiVisibilityFlag(key: UiVisibilityKeys.devicesPage, label: 'Show Devices again', hint: 'Activity → Devices tab'),
  UiVisibilityFlag(key: UiVisibilityKeys.usersPage, label: 'Show Users again', hint: 'Activity → Users tab (still respects Identity = Off)'),
  UiVisibilityFlag(key: UiVisibilityKeys.advancedSearch, label: 'Show Advanced search again', hint: 'Activity → Advanced query drawer'),
  UiVisibilityFlag(key: UiVisibilityKeys.uiErrors, label: 'Show UI errors again', hint: 'Events category filter: UI'),
  UiVisibilityFlag(key: UiVisibilityKeys.problems, label: 'Show Problems again', hint: 'Labs detections (shadow — no alerts)'),
  UiVisibilityFlag(key: UiVisibilityKeys.reportsPage, label: 'Show Reports again', hint: 'Insights → Reports tab'),
  UiVisibilityFlag(key: UiVisibilityKeys.uptimeHistory, label: 'Show Uptime history again', hint: 'Uptime → history card'),
  UiVisibilityFlag(key: UiVisibilityKeys.sdkQualityCard, label: 'Show SDK quality card again', hint: 'Home → SDK health card'),
];

/// Defaults: every catalog key is hidden (`false`).
Map<String, bool> defaultUiVisibility() => {for (final k in UiVisibilityKeys.all) k: false};

Map<String, bool> uiVisibilityFromSettings(Map<String, dynamic>? settings) {
  final out = defaultUiVisibility();
  final raw = settings?['uiVisibility'];
  if (raw is! Map) return out;
  for (final e in raw.entries) {
    final key = e.key.toString();
    if (!out.containsKey(key)) continue;
    out[key] = e.value == true;
  }
  return out;
}

Map<String, bool> uiVisibilityToJson(Map<String, bool> flags) => {
      for (final k in UiVisibilityKeys.all) k: flags[k] == true,
    };

/// Per-project flags loaded from settings; notify listeners on change.
class UiVisibilityStore extends ChangeNotifier {
  UiVisibilityStore._();
  static final instance = UiVisibilityStore._();

  String? _projectId;
  Map<String, bool> _flags = defaultUiVisibility();
  bool _wafVisible = WafRejectConfig.defaultVisible;
  bool _apiHitsVisible = ApiHitsConfig.defaultVisible;

  String? get projectId => _projectId;
  Map<String, bool> get flags => Map.unmodifiable(_flags);
  bool get wafVisible => _wafVisible;
  bool get apiHitsVisible => _apiHitsVisible;

  bool isShown(String key) => _flags[key] == true;

  void applySettings(String projectId, Map<String, dynamic> settings) {
    _projectId = projectId;
    if (settings.containsKey('uiVisibility') || _flags.isEmpty) {
      _flags = uiVisibilityFromSettings(settings);
    }
    Map<String, dynamic>? section(String key) =>
        settings[key] is Map ? Map<String, dynamic>.from(settings[key] as Map) : null;
    // Only overwrite when the payload includes these sections (settings save
    // sometimes patches Labs flags alone).
    if (settings.containsKey('waf')) {
      _wafVisible =
          WafRejectConfig.fromJson(section('waf')).visible ?? WafRejectConfig.defaultVisible;
    }
    if (settings.containsKey('apiHits')) {
      _apiHitsVisible =
          ApiHitsConfig.fromJson(section('apiHits')).visible ?? ApiHitsConfig.defaultVisible;
    }
    notifyListeners();
  }

  void setLocal(String key, bool value) {
    if (!_flags.containsKey(key)) return;
    if (_flags[key] == value) return;
    _flags = {..._flags, key: value};
    notifyListeners();
  }

  void replaceAll(Map<String, bool> flags) {
    _flags = {...defaultUiVisibility(), ...flags};
    notifyListeners();
  }

  void clear() {
    _projectId = null;
    _flags = defaultUiVisibility();
    _wafVisible = WafRejectConfig.defaultVisible;
    _apiHitsVisible = ApiHitsConfig.defaultVisible;
    notifyListeners();
  }
}
