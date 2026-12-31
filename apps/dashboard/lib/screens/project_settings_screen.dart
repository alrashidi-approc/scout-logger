import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:scout_models/scout_models.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/auth_service.dart';
import '../services/project_access_service.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../theme/scout_tokens.dart';
import '../utils/date_range.dart';
import '../utils/issue_rules.dart';
import '../utils/project_roles.dart';
import '../utils/responsive.dart';
import '../utils/identity_mode_cache.dart';
import '../utils/screen_load.dart';
import '../utils/ui_visibility.dart';
import '../widgets/page_header.dart';
import '../widgets/panel.dart';
import '../widgets/privacy_defaults_banner.dart';
import '../widgets/sdk_health_card.dart';
import 'critical_screens_panel.dart';
import 'roles_panel.dart';
import '../widgets/ui/scout_toggle.dart';

class ProjectSettingsScreen extends StatefulWidget {
  const ProjectSettingsScreen({
    super.key,
    required this.projectId,
    this.initialTab,
    this.expectedMethod,
    this.expectedPath,
    this.expectedStatus,
    this.expectedTimeout = false,
  });

  final String projectId;
  /// Optional tab id from `?tab=` (general|capture|rules|notifications|team|data).
  final String? initialTab;
  final String? expectedMethod;
  final String? expectedPath;
  final String? expectedStatus;
  final bool expectedTimeout;

  @override
  State<ProjectSettingsScreen> createState() => _ProjectSettingsScreenState();
}

class _ProjectSettingsCache {
  const _ProjectSettingsCache({
    required this.role,
    required this.members,
    required this.sdkHealth,
    required this.configVersion,
    required this.levels,
    required this.flutterHooks,
    required this.trackNavigation,
    required this.networkBodies,
    required this.captureFailedBodies,
    required this.captureSuccessBodies,
    required this.slowThresholdMs,
    required this.ignoreCodes,
    required this.networkLogScope,
    required this.identityMode,
    required this.requireEncrypted,
    required this.lastPlaintextIngestAt,
    required this.lastEncryptedIngestAt,
    required this.faultEdits,
    required this.expectedResponses,
    required this.retentionEnabled,
    required this.routineDays,
    required this.errorDays,
    required this.wafVisible,
    required this.wafStatusCodes,
    required this.wafContentTypes,
    required this.wafEnvironments,
    required this.wafAppVersions,
    required this.apiHitsVisible,
    required this.facetEnvironments,
    required this.facetAppVersions,
    required this.issueRules,
  });

  final String? role;
  final List<Map<String, dynamic>> members;
  final Map<String, dynamic> sdkHealth;
  final int configVersion;
  final Set<String> levels;
  final bool flutterHooks;
  final bool trackNavigation;
  final bool networkBodies;
  final bool captureFailedBodies;
  final bool captureSuccessBodies;
  final int slowThresholdMs;
  final Set<int> ignoreCodes;
  final String networkLogScope;
  final String identityMode;
  final bool requireEncrypted;
  final String? lastPlaintextIngestAt;
  final String? lastEncryptedIngestAt;
  final Map<int, String> faultEdits;
  final List<ExpectedNetworkResponse> expectedResponses;
  final bool retentionEnabled;
  final int routineDays;
  final int errorDays;
  final bool wafVisible;
  final Set<int> wafStatusCodes;
  final Set<String> wafContentTypes;
  final Set<String> wafEnvironments;
  final Set<String> wafAppVersions;
  final bool apiHitsVisible;
  final List<String> facetEnvironments;
  final List<String> facetAppVersions;
  final IssueRules issueRules;
}

class _ProjectSettingsScreenState extends State<ProjectSettingsScreen> {
  static const _tabLabels = [
    'General',
    'Capture & privacy',
    'Issue rules',
    'Notifications',
    'Alerts',
    'Team',
    'Data & retention',
    'Labs',
  ];
  late int _settingsTab = _tabIndexFor(widget.initialTab);
  bool _dirty = false;
  final Set<int> _dirtyTabs = {};
  String? _projectName;
  final _api = ScoutApi();
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  bool _saving = false;
  bool _deleting = false;
  bool _purging = false;
  Object? _error;
  String? _role;
  int _configVersion = 1;
  Set<String> _levels = ProjectSdkConfig.defaultEnabledLevels.toSet();
  bool _flutterHooks = true;
  bool _trackNavigation = true;
  bool _networkBodies = true;
  bool _captureFailedBodies = true;
  bool _captureSuccessBodies = false;
  int _slowThresholdMs = 3000;
  final _ignoreCodesCtrl = TextEditingController();
  final _memberEmailCtrl = TextEditingController();
  final _memberPasswordCtrl = TextEditingController();
  final _wafCodesCtrl = TextEditingController();
  final _wafTypesCtrl = TextEditingController();
  Set<int> _ignoreCodes = {};
  String _networkLogScope = ProjectSdkConfig.defaultNetworkLogScope;
  String _identityMode = 'hashed';
  bool _requireEncrypted = false;
  String? _lastPlaintextIngestAt;
  String? _lastEncryptedIngestAt;
  Map<int, String> _faultEdits = {};
  List<ExpectedNetworkResponse> _expectedResponses = [];
  final _newFaultCodeCtrl = TextEditingController();
  final _expectedMethodCtrl = TextEditingController(text: 'POST');
  final _expectedPathCtrl = TextEditingController();
  final _expectedCodesCtrl = TextEditingController(text: '404');
  final _expectedNoteCtrl = TextEditingController();
  bool _expectedTransport = false;
  bool _expectedTimeout = false;
  bool _expectedAny = false;
  bool _retentionEnabled = true;
  int _routineDays = 30;
  int _errorDays = 90;
  final _routineDaysCtrl = TextEditingController(text: '30');
  final _errorDaysCtrl = TextEditingController(text: '90');
  List<Map<String, dynamic>> _members = [];
  String _newMemberRole = assignableProjectRoles.first;
  bool _addingMember = false;
  Map<String, dynamic> _sdkHealth = {};
  bool _wafVisible = true;
  Set<int> _wafStatusCodes = WafRejectConfig.defaultStatusCodes.toSet();
  Set<String> _wafContentTypes = WafRejectConfig.defaultContentTypes.toSet();
  Set<String> _wafEnvironments = {};
  Set<String> _wafAppVersions = {};
  bool _apiHitsVisible = ApiHitsConfig.defaultVisible;
  Map<String, bool> _uiVisibility = defaultUiVisibility();
  List<String> _facetEnvironments = [];
  List<String> _facetAppVersions = [];
  final _quietDaysCtrl = TextEditingController(text: '0');
  final _ignoreRegexesCtrl = TextEditingController();
  final _ignorePrefixesCtrl = TextEditingController();
  final _ownerPrefixCtrl = TextEditingController();
  final _ownerAssigneeCtrl = TextEditingController();
  List<OwnerRule> _ownerRules = [];
  IssueRules _issueRules = const IssueRules();
  String _alertMode = 'preview';
  Set<String> _alertChannels = {};
  List<String> _configuredAlertChannels = [];
  int? _quietStart;
  int? _quietEnd;
  String _quietTz = 'Asia/Kuwait';
  int _digestHourLocal = 8;
  int _alertMaxPerHour = 0;
  Map<String, String> _patternOverrides = {};
  List<Map<String, dynamic>> _alertPatterns = [];
  final _quietStartCtrl = TextEditingController();
  final _quietEndCtrl = TextEditingController();
  final _digestHourCtrl = TextEditingController(text: '8');
  final _alertMaxCtrl = TextEditingController(text: '0');

  String get _cacheKey =>
      screenCacheKey('project-settings', projectId: widget.projectId);

  static int _tabIndexFor(String? raw) => switch (raw) {
        'capture' || 'privacy' => 1,
        'rules' || 'issue-rules' => 2,
        'notifications' => 3,
        'alerts' => 4,
        'team' => 5,
        'data' || 'retention' => 6,
        'labs' => 7,
        _ => 0,
      };

