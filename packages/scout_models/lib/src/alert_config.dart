const kAlertModes = {'off', 'preview', 'live'};
const kDefaultAlertMode = 'preview';
const kPatternOverrides = {'auto', 'force_shadow', 'mute'};
const kDefaultQuietTz = 'Asia/Kuwait';
const kDefaultDigestHourLocal = 8;

class QuietHours {
  const QuietHours({this.start, this.end, this.tz = kDefaultQuietTz});

  /// Local hour 0–23, or null when quiet hours are off.
  final int? start;
  final int? end;
  final String tz;

  bool get enabled => start != null && end != null && start != end;

  factory QuietHours.fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return const QuietHours();
    return QuietHours(
      start: _hour(json['start']),
      end: _hour(json['end']),
      tz: (json['tz']?.toString().trim().isNotEmpty ?? false)
          ? json['tz'].toString().trim()
          : kDefaultQuietTz,
    );
  }

  Map<String, dynamic> toJson() => {
        if (start != null) 'start': start,
        if (end != null) 'end': end,
        'tz': tz,
      };
}

/// Per-project Smart Detector alert settings. Stored in `projects.settings.alerts`.
class ProjectAlertSettings {
  const ProjectAlertSettings({
    this.mode = kDefaultAlertMode,
    this.channels = const [],
    this.quietHours = const QuietHours(),
    this.digestHourLocal = kDefaultDigestHourLocal,
    this.maxPerHour,
    this.patternOverrides = const {},
  });

  final String mode;
  final List<String> channels;
  final QuietHours quietHours;
  final int digestHourLocal;

  /// Null means fall back to notification `maxAlertsPerHour`. 0 = unlimited.
  final int? maxPerHour;
  final Map<String, String> patternOverrides;

  bool get preview => mode == 'preview';
  bool get live => mode == 'live';
  bool get off => mode == 'off';

  String overrideFor(String patternId) =>
      patternOverrides[patternId] ?? 'auto';

  factory ProjectAlertSettings.fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return const ProjectAlertSettings();
    final mode = json['mode']?.toString() ?? kDefaultAlertMode;
    final channels = <String>[
      for (final c in (json['channels'] as List? ?? const []))
        if (c is String && c.isNotEmpty) c,
    ];
    final overrides = <String, String>{};
    final raw = json['patternOverrides'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final v = e.value?.toString() ?? 'auto';
        if (kPatternOverrides.contains(v)) overrides[e.key.toString()] = v;
      }
    }
    return ProjectAlertSettings(
      mode: kAlertModes.contains(mode) ? mode : kDefaultAlertMode,
      channels: channels,
      quietHours: QuietHours.fromJson(
        json['quietHours'] is Map
            ? Map<String, dynamic>.from(json['quietHours'] as Map)
            : null,
      ),
      digestHourLocal:
          (int.tryParse('${json['digestHourLocal'] ?? ''}') ?? kDefaultDigestHourLocal)
              .clamp(0, 23),
      maxPerHour: json.containsKey('maxPerHour')
          ? (int.tryParse('${json['maxPerHour'] ?? ''}') ?? 0).clamp(0, 1000)
          : null,
      patternOverrides: overrides,
    );
  }

  Map<String, dynamic> toJson() => {
        'mode': mode,
        'channels': channels,
        'quietHours': quietHours.toJson(),
        'digestHourLocal': digestHourLocal,
        if (maxPerHour != null) 'maxPerHour': maxPerHour,
        'patternOverrides': patternOverrides,
      };

  ProjectAlertSettings copyWith({
    String? mode,
    List<String>? channels,
    QuietHours? quietHours,
    int? digestHourLocal,
    int? maxPerHour,
    Map<String, String>? patternOverrides,
  }) =>
      ProjectAlertSettings(
        mode: mode ?? this.mode,
        channels: channels ?? this.channels,
        quietHours: quietHours ?? this.quietHours,
        digestHourLocal: digestHourLocal ?? this.digestHourLocal,
        maxPerHour: maxPerHour ?? this.maxPerHour,
        patternOverrides: patternOverrides ?? this.patternOverrides,
      );
}

int? _hour(Object? raw) {
  if (raw == null) return null;
  if (raw is num) return raw.toInt().clamp(0, 23);
  final s = raw.toString().trim();
  if (s.isEmpty) return null;
  final hour = int.tryParse(s.split(':').first);
  return hour?.clamp(0, 23);
}
