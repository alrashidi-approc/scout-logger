import 'event_filters.dart';
import 'rollup_batch.dart';
import 'user_identity.dart';

/// Queue user/device rollup upserts for a non-heartbeat event.
void upsertIdentityRollups(
  RollupBatch rollups, {
  required String projectId,
  required DateTime occurredAt,
  required String type,
  required Map<String, dynamic> payload,
  String? userId,
  String? installId,
  String? platform,
  String? appVersion,
  String? environment,
  String? release,
  String? country,
  String identityMode = 'hashed',
}) {
  final day = occurredAt.toIso8601String().substring(0, 10);
  final err = isErrorEvent(type, payload) ? 1 : 0;
  final crash = type == 'crash' ? 1 : 0;
  final identified = isIdentifiedAppUser(userId: userId, installId: installId);
  final guest = isGuestAppUser(userId: userId, installId: installId);

  final user = payload['user'] is Map ? Map<String, dynamic>.from(payload['user'] as Map) : <String, dynamic>{};
  final device = payload['device'] is Map ? Map<String, dynamic>.from(payload['device'] as Map) : <String, dynamic>{};
  final keepPii = identityMode == 'full';
  final email = keepPii ? _trim(user['email']) : null;
  final displayName = keepPii ? _trim(user['name']) : null;
  final phone = keepPii ? _trim(user['phone']) : null;
  final username = keepPii ? _trim(user['username']) : null;
  final deviceName = _trim(device['deviceName']) ?? _trim(device['deviceModel']) ?? _trim(device['model']);
  final locale = _trim(_nested(device, 'geo', 'locale')) ?? _trim(device['locale']);
  final route = _trim(_nested(payload, 'screen', 'currentRoute'));

  if (identityMode != 'off' && identified && userId != null) {
    rollups.add(
      '''
        INSERT INTO user_stats (
          project_id, user_id, first_seen_at, last_seen_at,
          email, display_name, phone, username,
          platform, app_version, environment, release, country,
          device_name, locale, last_route, install_id
        ) VALUES (
          @pid, @uid, @first, @last,
          @email, @name, @phone, @uname,
          @plat, @aver, @env, @rel, @country,
          @dname, @locale, @route, @iid
        )
        ON CONFLICT (project_id, user_id) DO UPDATE SET
          last_seen_at = GREATEST(user_stats.last_seen_at, EXCLUDED.last_seen_at),
          email = COALESCE(EXCLUDED.email, user_stats.email),
          display_name = COALESCE(EXCLUDED.display_name, user_stats.display_name),
          phone = COALESCE(EXCLUDED.phone, user_stats.phone),
          username = COALESCE(EXCLUDED.username, user_stats.username),
          platform = COALESCE(EXCLUDED.platform, user_stats.platform),
          app_version = COALESCE(EXCLUDED.app_version, user_stats.app_version),
          environment = COALESCE(EXCLUDED.environment, user_stats.environment),
          release = COALESCE(EXCLUDED.release, user_stats.release),
          country = COALESCE(EXCLUDED.country, user_stats.country),
          device_name = COALESCE(EXCLUDED.device_name, user_stats.device_name),
          locale = COALESCE(EXCLUDED.locale, user_stats.locale),
          last_route = COALESCE(EXCLUDED.last_route, user_stats.last_route),
          install_id = COALESCE(EXCLUDED.install_id, user_stats.install_id)
      ''',
      [projectId, userId],
      {
        'pid': projectId,
        'uid': userId,
        'first': occurredAt,
        'last': occurredAt,
        'email': email,
        'name': displayName,
        'phone': phone,
        'uname': username,
        'plat': platform,
        'aver': appVersion,
        'env': environment,
        'rel': release,
        'country': country,
        'dname': deviceName,
        'locale': locale,
        'route': route,
        'iid': installId,
      },
      max: {'last'},
      first: {'first'},
    );

    rollups.add(
      '''
        INSERT INTO user_daily_stats (project_id, user_id, date, event_count, error_count, crash_count)
        VALUES (@pid, @uid, @day::date, @n, @err, @crash)
        ON CONFLICT (project_id, user_id, date) DO UPDATE SET
          event_count = user_daily_stats.event_count + EXCLUDED.event_count,
          error_count = user_daily_stats.error_count + EXCLUDED.error_count,
          crash_count = user_daily_stats.crash_count + EXCLUDED.crash_count
      ''',
      [projectId, userId, day],
      {'pid': projectId, 'uid': userId, 'day': day, 'n': 1, 'err': err, 'crash': crash},
      sum: {'n', 'err', 'crash'},
    );
  }

  if (installId != null && installId.isNotEmpty) {
    rollups.add(
      '''
        INSERT INTO device_stats (
          project_id, install_id, first_seen_at, last_seen_at,
          device_name, platform, app_version, environment, country, locale
        ) VALUES (
          @pid, @iid, @first, @last,
          @dname, @plat, @aver, @env, @country, @locale
        )
        ON CONFLICT (project_id, install_id) DO UPDATE SET
          last_seen_at = GREATEST(device_stats.last_seen_at, EXCLUDED.last_seen_at),
          device_name = COALESCE(EXCLUDED.device_name, device_stats.device_name),
          platform = COALESCE(EXCLUDED.platform, device_stats.platform),
          app_version = COALESCE(EXCLUDED.app_version, device_stats.app_version),
          environment = COALESCE(EXCLUDED.environment, device_stats.environment),
          country = COALESCE(EXCLUDED.country, device_stats.country),
          locale = COALESCE(EXCLUDED.locale, device_stats.locale)
      ''',
      [projectId, installId],
      {
        'pid': projectId,
        'iid': installId,
        'first': occurredAt,
        'last': occurredAt,
        'dname': deviceName,
        'plat': platform,
        'aver': appVersion,
        'env': environment,
        'country': country,
        'locale': locale,
      },
      max: {'last'},
      first: {'first'},
    );

    rollups.add(
      '''
        INSERT INTO device_daily_stats (project_id, install_id, date, event_count, error_count, crash_count, guest_event_count)
        VALUES (@pid, @iid, @day::date, @n, @err, @crash, @guest)
        ON CONFLICT (project_id, install_id, date) DO UPDATE SET
          event_count = device_daily_stats.event_count + EXCLUDED.event_count,
          error_count = device_daily_stats.error_count + EXCLUDED.error_count,
          crash_count = device_daily_stats.crash_count + EXCLUDED.crash_count,
          guest_event_count = device_daily_stats.guest_event_count + EXCLUDED.guest_event_count
      ''',
      [projectId, installId, day],
      {
        'pid': projectId,
        'iid': installId,
        'day': day,
        'n': 1,
        'err': err,
        'crash': crash,
        'guest': guest ? 1 : 0,
      },
      sum: {'n', 'err', 'crash', 'guest'},
    );
  }

  if (identified && userId != null && installId != null && installId.isNotEmpty) {
    rollups.add(
      '''
        INSERT INTO user_device_links (project_id, user_id, install_id, first_seen_at, last_seen_at, event_count)
        VALUES (@pid, @uid, @iid, @first, @last, @n)
        ON CONFLICT (project_id, user_id, install_id) DO UPDATE SET
          last_seen_at = GREATEST(user_device_links.last_seen_at, EXCLUDED.last_seen_at),
          event_count = user_device_links.event_count + EXCLUDED.event_count
      ''',
      [projectId, userId, installId],
      {'pid': projectId, 'uid': userId, 'iid': installId, 'first': occurredAt, 'last': occurredAt, 'n': 1},
      sum: {'n'},
      max: {'last'},
      first: {'first'},
    );
  }
}

String? _trim(dynamic v) {
  final s = v?.toString().trim();
  return s == null || s.isEmpty ? null : s;
}

String? _nested(Map<String, dynamic> m, String a, String b) {
  final nested = m[a];
  if (nested is! Map) return null;
  return nested[b]?.toString();
}