  @override
  void dispose() {
    _ignoreCodesCtrl.dispose();
    _newFaultCodeCtrl.dispose();
    _expectedMethodCtrl.dispose();
    _expectedPathCtrl.dispose();
    _expectedCodesCtrl.dispose();
    _expectedNoteCtrl.dispose();
    _routineDaysCtrl.dispose();
    _errorDaysCtrl.dispose();
    _memberEmailCtrl.dispose();
    _memberPasswordCtrl.dispose();
    _wafCodesCtrl.dispose();
    _wafTypesCtrl.dispose();
    _quietDaysCtrl.dispose();
    _ignoreRegexesCtrl.dispose();
    _ignorePrefixesCtrl.dispose();
    _ownerPrefixCtrl.dispose();
    _ownerAssigneeCtrl.dispose();
    _quietStartCtrl.dispose();
    _quietEndCtrl.dispose();
    _digestHourCtrl.dispose();
    _alertMaxCtrl.dispose();
    super.dispose();
  }

  void _setIssueRules(IssueRules rules) {
    _issueRules = rules;
    _quietDaysCtrl.text = '${rules.autoResolveQuietDays}';
    _ignoreRegexesCtrl.text = rules.ignoreMessageRegexes.join('\n');
    _ignorePrefixesCtrl.text = rules.ignoreCulpritPrefixes.join('\n');
    _ownerRules = [...rules.ownerRules];
  }

  void _addOwnerRule() {
    final prefix = _ownerPrefixCtrl.text.trim();
    final assignee = _ownerAssigneeCtrl.text.trim();
    if (prefix.isEmpty || assignee.isEmpty) return;
    setState(() {
      _ownerRules = [..._ownerRules, (prefix: prefix, assignee: assignee)];
      _ownerPrefixCtrl.clear();
      _ownerAssigneeCtrl.clear();
    });
  }

  @override
  void initState() {
    super.initState();
    final path = widget.expectedPath?.trim() ?? '';
    if (path.isNotEmpty) {
      _expectedPathCtrl.text = path;
      if (widget.expectedMethod != null && widget.expectedMethod!.trim().isNotEmpty) {
        _expectedMethodCtrl.text = widget.expectedMethod!.trim().toUpperCase();
      }
      if (widget.expectedStatus != null && widget.expectedStatus!.trim().isNotEmpty) {
        _expectedCodesCtrl.text = widget.expectedStatus!.trim();
      }
      _expectedTimeout = widget.expectedTimeout;
    }
    if (!_restore()) {
      _load();
    } else {
      unawaited(_loadAlerts());
    }
  }

  Future<void> _loadAlerts() async {
    try {
      final alertBody = await _api.fetchAlertSettings(widget.projectId);
      if (!mounted) return;
      setState(() => _applyAlertSettings(alertBody));
    } catch (_) {}
  }

  void _applyAlertSettings(Map<String, dynamic> alertBody) {
    final alertSettings = alertBody['settings'] is Map
        ? Map<String, dynamic>.from(alertBody['settings'] as Map)
        : <String, dynamic>{};
    final quiet = alertSettings['quietHours'] is Map
        ? Map<String, dynamic>.from(alertSettings['quietHours'] as Map)
        : <String, dynamic>{};
    _alertMode = '${alertSettings['mode'] ?? 'preview'}';
    _alertChannels = {
      for (final c in (alertSettings['channels'] as List? ?? const [])) '$c',
    };
    _configuredAlertChannels = [
      for (final c in (alertBody['configuredChannels'] as List? ?? const [])) '$c',
    ];
    _quietStart = int.tryParse('${quiet['start'] ?? ''}');
    _quietEnd = int.tryParse('${quiet['end'] ?? ''}');
    _quietTz = '${quiet['tz'] ?? 'Asia/Kuwait'}';
    _digestHourLocal = int.tryParse('${alertSettings['digestHourLocal'] ?? ''}') ?? 8;
    _alertMaxPerHour = int.tryParse('${alertSettings['maxPerHour'] ?? ''}') ?? 0;
    _quietStartCtrl.text = _quietStart?.toString() ?? '';
    _quietEndCtrl.text = _quietEnd?.toString() ?? '';
    _digestHourCtrl.text = '$_digestHourLocal';
    _alertMaxCtrl.text = '$_alertMaxPerHour';
    _alertPatterns = [
      for (final p in (alertBody['patterns'] as List? ?? const []))
        if (p is Map) Map<String, dynamic>.from(p),
    ];
    _patternOverrides = {
      for (final p in _alertPatterns) '${p['id']}': '${p['override'] ?? 'auto'}',
    };
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<_ProjectSettingsCache>(_cacheKey);
    if (cached == null) return false;
    _role = cached.role;
    _members = cached.members;
    _sdkHealth = cached.sdkHealth;
    _configVersion = cached.configVersion;
    _levels = cached.levels;
    _flutterHooks = cached.flutterHooks;
    _trackNavigation = cached.trackNavigation;
    _networkBodies = cached.networkBodies;
    _captureFailedBodies = cached.captureFailedBodies;
    _captureSuccessBodies = cached.captureSuccessBodies;
    _slowThresholdMs = cached.slowThresholdMs;
    _ignoreCodes = cached.ignoreCodes;
    _ignoreCodesCtrl.text = _ignoreCodes.join(', ');
    _networkLogScope = cached.networkLogScope;
    _identityMode = cached.identityMode;
    _requireEncrypted = cached.requireEncrypted;
    _lastPlaintextIngestAt = cached.lastPlaintextIngestAt;
    _lastEncryptedIngestAt = cached.lastEncryptedIngestAt;
    _faultEdits = cached.faultEdits;
    _expectedResponses = List<ExpectedNetworkResponse>.from(cached.expectedResponses);
    _retentionEnabled = cached.retentionEnabled;
    _routineDays = cached.routineDays;
    _errorDays = cached.errorDays;
    _routineDaysCtrl.text = '$_routineDays';
    _errorDaysCtrl.text = _errorDays == 0 ? '0' : '$_errorDays';
    _wafVisible = cached.wafVisible;
    _wafStatusCodes = cached.wafStatusCodes;
    _wafCodesCtrl.text = _wafStatusCodes.join(', ');
    _wafContentTypes = cached.wafContentTypes;
    _wafTypesCtrl.text = _wafContentTypes.join(', ');
    _wafEnvironments = cached.wafEnvironments;
    _wafAppVersions = cached.wafAppVersions;
    _apiHitsVisible = cached.apiHitsVisible;
    _facetEnvironments = cached.facetEnvironments;
    _facetAppVersions = cached.facetAppVersions;
    _setIssueRules(cached.issueRules);
    _hasData = true;
    _loading = false;
    _refreshing = false;
          _dirty = false;
          _dirtyTabs.clear();
    _error = null;
    return true;
  }

