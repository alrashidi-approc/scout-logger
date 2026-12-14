class RouteHealth {
  const RouteHealth({
    required this.verdict,
    required this.failures,
    required this.installs,
    required this.networks,
    required this.countries,
    required this.successBefore,
    required this.successAfter,
  });

  final String verdict;
  final int failures;
  final int installs;
  final Set<String> networks;
  final Set<String> countries;
  final double successBefore;
  final double successAfter;

  Map<String, dynamic> toJson() => {
        'verdict': verdict,
        'failures': failures,
        'installs': installs,
        'networks': networks.toList()..sort(),
        'countries': countries.toList()..sort(),
        'successBefore': successBefore,
        'successAfter': successAfter,
      };
}

RouteHealth routeHealthVerdict({
  required int failures,
  required int installs,
  required Set<String> networks,
  required Set<String> countries,
  required double successBefore,
  required double successAfter,
  int minInstalls = 20,
}) {
  final spread = networks.length >= 2 || countries.length >= 2;
  final dropped = successAfter <= successBefore * 0.5 && successAfter < successBefore;
  final down = failures > 0 && installs >= minInstalls && spread && dropped;
  return RouteHealth(
    verdict: down ? 'down' : 'isolated',
    failures: failures,
    installs: installs,
    networks: networks,
    countries: countries,
    successBefore: successBefore,
    successAfter: successAfter,
  );
}
