import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('uptimeShouldAlert only on transition to down', () {
    expect(uptimeShouldAlert(previousStatus: null, newStatus: 'down'), isTrue);
    expect(uptimeShouldAlert(previousStatus: 'ok', newStatus: 'down'), isTrue);
    expect(uptimeShouldAlert(previousStatus: 'confirming', newStatus: 'down'), isTrue);
    expect(uptimeShouldAlert(previousStatus: 'down', newStatus: 'down'), isFalse);
    expect(uptimeShouldAlert(previousStatus: 'down', newStatus: 'ok'), isFalse);
    expect(uptimeShouldAlert(previousStatus: null, newStatus: 'ok'), isFalse);
  });

  test('uptimeStatusAfterProbe enters confirming on first failure', () {
    expect(uptimeStatusAfterProbe(previousStatus: 'ok', reachable: false), 'confirming');
    expect(uptimeStatusAfterProbe(previousStatus: null, reachable: false), 'confirming');
    expect(uptimeStatusAfterProbe(previousStatus: 'confirming', reachable: false), 'confirming');
    expect(uptimeStatusAfterProbe(previousStatus: 'down', reachable: false), 'down');
    expect(uptimeStatusAfterProbe(previousStatus: 'down', reachable: true), 'ok');
    expect(uptimeStatusAfterProbe(previousStatus: 'confirming', reachable: true), 'ok');
  });

  test('uptimeShouldStartConfirm only on new failures', () {
    expect(
      uptimeShouldStartConfirm(previousStatus: 'ok', reachable: false, confirmInFlight: false),
      isTrue,
    );
    expect(
      uptimeShouldStartConfirm(previousStatus: null, reachable: false, confirmInFlight: false),
      isTrue,
    );
    expect(
      uptimeShouldStartConfirm(previousStatus: 'ok', reachable: false, confirmInFlight: true),
      isFalse,
    );
    expect(
      uptimeShouldStartConfirm(previousStatus: 'down', reachable: false, confirmInFlight: false),
      isFalse,
    );
    expect(
      uptimeShouldStartConfirm(previousStatus: 'ok', reachable: true, confirmInFlight: false),
      isFalse,
    );
    expect(
      uptimeShouldStartConfirm(previousStatus: 'confirming', reachable: false, confirmInFlight: false),
      isTrue,
    );
  });

  test('legacy single url still loads', () {
    final cfg = UptimeMonitorConfig.fromJson({
      'enabled': true,
      'url': 'https://api.example.com/health',
      'lastStatus': 'ok',
    });
    expect(cfg.enabled, isTrue);
    expect(cfg.hasUrl, isTrue);
    expect(cfg.targets, hasLength(1));
    expect(cfg.url, 'https://api.example.com/health');
    expect(cfg.targets.first.lastStatus, 'ok');
  });

  test('multiple urls from text', () {
    final cfg = UptimeMonitorConfig.fromUrlsText(
      enabled: true,
      text: 'https://a.example.com/health\nhttps://b.example.com/ok\nnot-a-url',
    );
    expect(cfg.validTargets, hasLength(2));
    expect(cfg.urlsText, contains('a.example.com'));
    expect(cfg.toJson()['targets'], hasLength(3));
  });

  test('fromUrlsText keeps prior probe results for same url', () {
    final prev = [
      const UptimeTarget(url: 'https://a.example.com/health', lastStatus: 'ok', lastLatencyMs: 12),
    ];
    final cfg = UptimeMonitorConfig.fromUrlsText(
      enabled: true,
      text: 'https://a.example.com/health\nhttps://b.example.com/health',
      previous: prev,
    );
    expect(cfg.targets.first.lastStatus, 'ok');
    expect(cfg.targets.first.lastLatencyMs, 12);
    expect(cfg.targets[1].lastStatus, isNull);
  });

  test('round-trip multi target json', () {
    final cfg = UptimeMonitorConfig(
      enabled: true,
      targets: const [
        UptimeTarget(url: 'https://a.example.com/health', lastStatus: 'ok'),
        UptimeTarget(url: 'https://b.example.com/health', lastStatus: 'down'),
      ],
    );
    final again = UptimeMonitorConfig.fromJson(cfg.toJson());
    expect(again.targets, hasLength(2));
    expect(again.targets[1].lastStatus, 'down');
  });

  test('legacy targets default expectedReachability to public', () {
    final t = UptimeTarget.fromJson({'url': 'https://mobileserver.epa.gov.kw'});
    expect(t.expectedReachability, kUptimeReachabilityPublic);
    expect(t.note, isNull);
  });

  test('fromUrlsText keeps geo-restricted mark and note for the same url', () {
    final prev = [
      const UptimeTarget(
        url: 'https://mobileserver.epa.gov.kw',
        expectedReachability: kUptimeReachabilityGeoRestricted,
        note: 'Kuwait-only',
        lastStatus: 'probe_unreachable',
      ),
    ];
    final cfg = UptimeMonitorConfig.fromUrlsText(
      enabled: true,
      text: 'https://mobileserver.epa.gov.kw\nhttps://public.example.com',
      previous: prev,
    );
    expect(cfg.targets.first.expectedReachability, kUptimeReachabilityGeoRestricted);
    expect(cfg.targets.first.note, 'Kuwait-only');
    expect(cfg.targets.first.lastStatus, 'probe_unreachable');
    expect(cfg.targets[1].expectedReachability, kUptimeReachabilityPublic);
  });

  test('learnUptimeGeoRestricted marks public targets after probe_unreachable', () {
    const target = UptimeTarget(url: 'https://mobileserver.epa.gov.kw');
    final learned = learnUptimeGeoRestricted(target, status: kUptimeStatusProbeUnreachable);
    expect(learned.expectedReachability, kUptimeReachabilityGeoRestricted);
    expect(learned.note, contains('Learned'));
    expect(learnUptimeGeoRestricted(target, status: 'down').expectedReachability, kUptimeReachabilityPublic);
  });

  test('uptimeHomeBadge maps last status to All up / Down / Expected', () {
    expect(
      uptimeHomeBadge(const UptimeMonitorConfig(enabled: false, targets: [
        UptimeTarget(url: 'https://a.example.com', lastStatus: 'ok'),
      ])),
      isNull,
    );
    expect(
      uptimeHomeBadge(const UptimeMonitorConfig(enabled: true, targets: [
        UptimeTarget(url: 'https://a.example.com', lastStatus: 'ok'),
      ]))?.label,
      kUptimeHomeBadgeAllUp,
    );
    expect(
      uptimeHomeBadge(const UptimeMonitorConfig(enabled: true, targets: [
        UptimeTarget(url: 'https://a.example.com', lastStatus: 'down'),
      ]))?.label,
      kUptimeHomeBadgeDown,
    );
    expect(
      uptimeHomeBadge(const UptimeMonitorConfig(enabled: true, targets: [
        UptimeTarget(
          url: 'https://mobileserver.epa.gov.kw',
          lastStatus: kUptimeStatusProbeUnreachable,
          expectedReachability: kUptimeReachabilityGeoRestricted,
        ),
      ]))?.label,
      kUptimeHomeBadgeExpected,
    );
  });

  test('probe_unreachable is not an alert and is not an outage', () {
    expect(uptimeShouldAlert(previousStatus: 'confirming', newStatus: kUptimeStatusProbeUnreachable), isFalse);
    expect(uptimeShouldAlert(previousStatus: 'ok', newStatus: kUptimeStatusProbeUnreachable), isFalse);
    expect(
      uptimeShouldStartConfirm(
        previousStatus: kUptimeStatusProbeUnreachable,
        reachable: false,
        confirmInFlight: false,
      ),
      isFalse,
    );
    expect(
      uptimeShouldStartConfirm(
        previousStatus: kUptimeStatusProbeUnreachable,
        reachable: false,
        confirmInFlight: false,
        allowFromExpected: true,
      ),
      isTrue,
    );
    final samples = [
      UptimeProbeSample(
        url: 'https://mobileserver.epa.gov.kw',
        status: kUptimeStatusProbeUnreachable,
        checkedAt: DateTime.utc(2026, 12, 6, 10),
      ),
    ];
    expect(collapseUptimeOutages(samples), isEmpty);
    expect(uptimeStatusLabel(kUptimeStatusProbeUnreachable), 'Expected (region)');
  });

  test('timeout + device successes stay probe-unreachable; no successes go down', () {
    expect(
      uptimeRegionAwareStatus(
        probeStatus: 'timeout',
        probeDetail: 'TimeoutException after 10s (no response from this server)',
        expectedReachability: kUptimeReachabilityPublic,
        deviceSuccessesLastHour: 500,
        fallbackStatus: 'down',
      ),
      kUptimeStatusProbeUnreachable,
    );
    expect(
      uptimeRegionAwareStatus(
        probeStatus: 'timeout',
        probeDetail: 'TimeoutException after 10s',
        expectedReachability: kUptimeReachabilityPublic,
        deviceSuccessesLastHour: 0,
        fallbackStatus: 'down',
      ),
      'down',
    );
    expect(
      uptimeRegionAwareStatus(
        probeStatus: 'timeout',
        probeDetail: 'Connection refused',
        expectedReachability: kUptimeReachabilityGeoRestricted,
        deviceSuccessesLastHour: 0,
        fallbackStatus: 'down',
      ),
      kUptimeStatusProbeUnreachable,
    );
    expect(
      uptimeRegionAwareStatus(
        probeStatus: 'fail',
        probeDetail: 'DNS failed: Failed host lookup',
        expectedReachability: kUptimeReachabilityPublic,
        deviceSuccessesLastHour: 500,
        fallbackStatus: 'down',
      ),
      'down',
    );
  });

  test('geo-restricted device health pages only on collapsed multi-device server fails', () {
    expect(
      uptimeDeviceOutage(const UptimeDeviceSnapshot(successes: 4, serverFails: 40, failDevices: 8)),
      isFalse,
    );
    expect(
      uptimeDeviceOutage(const UptimeDeviceSnapshot(successes: 0, serverFails: 9, failDevices: 4)),
      isFalse,
    );
    expect(
      uptimeDeviceOutage(const UptimeDeviceSnapshot(successes: 0, serverFails: 12, failDevices: 1)),
      isFalse,
    );
    expect(
      uptimeDeviceOutage(const UptimeDeviceSnapshot(successes: 0, serverFails: 12, failDevices: 3)),
      isTrue,
    );
    expect(
      uptimeGeoRestrictedDeviceStatus(
        previousStatus: kUptimeStatusProbeUnreachable,
        snap: const UptimeDeviceSnapshot(successes: 20, serverFails: 30, failDevices: 6),
      ),
      kUptimeStatusProbeUnreachable,
    );
    expect(
      uptimeGeoRestrictedDeviceStatus(
        previousStatus: kUptimeStatusProbeUnreachable,
        snap: const UptimeDeviceSnapshot(),
      ),
      kUptimeStatusProbeUnreachable,
    );
    expect(
      uptimeGeoRestrictedDeviceStatus(
        previousStatus: kUptimeStatusProbeUnreachable,
        snap: const UptimeDeviceSnapshot(serverFails: 12, failDevices: 3),
      ),
      'confirming',
    );
    expect(
      uptimeGeoRestrictedDeviceStatus(
        previousStatus: 'down',
        snap: const UptimeDeviceSnapshot(serverFails: 12, failDevices: 3),
      ),
      'down',
    );
    expect(
      uptimeStatusIsExpected('confirming', expectedReachability: kUptimeReachabilityGeoRestricted),
      isFalse,
    );
    expect(
      uptimeStatusIsExpected('down', expectedReachability: kUptimeReachabilityGeoRestricted),
      isFalse,
    );
  });

  test('collapseUptimeOutages merges consecutive unavailable probes', () {
    final samples = [
      UptimeProbeSample(
        url: 'https://a.example.com',
        status: 'ok',
        checkedAt: DateTime.utc(2026, 1, 1, 10),
      ),
      UptimeProbeSample(
        url: 'https://a.example.com',
        status: 'confirming',
        checkedAt: DateTime.utc(2026, 1, 1, 10, 10),
        detail: 'timeout',
      ),
      UptimeProbeSample(
        url: 'https://a.example.com',
        status: 'down',
        checkedAt: DateTime.utc(2026, 1, 1, 10, 16),
        detail: 'handshake',
      ),
      UptimeProbeSample(
        url: 'https://a.example.com',
        status: 'ok',
        checkedAt: DateTime.utc(2026, 1, 1, 10, 30),
      ),
    ];
    final outages = collapseUptimeOutages(samples);
    expect(outages, hasLength(1));
    expect(outages.first.startedAt, DateTime.utc(2026, 1, 1, 10, 10));
    expect(outages.first.endedAt, DateTime.utc(2026, 1, 1, 10, 30));
    expect(outages.first.probeCount, 2);
    expect(outages.first.lastDetail, 'handshake');
  });

  test('collapseUptimeOutages keeps ongoing outage open', () {
    final samples = [
      UptimeProbeSample(
        url: 'https://a.example.com',
        status: 'down',
        checkedAt: DateTime.utc(2026, 1, 1, 12),
      ),
    ];
    final outages = collapseUptimeOutages(samples);
    expect(outages.single.ongoing, isTrue);
    expect(outages.single.endedAt, isNull);
  });

  test('uptimeHistoryStats computes uptime percent', () {
    final samples = [
      UptimeProbeSample(
        url: 'https://a.example.com',
        status: 'down',
        checkedAt: DateTime.utc(2026, 1, 1, 0),
      ),
      UptimeProbeSample(
        url: 'https://a.example.com',
        status: 'ok',
        checkedAt: DateTime.utc(2026, 1, 1, 1),
      ),
    ];
    final outages = collapseUptimeOutages(samples);
    final stats = uptimeHistoryStats(
      samples: samples,
      outages: outages,
      days: 1,
      now: DateTime.utc(2026, 1, 2),
    );
    expect(stats['outageCount'], 1);
    expect(stats['downMs'], greaterThan(0));
    expect((stats['uptimePercent'] as num) < 100, isTrue);
  });
}