  void _writeCache() {
    ScreenCache.instance.write(
      _cacheKey,
      _ProjectSettingsCache(
        role: _role,
        members: _members,
        sdkHealth: _sdkHealth,
        configVersion: _configVersion,
        levels: _levels,
        flutterHooks: _flutterHooks,
        trackNavigation: _trackNavigation,
        networkBodies: _networkBodies,
        captureFailedBodies: _captureFailedBodies,
        captureSuccessBodies: _captureSuccessBodies,
        slowThresholdMs: _slowThresholdMs,
        ignoreCodes: _ignoreCodes,
        networkLogScope: _networkLogScope,
        identityMode: _identityMode,
        requireEncrypted: _requireEncrypted,
        lastPlaintextIngestAt: _lastPlaintextIngestAt,
        lastEncryptedIngestAt: _lastEncryptedIngestAt,
        faultEdits: _faultEdits,
        expectedResponses: List<ExpectedNetworkResponse>.from(_expectedResponses),
        retentionEnabled: _retentionEnabled,
        routineDays: _routineDays,
        errorDays: _errorDays,
        wafVisible: _wafVisible,
        wafStatusCodes: _wafStatusCodes,
        wafContentTypes: _wafContentTypes,
        wafEnvironments: _wafEnvironments,
        wafAppVersions: _wafAppVersions,
        apiHitsVisible: _apiHitsVisible,
        facetEnvironments: _facetEnvironments,
        facetAppVersions: _facetAppVersions,
        issueRules: _issueRules,
      ),
    );
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      beginScreenLoad(
        hasData: _hasData,
        apply: ({required loading, required refreshing, error}) {
          _loading = loading;
          _refreshing = refreshing;
          _error = error;
        },
      );
    });
    try {
      await ProjectAccessService.instance.ensureAccess(widget.projectId);
      // Don't block on facets or the full projects catalog — both used to dominate TTFB.
      final results = await Future.wait([
        _api.fetchProjectSettings(widget.projectId),
        _api.fetchSdkHealth(widget.projectId),
        _api.fetchAlertSettings(widget.projectId),
      ]);
      final settings = results[0];
      final health = results[1];
      final alertBody = results[2];
      final projectName = settings['projectName'] as String?;
      String? role = AuthService.instance.isAdmin
          ? 'owner'
          : ProjectAccessService.instance.role(widget.projectId);
      if (role == 'admin') role = 'owner';
      final remote = ProjectRemoteConfig(
        configVersion: settings['configVersion'] as int? ?? 1,
        updatedAt: settings['updatedAt'] as String? ?? '',
        sdk: ProjectSdkConfig.fromJson(settings['sdk'] is Map
            ? Map<String, dynamic>.from(settings['sdk'] as Map)
            : null),
      );
      final sdk = remote.sdk.resolved();
      final retention = ProjectRetentionConfig.fromJson(
        settings['retention'] is Map
            ? Map<String, dynamic>.from(settings['retention'] as Map)
            : null,
      );
      final waf = WafRejectConfig.fromJson(
        settings['waf'] is Map
            ? Map<String, dynamic>.from(settings['waf'] as Map)
            : null,
      ).resolved();
      List<Map<String, dynamic>> members = [];
      final canManage = role == 'owner' || AuthService.instance.isAdmin;
      if (canManage) {
        members = await _api.fetchProjectMembers(widget.projectId);
      }
      if (mounted) {
        setState(() {
          _role = role;
          _members = members;
          _projectName = projectName;
          _configVersion = remote.configVersion;
          _levels = sdk.enabledLevels!.toSet();
          _flutterHooks = sdk.enableFlutterHooks!;
          _trackNavigation = sdk.trackNavigation!;
          _networkBodies = sdk.networkCaptureBodies!;
          _captureFailedBodies = sdk.captureFailedBodies ?? true;
          _captureSuccessBodies = sdk.captureSuccessBodies ?? false;
          _slowThresholdMs = sdk.networkSlowThresholdMs!;
          _ignoreCodes = sdk.networkIgnoreStatusCodes!.toSet();
          _ignoreCodesCtrl.text = _ignoreCodes.join(', ');
          _networkLogScope = sdk.networkLogScope!;
          final mode = settings['identityMode']?.toString();
          _identityMode = mode == 'off' || mode == 'full' || mode == 'hashed' ? mode! : 'hashed';
          final ingest = settings['ingest'];
          _requireEncrypted = ingest is Map && ingest['requireEncrypted'] == true;
          _lastPlaintextIngestAt = ingest is Map ? ingest['lastPlaintextIngestAt']?.toString() : null;
          _lastEncryptedIngestAt = ingest is Map ? ingest['lastEncryptedIngestAt']?.toString() : null;
          _faultEdits = _buildFaultEdits(sdk.networkFaultByStatusCode ?? const {});
          _expectedResponses = List<ExpectedNetworkResponse>.from(sdk.expectedNetworkRules);
          _retentionEnabled = retention.enabled;
          _routineDays = retention.routineDays;
          _errorDays = retention.errorDays;
          _routineDaysCtrl.text = '${retention.routineDays}';
          _errorDaysCtrl.text =
              retention.errorDays == 0 ? '0' : '${retention.errorDays}';
          _wafVisible = waf.visible!;
          _wafStatusCodes = waf.statusCodes!.toSet();
          _wafCodesCtrl.text = _wafStatusCodes.join(', ');
          _wafContentTypes = waf.contentTypes!.toSet();
          _wafTypesCtrl.text = _wafContentTypes.join(', ');
          _wafEnvironments = waf.environments!.toSet();
          _wafAppVersions = waf.appVersions!.toSet();
          _apiHitsVisible = ApiHitsConfig.fromJson(
                settings['apiHits'] is Map ? Map<String, dynamic>.from(settings['apiHits'] as Map) : null,
              ).visible ??
              ApiHitsConfig.defaultVisible;
          _uiVisibility = uiVisibilityFromSettings(settings);
          _sdkHealth = health;
          _setIssueRules(IssueRules.fromJson(settings['issueRules']));
          _applyAlertSettings(alertBody);
          _hasData = true;
          _loading = false;
          _refreshing = false;
          _dirty = false;
          _dirtyTabs.clear();
        });
        UiVisibilityStore.instance.applySettings(widget.projectId, {
          'uiVisibility': uiVisibilityToJson(_uiVisibility),
          'waf': {'visible': _wafVisible},
          'apiHits': {'visible': _apiHitsVisible},
        });
        _writeCache();
      }
      unawaited(_enrichFacets());
    } catch (e) {
      DashboardLogService.record(
          projectId: widget.projectId, message: formatLoadError(e));
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;

          _refreshing = false;
        });
      }
    }
  }

  Future<void> _enrichFacets() async {
    try {
      final facets = await _api.fetchFilterFacets(
        widget.projectId,
        period: const PeriodFilter.days(90),
      );
      if (!mounted) return;
      setState(() {
        _facetEnvironments = (facets['environments'] as List?)?.map((e) => e.toString()).toList() ?? [];
        _facetAppVersions = (facets['appVersions'] as List?)?.map((e) => e.toString()).toList() ?? [];
      });
      _writeCache();
    } catch (_) {
      // Facets only enrich WAF env/version chips.
    }
  }

  Future<bool> _save() async {
    final parsed = IssueRules.parseForm(
      quietDays: _quietDaysCtrl.text,
      regexes: _ignoreRegexesCtrl.text,
      prefixes: _ignorePrefixesCtrl.text,
      owners: _ownerRules,
    );
    final issueRules = parsed.rules;
    if (issueRules == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Issue rules: ${parsed.error}')));
      return false;
    }
    setState(() => _saving = true);
    try {
      final settings = await _api.updateProjectSettings(widget.projectId, {
        'issueRules': issueRules.toJson(),
        'identityMode': _identityMode,
        'ingest': {'requireEncrypted': _requireEncrypted},
        'sdk': {
          'enabledLevels': normalizeEnabledLevels(_levels.toList()),
          'enableFlutterHooks': _flutterHooks,
          'trackNavigation': _trackNavigation,
          'networkCaptureBodies': _networkBodies,
          'captureFailedBodies': _captureFailedBodies,
          'captureSuccessBodies': _captureSuccessBodies,
          'maxFailedBodyBytes': 2048,
          'networkSlowThresholdMs': _slowThresholdMs,
          'networkIgnoreStatusCodes':
              normalizeStatusCodes(_ignoreCodes.toList()),
          'networkLogScope': normalizeNetworkLogScope(_networkLogScope),
          'networkFaultByStatusCode': _faultOverridesToSave(),
          'expectedNetworkResponses': _expectedResponses.map((e) => e.toJson()).toList(),
        },
        'retention': {
          'enabled': _retentionEnabled,
          'routineDays': clampRetentionDays(
              int.tryParse(_routineDaysCtrl.text.trim()),
              defaultValue: _routineDays,
              max: ProjectRetentionConfig.maxRoutineDays),
          'errorDays': clampErrorDays(int.tryParse(_errorDaysCtrl.text.trim())),
        },
        'waf': {
          'visible': _wafVisible,
          'statusCodes': normalizeStatusCodes(_wafStatusCodes.toList()),
          'contentTypes': normalizeContentTypes(_wafContentTypes.toList()),
          'environments': normalizeStringList(_wafEnvironments.toList()),
          'appVersions': normalizeStringList(_wafAppVersions.toList()),
        },
        'apiHits': {'visible': _apiHitsVisible},
        'uiVisibility': uiVisibilityToJson(_uiVisibility),
      });
      if (mounted) {
        setState(() {
          _configVersion =
              settings['configVersion'] as int? ?? _configVersion + 1;
          _setIssueRules(IssueRules.fromJson(settings['issueRules']));
          if (settings['uiVisibility'] is Map) {
            _uiVisibility = uiVisibilityFromSettings(settings);
          }
          _saving = false;
          _dirtyTabs.clear();
          _dirty = false;
        });
        UiVisibilityStore.instance.applySettings(widget.projectId, {
          'uiVisibility': uiVisibilityToJson(_uiVisibility),
          'waf': {'visible': _wafVisible},
          'apiHits': {'visible': _apiHitsVisible},
        });
        _writeCache();
        invalidateIdentityMode(widget.projectId);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Settings saved — expected network rules reapplied to recent events; apps pick SDK config up on next launch')),
        );
        return true;
      }
      return false;
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
      return false;
    }
  }

  bool get _canDelete => _role == 'owner' || AuthService.instance.isAdmin;

  bool get _canManageMembers =>
      _role == 'owner' || AuthService.instance.isAdmin;

  Map<int, String> _buildFaultEdits(Map<int, String> stored) {
    final codes = {...kPresetNetworkFaultCodes, ...stored.keys};
    return {
      for (final code in codes)
        code: stored[code] ?? defaultNetworkFaultClassName(code),
    };
  }

  /// JSON object keys must be strings — int keys blow up jsonEncode.
  Map<String, String> _faultOverridesToSave() {
    final out = <String, String>{};
    for (final e in _faultEdits.entries) {
      if (e.value != defaultNetworkFaultClassName(e.key)) out['${e.key}'] = e.value;
    }
    return out;
  }

  String _faultClassLabel(String cls) => switch (cls) {
        'critical' => 'Critical',
        'user' => 'User / client',
        'auth' => 'Auth',
        'success' => 'Success (ignore)',
        _ => cls,
      };

  void _addFaultCode() {
    final code = int.tryParse(_newFaultCodeCtrl.text.trim());
    if (code == null || code < 100 || code > 599) return;
    setState(() {
      _faultEdits[code] = defaultNetworkFaultClassName(code);
      _newFaultCodeCtrl.clear();
    });
  }

  void _addExpectedResponse() {
    final path = _expectedPathCtrl.text.trim();
    if (path.isEmpty) return;
    final method = _expectedMethodCtrl.text.trim().isEmpty ? '*' : _expectedMethodCtrl.text.trim().toUpperCase();
    final codes = <int>[];
    for (final part in _expectedCodesCtrl.text.split(RegExp(r'[,\s]+'))) {
      final n = int.tryParse(part.trim());
      if (n != null && n >= 100 && n <= 599) codes.add(n);
    }
    final outcomes = <String>[
      for (final c in codes) '$c',
      if (_expectedTransport) 'transport',
      if (_expectedTimeout) 'timeout',
      if (_expectedAny) 'any',
    ];
    final label = _expectedNoteCtrl.text.trim();
    final rule = ExpectedNetworkResponse(
      method: method,
      path: path,
      statusCodes: codes,
      outcomes: outcomes,
      note: label,
      label: label,
    );
    if (!rule.isValid) return;
    setState(() {
      _expectedResponses = upsertExpectedNetworkResponse(_expectedResponses, rule);
      _expectedPathCtrl.clear();
      _expectedNoteCtrl.clear();
      _expectedCodesCtrl.text = '404';
      _expectedMethodCtrl.text = 'POST';
      _expectedTransport = false;
      _expectedTimeout = false;
      _expectedAny = false;
    });
  }

  Future<void> _addMember() async {
    final email = _memberEmailCtrl.text.trim();
    final password = _memberPasswordCtrl.text;
    if (email.isEmpty) return;
    setState(() => _addingMember = true);
    try {
      final member = await _api.addProjectMember(
        widget.projectId,
        email: email,
        password: password,
        role: _newMemberRole,
      );
      if (mounted) {
        setState(() {
          _members = [..._members, member];
          _memberEmailCtrl.clear();
          _memberPasswordCtrl.clear();
          _addingMember = false;
        });
        _writeCache();
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Added ${member['email']}')));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _addingMember = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
    }
  }

  Future<void> _updateMemberRole(String userId, String role) async {
    try {
      final member =
          await _api.updateProjectMemberRole(widget.projectId, userId, role);
      if (!mounted) return;
      setState(() {
        final i = _members.indexWhere((m) => m['userId'] == userId);
        if (i >= 0) _members[i] = member;
      });
      _writeCache();
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  Future<void> _removeMember(Map<String, dynamic> member) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove team member?'),
        content: Text('${member['email']} will lose access to this project.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _api.removeProjectMember(
          widget.projectId, member['userId'] as String);
      if (mounted) {
        setState(
            () => _members.removeWhere((m) => m['userId'] == member['userId']));
        _writeCache();
      }
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  Future<void> _confirmPurgeData() async {
    final now = DateTime.now();
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: now,
      initialDateRange:
          DateTimeRange(start: now.subtract(const Duration(days: 6)), end: now),
      helpText: 'Delete data in range (UTC)',
    );
    if (range == null || !mounted) return;
    final from = DateTime(range.start.year, range.start.month, range.start.day);
    final to = DateTime(range.end.year, range.end.month, range.end.day);
    final err = PeriodFilter.rangeError(from, to);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }
    final period = PeriodFilter.range(from, to);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete data in range?'),
        content: Text(
          'Permanently deletes all events, sessions, issues, and stats for ${period.label()} (UTC). '
          'Data outside this range is kept. This cannot be undone.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.error),
            child: const Text('Delete data'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _purging = true);
    try {
      final res = await _api.purgeProjectData(widget.projectId, period: period);
      final deleted = res['deleted'] is Map
          ? Map<String, dynamic>.from(res['deleted'] as Map)
          : <String, dynamic>{};
      final events = deleted['deletedEvents'] ?? 0;
      if (mounted) {
        setState(() => _purging = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(
                  'Deleted $events events and related data for ${period.label()}')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _purging = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
    }
  }

  Future<void> _confirmDelete() async {
    final name = _projectName?.trim();
    if (name == null || name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Project name unavailable — reload settings and try again')),
      );
      return;
    }
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete project?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'This permanently deletes the project, all events, issues, and sessions. '
              'Type "$name" to confirm. This cannot be undone.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Project name',
                hintText: name,
              ),
              onSubmitted: (v) {
                if (v.trim() == name) Navigator.pop(ctx, true);
              },
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.error),
            onPressed: () {
              if (ctrl.text.trim() == name) Navigator.pop(ctx, true);
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (ok != true || !mounted) return;
    setState(() => _deleting = true);
    try {
      await _api.deleteProject(widget.projectId);
      if (mounted) context.go('/projects');
    } catch (e) {
      if (mounted) {
        setState(() => _deleting = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AsyncScreenBody(
      loading: _loading,
      refreshing: _refreshing,
      error: _error,
      onRetry: _load,
      placeholderLayout: PlaceholderLayout.settings,
      builder: _buildContent,
    );
  }

  bool get _encryptedCutoffReady {
    final encrypted = DateTime.tryParse(_lastEncryptedIngestAt ?? '');
    final plain = DateTime.tryParse(_lastPlaintextIngestAt ?? '');
    final now = DateTime.now().toUtc();
    if (encrypted == null || now.difference(encrypted.toUtc()) > const Duration(days: 7)) {
      return false;
    }
    if (plain != null && now.difference(plain.toUtc()) <= const Duration(days: 7)) {
      return false;
    }
    return true;
  }

  void _edit(VoidCallback fn, {int? tab}) {
    setState(() {
      _dirty = true;
      _dirtyTabs.add(tab ?? _settingsTab);
      fn();
    });
  }

  void _clearDirty([int? tab]) {
    setState(() {
      if (tab != null) {
        _dirtyTabs.remove(tab);
      } else {
        _dirtyTabs.clear();
      }
      _dirty = _dirtyTabs.isNotEmpty;
    });
  }

  Future<void> _saveTab(int tab) async {
    final ok = await _save();
    if (!mounted || !ok) return;
    _clearDirty(tab);
  }

  Widget _tabSaveBar(int tab) {
    final dirty = _dirtyTabs.contains(tab);
    final canRecommend = tab == 0 || tab == 1 || tab == 2 || tab == 5;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (dirty)
            const Text('Unsaved changes',
                style: TextStyle(color: AppTheme.warning, fontWeight: FontWeight.w600, fontSize: 13)),
          if (canRecommend)
            OutlinedButton.icon(
              onPressed: () => _applyRecommended(tab),
              icon: const Icon(Icons.recommend_outlined, size: 18),
              label: const Text('Use recommended'),
            ),
          FilledButton.icon(
            onPressed: _saving ? null : () => _saveTab(tab),
            icon: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.save_outlined, size: 18),
            label: const Text('Save'),
          ),
        ],
      ),
    );
  }

  /// Fills the active tab with recommended values only — does not save, and never clears expected network rules.
  void _applyRecommended(int tab) {
    _edit(() {
      switch (tab) {
        case 0:
          _apiHitsVisible = ApiHitsConfig.defaultVisible;
          _wafVisible = true;
          _wafStatusCodes = WafRejectConfig.defaultStatusCodes.toSet();
          _wafCodesCtrl.text = _wafStatusCodes.join(', ');
          _wafContentTypes = WafRejectConfig.defaultContentTypes.toSet();
          _wafTypesCtrl.text = _wafContentTypes.join(', ');
          _wafEnvironments = {};
          _wafAppVersions = {};
        case 1:
          final rec = ProjectSdkConfig.privacyDefaults().resolved();
          _levels = ProjectSdkConfig.defaultEnabledLevels.toSet();
          _flutterHooks = rec.enableFlutterHooks ?? true;
          _trackNavigation = rec.trackNavigation ?? true;
          _networkBodies = rec.networkCaptureBodies ?? true;
          _captureFailedBodies = rec.captureFailedBodies ?? true;
          _captureSuccessBodies = rec.captureSuccessBodies ?? false;
          _slowThresholdMs = rec.networkSlowThresholdMs ?? 3000;
          _networkLogScope = rec.networkLogScope ?? 'errorsAndSlow';
          _identityMode = 'hashed';
          _ignoreCodes = {};
          _ignoreCodesCtrl.text = '';
          _faultEdits = _buildFaultEdits(const {});
          // Keep `_expectedResponses` as-is.
        case 2:
          _quietDaysCtrl.text = '0';
          _ignoreRegexesCtrl.text = '';
          _ignorePrefixesCtrl.text = '';
          _setIssueRules(IssueRules(
            autoResolveQuietDays: 0,
            ignoreMessageRegexes: const [],
            ignoreCulpritPrefixes: const [],
            ownerRules: _ownerRules,
          ));
        case 5:
          _retentionEnabled = true;
          _routineDays = 30;
          _errorDays = 90;
          _routineDaysCtrl.text = '30';
          _errorDaysCtrl.text = '90';
      }
    }, tab: tab);
  }

  Widget _buildContent(BuildContext context) {
    final tab = _settingsTab;
    return ListView(
      padding: pageInsets(context, top: pagePad(context), bottom: pagePad(context)),
      children: [
        PageHeader(
          title: 'Project settings',
          subtitle: _dirty
              ? 'SDK remote config (v$_configVersion) · Unsaved changes'
              : 'SDK remote config (v$_configVersion) and team access',
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < _tabLabels.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                ChoiceChip(
                  label: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(_tabLabels[i]),
                    if (_dirtyTabs.contains(i)) ...[
                      const SizedBox(width: 6),
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(color: AppTheme.warning, shape: BoxShape.circle),
                      ),
                    ],
                  ]),
                  selected: tab == i,
                  onSelected: (_) => setState(() => _settingsTab = i),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        ...switch (tab) {
          0 => _generalTab(),
          1 => _captureTab(),
          2 => _issueRulesTab(),
          3 => _notificationsTab(),
          4 => _alertsTab(),
          5 => _teamTab(),
          6 => _dataTab(),
          _ => _labsTab(),
        },
        if (tab != 3 && tab != 4 && tab != 5) _tabSaveBar(tab),
        if (tab == 4) _alertsSaveBar(),
        if (tab == 5 && _canManageMembers) _tabSaveBar(tab),
      ],
    );
  }

  List<Widget> _generalTab() => [
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('API hits', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 6),
              const Text(
                'How many times the app calls each API (query parameters ignored) over 1, 7, or 30 days, with charts.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show API hits page'),
                subtitle: const Text('Adds a sidebar item with per-endpoint call counts'),
                value: _apiHitsVisible,
                onChanged: (v) => _edit(() => _apiHitsVisible = v),
              ),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('WAF rejects',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 6),
              const Text(
                'Detect edge / WAF block pages (HTML body with status like 200 when APIs should return JSON). '
                'Shown under WAF rejects in the sidebar when enabled.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show WAF rejects page'),
                subtitle: const Text(
                    'Adds a sidebar item for matching network events'),
                value: _wafVisible,
                onChanged: (v) => _edit(() => _wafVisible = v),
              ),
              const SizedBox(height: 8),
              const Text('Status codes',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Only responses with these HTTP codes are considered. Comma-separated.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _wafCodesCtrl,
                decoration: const InputDecoration(hintText: '200, 403, 406'),
                keyboardType: TextInputType.number,
                onChanged: (v) => _edit(() {
                  _wafStatusCodes = normalizeStatusCodes(v
                          .split(RegExp(r'[,\s]+'))
                          .where((s) => s.isNotEmpty)
                          .toList())
                      .toSet();
                }),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final code in const [200, 403, 406, 501])
                    ActionChip(
                      label: Text('$code'),
                      onPressed: () => _edit(() {
                        _wafStatusCodes.add(code);
                        _wafCodesCtrl.text =
                            normalizeStatusCodes(_wafStatusCodes.toList())
                                .join(', ');
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              const Text('Response content types',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Match when Content-Type is one of these (e.g. text/html instead of application/json).',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _wafTypesCtrl,
                decoration: const InputDecoration(hintText: 'text/html'),
                onChanged: (v) => _edit(() {
                  _wafContentTypes = normalizeContentTypes(v
                          .split(RegExp(r'[,\s]+'))
                          .where((s) => s.isNotEmpty)
                          .toList())
                      .toSet();
                }),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final t in const [
                    'text/html',
                    'text/plain',
                    'application/xhtml+xml'
                  ])
                    ActionChip(
                      label: Text(t),
                      onPressed: () => _edit(() {
                        _wafContentTypes.add(t);
                        _wafTypesCtrl.text =
                            normalizeContentTypes(_wafContentTypes.toList())
                                .join(', ');
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              const Text('Environments',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Limit the WAF list to these environments. Leave none selected for all.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final env in _facetEnvironments)
                    FilterChip(
                      label: Text(env),
                      selected: _wafEnvironments.contains(env),
                      onSelected: (on) => _edit(() {
                        if (on) {
                          _wafEnvironments.add(env);
                        } else {
                          _wafEnvironments.remove(env);
                        }
                      }),
                    ),
                  if (_facetEnvironments.isEmpty)
                    const Text('No environments in recent events',
                        style: TextStyle(color: AppTheme.muted, fontSize: 13)),
                ],
              ),
              const SizedBox(height: 16),
              const Text('App versions',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Limit the WAF list to these app versions. Leave none selected for all.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final ver in _facetAppVersions)
                    FilterChip(
                      label: Text(ver),
                      selected: _wafAppVersions.contains(ver),
                      onSelected: (on) => _edit(() {
                        if (on) {
                          _wafAppVersions.add(ver);
                        } else {
                          _wafAppVersions.remove(ver);
                        }
                      }),
                    ),
                  if (_facetAppVersions.isEmpty)
                    const Text('No app versions in recent events',
                        style: TextStyle(color: AppTheme.muted, fontSize: 13)),
                ],
              ),
            ]),
          ),
        ),
        const SizedBox(height: 16),
  ];

  List<Widget> _captureTab() => [
        PrivacyDefaultsBanner(
          networkLogScope: _networkLogScope,
          captureSuccessBodies: _captureSuccessBodies,
          successEvents: _sdkHealth['successEvents'] as int? ?? 0,
          onSwitch: () {
            _edit(() {
              _networkLogScope = 'errorsAndSlow';
              _captureSuccessBodies = false;
            });
            _save();
          },
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Network error categories',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 6),
              const Text(
                'Map HTTP status codes to Critical, User, Auth, or Success. Affects issue grouping and fault badges on network events.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 16),
              for (final code in (_faultEdits.keys.toList()..sort()))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      SizedBox(
                          width: 72,
                          child: Text('HTTP $code',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600))),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _faultEdits[code],
                          decoration: const InputDecoration(
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8)),
                          items: [
                            for (final cls
                                in NetworkFaultInfo.editableFaultClasses)
                              DropdownMenuItem(
                                  value: cls.name,
                                  child: Text(_faultClassLabel(cls.name))),
                          ],
                          onChanged: (v) {
                            if (v == null) return;
                            _edit(() => _faultEdits[code] = v);
                          },
                        ),
                      ),
                      if (!kPresetNetworkFaultCodes.contains(code))
                        IconButton(
                          tooltip: 'Remove',
                          onPressed: () =>
                              _edit(() => _faultEdits.remove(code)),
                          icon: const Icon(Icons.close, size: 18),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  SizedBox(
                    width: 120,
                    child: TextField(
                      controller: _newFaultCodeCtrl,
                      keyboardType: TextInputType.number,
                      decoration:
                          const InputDecoration(hintText: '418', isDense: true),
                      onSubmitted: (_) => _addFaultCode(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                      onPressed: _addFaultCode, child: const Text('Add code')),
                  const Spacer(),
                  TextButton(
                    onPressed: () => setState(
                        () => _faultEdits = _buildFaultEdits(const {})),
                    child: const Text('Reset defaults'),
                  ),
                ],
              ),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Expected network responses', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 6),
              const Text(
                'Treat matching method + route + outcomes as normal business outcomes — not errors, '
                'not issues, and not counted in error rate / reports / alerts. '
                'Example: POST empCardImageM with outcomes 404 + transport when the employee has no photo. '
                'Leave Codes blank and pick Any to match every failure on the route. '
                'Saving reapplies rules to all retained events on those routes.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              if (expected404OverrideRouteCount(
                    _expectedResponses,
                    faultOverrides: parseNetworkFaultOverrides(_faultEdits),
                  ) >
                  0) ...[
                const SizedBox(height: 8),
                Text(
                  '404 overridden by rule on ${expected404OverrideRouteCount(_expectedResponses, faultOverrides: parseNetworkFaultOverrides(_faultEdits))} routes',
                  style: const TextStyle(color: AppTheme.warning, fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ],
              const SizedBox(height: 16),
              if (_expectedResponses.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text('No rules yet.', style: TextStyle(color: AppTheme.muted, fontSize: 13)),
                ),
              for (var i = 0; i < _expectedResponses.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${_expectedResponses[i].method} ${_expectedResponses[i].path}',
                              style: const TextStyle(fontWeight: FontWeight.w600, fontFamily: 'monospace', fontSize: 13),
                            ),
                            Text(
                              [
                                if (_expectedResponses[i].resolvedOutcomes.isEmpty)
                                  'Any outcome'
                                else
                                  _expectedResponses[i].resolvedOutcomes.join(', '),
                                if (_expectedResponses[i].displayLabel.isNotEmpty) _expectedResponses[i].displayLabel,
                              ].join(' — '),
                              style: const TextStyle(color: AppTheme.muted, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove',
                        onPressed: () => _edit(() => _expectedResponses = [
                              for (var j = 0; j < _expectedResponses.length; j++)
                                if (j != i) _expectedResponses[j],
                            ]),
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 88,
                    child: TextField(
                      controller: _expectedMethodCtrl,
                      decoration: const InputDecoration(labelText: 'Method', hintText: 'POST', isDense: true),
                    ),
                  ),
                  SizedBox(
                    width: 280,
                    child: TextField(
                      controller: _expectedPathCtrl,
                      decoration: const InputDecoration(labelText: 'Path', hintText: '/api/…', isDense: true),
                      onSubmitted: (_) => _addExpectedResponse(),
                    ),
                  ),
                  SizedBox(
                    width: 100,
                    child: TextField(
                      controller: _expectedCodesCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Codes',
                        hintText: '404 or blank',
                        isDense: true,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 200,
                    child: TextField(
                      controller: _expectedNoteCtrl,
                      decoration: const InputDecoration(labelText: 'Label', hintText: 'Employee has no photo', isDense: true),
                    ),
                  ),
                  FilterChip(
                    label: const Text('Transport'),
                    selected: _expectedTransport,
                    onSelected: (v) => _edit(() => _expectedTransport = v),
                  ),
                  FilterChip(
                    label: const Text('Timeout'),
                    selected: _expectedTimeout,
                    onSelected: (v) => _edit(() => _expectedTimeout = v),
                  ),
                  FilterChip(
                    label: const Text('Any'),
                    selected: _expectedAny,
                    onSelected: (v) => _edit(() => _expectedAny = v),
                  ),
                  OutlinedButton(onPressed: _addExpectedResponse, child: const Text('Add rule')),
                ],
              ),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('SDK — Log levels', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 6),
              const Text(
                  'Events below unchecked levels are dropped in the app before upload.',
                  style: TextStyle(color: AppTheme.muted, fontSize: 13)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final level in ProjectSdkConfig.defaultEnabledLevels)
                    FilterChip(
                      label: Text(level.toUpperCase()),
                      selected: _levels.contains(level),
                      onSelected: (on) => _edit(() {
                        if (on) {
                          _levels.add(level);
                        } else if (_levels.length > 1) {
                          _levels.remove(level);
                        }
                      }),
                    ),
                ],
              ),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('SDK — Capture',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Auto error & crash hooks'),
                subtitle: const Text(
                    'FlutterError.onError and platform dispatcher crashes'),
                value: _flutterHooks,
                onChanged: (v) => _edit(() => _flutterHooks = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Navigation tracking'),
                subtitle: const Text('Screen trail and route breadcrumbs'),
                value: _trackNavigation,
                onChanged: (v) => _edit(() => _trackNavigation = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Network response bodies'),
                subtitle: const Text(
                    'Master switch for capturing request/response bodies'),
                value: _networkBodies,
                onChanged: (v) => _edit(() => _networkBodies = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Failed response bodies'),
                subtitle: const Text('Keep truncated, masked bodies on failed requests (max 2 KB)'),
                value: _captureFailedBodies,
                onChanged: (v) => _edit(() => _captureFailedBodies = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Success response bodies'),
                subtitle: const Text('Off by default — success payloads are dropped'),
                value: _captureSuccessBodies,
                onChanged: (v) => _edit(() => _captureSuccessBodies = v),
              ),
              const SizedBox(height: 8),
              Text('Slow request threshold (${_slowThresholdMs}ms)',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              Slider(
                value: _slowThresholdMs.toDouble(),
                min: 500,
                max: 10000,
                divisions: 19,
                label: '${_slowThresholdMs}ms',
                onChanged: (v) => _edit(() => _slowThresholdMs = v.round()),
              ),
              const SizedBox(height: 16),
              const Text('Network log scope',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Which HTTP calls the SDK uploads. Errors are always 4xx/5xx and Dio failures.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'all', label: Text('All')),
                  ButtonSegment(value: 'errorsOnly', label: Text('Errors')),
                  ButtonSegment(value: 'slowOnly', label: Text('Slow')),
                  ButtonSegment(value: 'errorsAndSlow', label: Text('Errors+slow')),
                ],
                selected: {_networkLogScope},
                onSelectionChanged: (v) =>
                    _edit(() => _networkLogScope = v.first),
              ),
              const SizedBox(height: 16),
              const Text('Identity mode',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Hashed keeps a user id only. Full stores email, name, and phone. Off stores neither.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'hashed', label: Text('Hashed')),
                  ButtonSegment(value: 'full', label: Text('Full')),
                  ButtonSegment(value: 'off', label: Text('Off')),
                ],
                selected: {_identityMode},
                onSelectionChanged: (v) => _edit(() => _identityMode = v.first),
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Require encrypted uploads'),
                subtitle: Text(
                  'Turn on only after this app sends encrypted events and plaintext has stopped for 7 days. Old app builds keep working while this is off.'
                  '${_lastEncryptedIngestAt == null ? '' : '\nLast encrypted upload: $_lastEncryptedIngestAt'}'
                  '${_lastPlaintextIngestAt == null ? '' : '\nLast plaintext upload: $_lastPlaintextIngestAt'}',
                ),
                value: _requireEncrypted,
                onChanged: (!_requireEncrypted && !_encryptedCutoffReady)
                    ? null
                    : (v) => _edit(() => _requireEncrypted = v),
              ),
              const SizedBox(height: 16),
              const Text('Ignore HTTP status codes',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Matching responses are not logged (e.g. 401 on auth refresh). Comma-separated.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _ignoreCodesCtrl,
                decoration: const InputDecoration(hintText: '401, 403, 404'),
                keyboardType: TextInputType.number,
                onChanged: (v) => _edit(() {
                  _ignoreCodes = normalizeStatusCodes(v
                          .split(RegExp(r'[,\s]+'))
                          .where((s) => s.isNotEmpty)
                          .toList())
                      .toSet();
                }),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final code in const [401, 403, 404, 422, 429])
                    ActionChip(
                      label: Text('$code'),
                      onPressed: () => _edit(() {
                        _ignoreCodes.add(code);
                        _ignoreCodesCtrl.text =
                            normalizeStatusCodes(_ignoreCodes.toList())
                                .join(', ');
                      }),
                    ),
                ],
              ),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        SdkHealthCard(health: _sdkHealth),
        const SizedBox(height: 16),
  ];

  List<Widget> _issueRulesTab() => [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Issue rules', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 6),
              const Text(
                'Auto-resolve quiet issues, ignore known noise, and suggest owners by culprit path. Applied by the server signals job.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: 260,
                child: TextField(
                  controller: _quietDaysCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Auto-resolve after quiet days',
                    helperText: '0 = off, max 365',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _ignoreRegexesCtrl,
                minLines: 2,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'Ignore messages matching (regex)',
                  helperText: 'One per line, case-insensitive · max ${IssueRules.maxPatterns}',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _ignorePrefixesCtrl,
                minLines: 2,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'Ignore culprits starting with',
                  helperText: 'One path prefix per line · max ${IssueRules.maxPatterns}',
                ),
              ),
              const SizedBox(height: 16),
              const Text('Owner rules', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              const SizedBox(height: 4),
              const Text(
                'Longest matching culprit prefix suggests the assignee on the issue page.',
                style: TextStyle(color: AppTheme.muted, fontSize: 12),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final o in _ownerRules)
                  InputChip(
                    label: Text('${o.prefix} → ${o.assignee}', style: const TextStyle(fontSize: 12)),
                    onDeleted: () => _edit(() => _ownerRules = [..._ownerRules]..remove(o)),
                  ),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _ownerPrefixCtrl,
                    maxLength: IssueRules.maxLength,
                    decoration: const InputDecoration(labelText: 'Culprit prefix', hintText: 'lib/payments/', counterText: ''),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _ownerAssigneeCtrl,
                    maxLength: IssueRules.maxLength,
                    decoration: const InputDecoration(labelText: 'Assignee email', counterText: ''),
                    onSubmitted: (_) => _addOwnerRule(),
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton(
                  onPressed: _ownerRules.length >= IssueRules.maxOwnerRules ? null : _addOwnerRule,
                  child: const Text('Add'),
                ),
              ]),
            ]),
          ),
        ),
        const SizedBox(height: 16),
  ];

  Widget _alertsSaveBar() => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(
            onPressed: _saving
                ? null
                : () async {
                    setState(() => _saving = true);
                    try {
                      await _api.updateAlertSettings(widget.projectId, {
                        'mode': _alertMode,
                        'channels': _alertChannels.toList(),
                        'quietHours': {
                          if (_quietStartCtrl.text.trim().isNotEmpty)
                            'start': int.tryParse(_quietStartCtrl.text.trim()),
                          if (_quietEndCtrl.text.trim().isNotEmpty)
                            'end': int.tryParse(_quietEndCtrl.text.trim()),
                          'tz': _quietTz,
                        },
                        'digestHourLocal':
                            int.tryParse(_digestHourCtrl.text.trim()) ?? 8,
                        'maxPerHour':
                            int.tryParse(_alertMaxCtrl.text.trim()) ?? 0,
                        'patternOverrides': _patternOverrides,
                      });
                      if (!mounted) return;
                      _clearDirty(4);
                    } catch (e) {
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(formatLoadError(e))));
                    } finally {
                      if (mounted) setState(() => _saving = false);
                    }
                  },
            child: Text(_saving ? 'Saving…' : 'Save alerts'),
          ),
        ),
      );

  List<Widget> _alertsTab() => [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Detector alerts',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                const Text(
                  'Default is Preview: decisions are logged and nothing is sent. Live still requires an eligible pattern.',
                  style: TextStyle(fontSize: 12, color: AppTheme.muted),
                ),
                const SizedBox(height: 12),
                Wrap(spacing: 8, children: [
                  for (final mode in ['off', 'preview', 'live'])
                    ChoiceChip(
                      label: Text(mode[0].toUpperCase() + mode.substring(1)),
                      selected: _alertMode == mode,
                      onSelected: (_) => _edit(() => _alertMode = mode, tab: 4),
                    ),
                ]),
                const SizedBox(height: 12),
                const Text('Channels'),
                Wrap(spacing: 8, children: [
                  for (final c in _configuredAlertChannels)
                    FilterChip(
                      label: Text(c),
                      selected: _alertChannels.contains(c),
                      onSelected: (v) => _edit(() {
                        if (v) {
                          _alertChannels.add(c);
                        } else {
                          _alertChannels.remove(c);
                        }
                      }, tab: 4),
                    ),
                  if (_configuredAlertChannels.isEmpty)
                    const Text('No channels configured yet.',
                        style: TextStyle(color: AppTheme.muted, fontSize: 12)),
                ]),
                const SizedBox(height: 12),
                Wrap(spacing: 12, runSpacing: 8, children: [
                  SizedBox(
                    width: 120,
                    child: TextField(
                      controller: _quietStartCtrl,
                      decoration: const InputDecoration(
                          labelText: 'Quiet start', hintText: '22'),
                      onChanged: (_) => _edit(() {}, tab: 4),
                    ),
                  ),
                  SizedBox(
                    width: 120,
                    child: TextField(
                      controller: _quietEndCtrl,
                      decoration: const InputDecoration(
                          labelText: 'Quiet end', hintText: '7'),
                      onChanged: (_) => _edit(() {}, tab: 4),
                    ),
                  ),
                  SizedBox(
                    width: 140,
                    child: TextField(
                      controller: _digestHourCtrl,
                      decoration:
                          const InputDecoration(labelText: 'Digest hour'),
                      onChanged: (_) => _edit(() {}, tab: 4),
                    ),
                  ),
                  SizedBox(
                    width: 140,
                    child: TextField(
                      controller: _alertMaxCtrl,
                      decoration:
                          const InputDecoration(labelText: 'Max / hour'),
                      onChanged: (_) => _edit(() {}, tab: 4),
                    ),
                  ),
                ]),
                Text('Timezone $_quietTz',
                    style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Column(
            children: [
              for (final p in _alertPatterns)
                ListTile(
                  title: Text('${p['id']}'),
                  subtitle: Text(
                    [
                      '${p['status']}',
                      p['precision'] == null
                          ? 'precision —'
                          : 'precision ${(p['precision'] as num).toStringAsFixed(2)}',
                      'labeled ${p['labeled'] ?? 0} / 10',
                      'days ${p['daysOnVersion'] ?? 0} / 14',
                      if (p['eligible'] == true) 'eligible',
                    ].join(' · '),
                  ),
                  trailing: Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      DropdownButton<String>(
                        value: _patternOverrides['${p['id']}'] ?? 'auto',
                        items: const [
                          DropdownMenuItem(value: 'auto', child: Text('auto')),
                          DropdownMenuItem(
                              value: 'force_shadow', child: Text('force shadow')),
                          DropdownMenuItem(value: 'mute', child: Text('mute')),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          _edit(() => _patternOverrides['${p['id']}'] = v, tab: 4);
                        },
                      ),
                      TextButton(
                        onPressed: _configuredAlertChannels.isEmpty
                            ? null
                            : () async {
                                try {
                                  await _api.sendDetectorTestAlert(
                                    widget.projectId,
                                    '${p['id']}',
                                    _alertChannels.isEmpty
                                        ? _configuredAlertChannels.first
                                        : _alertChannels.first,
                                  );
                                  if (!mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                        content: Text('Test alert sent')),
                                  );
                                } catch (e) {
                                  if (!mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                          content: Text(formatLoadError(e))));
                                }
                              },
                        child: const Text('Send test'),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ];

  List<Widget> _notificationsTab() => [
        Card(
          child: ListTile(
            leading: const Icon(Icons.notifications_outlined),
            title: const Text('Notification channels'),
            subtitle: const Text('Slack, Telegram, and alert rules live on the Notifications page'),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () => context.push('/p/${widget.projectId}/notifications/manage'),
          ),
        ),
      ];

  List<Widget> _labsTab() => [
        DashboardPanel(
          title: 'Labs',
          subtitle: 'Experimental — no alerts are sent. Detections stay in shadow mode; dashboard logs are local diagnostics only.',
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(ScoutSpace.s16),
            decoration: BoxDecoration(
              color: ScoutTokens.light.greenTint,
              borderRadius: BorderRadius.circular(ScoutRadii.r16),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.shield_outlined, color: ScoutTokens.light.green),
                const SizedBox(width: ScoutSpace.s8),
                Expanded(
                  child: Text(
                    'Hidden is not removed. Toggles only change what’s visible — your data stays.',
                    style: TextStyle(
                      color: ScoutTokens.light.green,
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: ScoutSpace.s16),
        DashboardPanel(
          title: 'Show hidden UI',
          subtitle: 'These items are hidden, not removed — all data is kept. Turn one on to show it again. Direct links still work.',
          child: Column(
            children: [
              for (final flag in uiVisibilityCatalog)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: ScoutSpace.s8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(flag.label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                            Text(flag.hint, style: TextStyle(fontSize: 13.5, color: ScoutTokens.light.muted)),
                          ],
                        ),
                      ),
                      ScoutToggle(
                        value: _uiVisibility[flag.key] == true,
                        onChanged: (v) => _edit(() {
                          _uiVisibility = {..._uiVisibility, flag.key: v};
                          UiVisibilityStore.instance.setLocal(flag.key, v);
                        }),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        DashboardPanel(
          title: 'Critical screens',
          subtitle: 'Pick from screens this project has already sent. The tool never decides this for you.',
          child: CriticalScreensSettings(projectId: widget.projectId),
        ),
        const SizedBox(height: 12),
        DashboardPanel(
          title: 'Roles',
          subtitle: 'Suggestions only. Confirm a role before shared patterns can use it.',
          child: RolesSettings(projectId: widget.projectId),
        ),
        const SizedBox(height: 12),
        if (_uiVisibility[UiVisibilityKeys.problems] == true)
          Card(
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              leading: const Icon(Icons.science_outlined),
              title: const Text('Detections (shadow)', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Open full page · no alerts'),
              onExpansionChanged: (open) {
                if (open) context.push('/p/${widget.projectId}/labs/problems');
              },
              children: const [
                Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Text(
                    'Shadow detections for labelling. No notification channels fire from this lab.',
                    style: TextStyle(color: AppTheme.muted, fontSize: 13),
                  ),
                ),
              ],
            ),
          )
        else
          const Card(
            child: ListTile(
              leading: Icon(Icons.science_outlined),
              title: Text('Detections (shadow)'),
              subtitle: Text('Hidden — enable “Show Problems again” above'),
            ),
          ),
        const SizedBox(height: 12),
        if (_uiVisibility[UiVisibilityKeys.problems] == true)
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: const Icon(Icons.flag_outlined),
              title: const Text('Onboarding scan', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Scan last 30 days · first-day report · no alerts'),
              onTap: () => context.push('/p/${widget.projectId}/labs/onboarding'),
            ),
          ),
        const SizedBox(height: 12),
        Card(
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            leading: const Icon(Icons.terminal_outlined),
            title: const Text('Dashboard logs', style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: const Text('Open full page'),
            onExpansionChanged: (open) {
              if (open) context.push('/p/${widget.projectId}/labs/logs');
            },
            children: const [
              Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Text(
                  'Client-side dashboard diagnostics. Experimental — no alerts are sent.',
                  style: TextStyle(color: AppTheme.muted, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ];

  List<Widget> _teamTab() => [
        Card(
          child: ListTile(
            leading: const Icon(Icons.groups_outlined),
            title: const Text('Global team'),
            subtitle: const Text('Platform users and admin roles — managed outside this project'),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () => context.push('/admin/users'),
          ),
        ),
        const SizedBox(height: 16),
        if (!_canManageMembers)
          const Card(
            child: ListTile(
              title: Text('Project roles'),
              subtitle: Text('Only owners can manage project members'),
            ),
          )
        else ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Project roles',
                      style:
                          TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                  const SizedBox(height: 6),
                  const Text(
                    'Who can access this project. Invite by email — existing accounts are linked without changing their password.',
                    style: TextStyle(color: AppTheme.muted, fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _memberEmailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                        labelText: 'Email', hintText: 'qa@company.com'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _memberPasswordCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Password',
                      hintText: 'Required for new users (min 8 characters)',
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: _newMemberRole,
                    decoration: const InputDecoration(labelText: 'Role'),
                    items: [
                      for (final role in assignableProjectRoles)
                        DropdownMenuItem(
                            value: role, child: Text(projectRoleLabel(role))),
                    ],
                    onChanged: _addingMember
                        ? null
                        : (v) => setState(
                            () => _newMemberRole = v ?? _newMemberRole),
                  ),
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: _addingMember ? null : _addMember,
                      icon: _addingMember
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.person_add_outlined, size: 18),
                      label: const Text('Add member'),
                    ),
                  ),
                  if (_members.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    const Divider(),
                    const SizedBox(height: 12),
                    for (final member in _members) ...[
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(
                          backgroundColor: AppTheme.primarySoft,
                          child: Text(
                            ((member['email'] as String?) ?? '?')[0]
                                .toUpperCase(),
                            style: const TextStyle(
                                color: AppTheme.primary,
                                fontWeight: FontWeight.w700),
                          ),
                        ),
                        title: Text(member['email'] as String? ?? '',
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(
                            projectRoleLabel(member['role'] as String? ?? '')),
                        trailing: member['role'] == 'owner'
                            ? const Chip(label: Text('Owner'))
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  DropdownButton<String>(
                                    value: assignableProjectRoles
                                            .contains(member['role'])
                                        ? member['role'] as String
                                        : assignableProjectRoles.first,
                                    underline: const SizedBox.shrink(),
                                    items: [
                                      for (final role in assignableProjectRoles)
                                        DropdownMenuItem(
                                            value: role,
                                            child:
                                                Text(projectRoleLabel(role))),
                                    ],
                                    onChanged: (role) {
                                      if (role != null)
                                        _updateMemberRole(
                                            member['userId'] as String, role);
                                    },
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline,
                                        color: AppTheme.error),
                                    tooltip: 'Remove',
                                    onPressed: () => _removeMember(member),
                                  ),
                                ],
                              ),
                      ),
                      if (member != _members.last) const Divider(height: 1),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ],
  ];

  List<Widget> _dataTab() => [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Data retention',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 6),
              const Text(
                'Delete raw event payloads after N days. Daily counts and issue totals are kept forever.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13),
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Automatic cleanup'),
                subtitle: const Text('Runs every few hours on the server'),
                value: _retentionEnabled,
                onChanged: (v) => _edit(() => _retentionEnabled = v),
              ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _routineDaysCtrl,
                      enabled: _retentionEnabled,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Routine events (days)',
                        helperText: 'Logs, sessions, spans, success network',
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: TextField(
                      controller: _errorDaysCtrl,
                      enabled: _retentionEnabled,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Errors & issues (days)',
                        helperText: '0 = keep raw errors forever',
                      ),
                    ),
                  ),
                ],
              ),
            ]),
          ),
        ),
        if (_canDelete) ...[
          const SizedBox(height: 16),
          Card(
            color: AppTheme.error.withValues(alpha: 0.04),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Danger zone',
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            color: AppTheme.error)),
                    const SizedBox(height: 8),
                    const Text(
                      'Delete events in a date range to start over, or remove the entire project.',
                      style: TextStyle(color: AppTheme.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: _purging ? null : _confirmPurgeData,
                      icon: _purging
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.date_range, color: AppTheme.error),
                      label: const Text('Delete data in date range…',
                          style: TextStyle(color: AppTheme.error)),
                      style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: AppTheme.error)),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _deleting ? null : _confirmDelete,
                      icon: _deleting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.delete_outline,
                              color: AppTheme.error),
                      label: const Text('Delete project',
                          style: TextStyle(color: AppTheme.error)),
                      style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: AppTheme.error)),
                    ),
                  ]),
            ),
          ),
        ],
  ];

}
