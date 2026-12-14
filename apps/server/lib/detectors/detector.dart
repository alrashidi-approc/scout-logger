class RollupHour {
  const RollupHour({
    required this.receiveHour,
    this.events = 0,
    this.errors = 0,
    this.crashes = 0,
    this.sessions = 0,
    this.country = '',
    this.networkTotal = 0,
    this.routeCalls = 0,
  });

  final DateTime receiveHour;
  final int events;
  final int errors;
  final int crashes;
  final int sessions;
  final String country;
  final int networkTotal;
  final int routeCalls;

  /// Stored events plus healthy calls the SDK counted but did not upload.
  int get volume {
    final extra = routeCalls - networkTotal;
    return events + (extra > 0 ? extra : 0);
  }
}

class Detection {
  const Detection({
    required this.detector,
    required this.fingerprint,
    required this.title,
    required this.windowStart,
    required this.windowEnd,
    this.severity = 'medium',
    this.payload = const {},
  });

  final String detector;
  final String fingerprint;
  final String title;
  final DateTime windowStart;
  final DateTime windowEnd;
  final String severity;
  final Map<String, dynamic> payload;
}

class DetectorInput {
  const DetectorInput({
    required this.projectId,
    required this.hours,
    this.settings = const {},
  });

  final String projectId;
  final List<RollupHour> hours;
  final Map<String, dynamic> settings;
}

abstract class Detector {
  String get name;
  Future<List<Detection>> run(DetectorInput input);
}
