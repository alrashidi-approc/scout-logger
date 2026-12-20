import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Per-project environment filter — null means All, persisted, shared across screens.
class EnvironmentState extends ChangeNotifier {
  EnvironmentState._();

  static final instance = EnvironmentState._();

  static const _prefsKey = 'scout_env_by_project';

  /// projectId → selected env (absent / empty = All).
  final Map<String, String> _byProject = {};
  String? _projectId;
  List<String> _options = const [];
  bool _ready = false;

  String? get projectId => _projectId;
  List<String> get options => List.unmodifiable(_options);
  bool get isReady => _ready;

  /// Active selection for the bound project (`null` = All).
  String? get environment {
    final id = _projectId;
    if (id == null) return null;
    final v = _byProject[id];
    if (v == null || v.isEmpty) return null;
    return v;
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    _byProject.clear();
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            final v = e.value?.toString().trim() ?? '';
            if (v.isNotEmpty) _byProject['${e.key}'] = v;
          }
        }
      } catch (_) {}
    }
    _ready = true;
    notifyListeners();
  }

  /// Bind shell to a project (or clear when leaving projects).
  void bindProject(String? projectId) {
    if (_projectId == projectId) return;
    _projectId = projectId;
    _options = const [];
    notifyListeners();
  }

  /// Facet options for the bound project. Drops a saved env that is no longer observed.
  Future<void> setOptions(List<String> options) async {
    final next = [
      for (final o in options)
        if (o.trim().isNotEmpty) o.trim(),
    ];
    final same = next.length == _options.length &&
        next.indexed.every((e) => e.$2 == _options[e.$1]);
    final id = _projectId;
    final current = id == null ? null : _byProject[id];
    // Only drop a saved env when we have a real facet list that excludes it.
    final invalid =
        next.isNotEmpty && current != null && current.isNotEmpty && !next.contains(current);
    if (same && !invalid) return;
    _options = next;
    if (invalid && id != null) {
      _byProject.remove(id);
      await _persist();
    }
    notifyListeners();
  }

  Future<void> setEnvironment(String? next) async {
    final id = _projectId;
    if (id == null) return;
    final normalized = next?.trim();
    final value = (normalized == null || normalized.isEmpty) ? null : normalized;
    final prev = _byProject[id];
    if (value == null) {
      if (prev == null) return;
      _byProject.remove(id);
    } else {
      if (prev == value) return;
      _byProject[id] = value;
    }
    notifyListeners();
    await _persist();
  }

  /// Prefer explicit URL env; otherwise the saved per-project choice.
  String? resolve(String projectId, Map<String, String> query) {
    final fromUrl = query['environment']?.trim();
    if (fromUrl != null && fromUrl.isNotEmpty) return fromUrl;
    final saved = _byProject[projectId];
    if (saved == null || saved.isEmpty) return null;
    return saved;
  }

  /// Drop / set `environment` while keeping unrelated query params.
  static Map<String, String> replaceInQuery(Map<String, String> q, String? env) {
    final next = Map<String, String>.from(q)..remove('environment');
    final v = env?.trim();
    if (v != null && v.isNotEmpty) next['environment'] = v;
    return next;
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(_byProject));
  }
}
