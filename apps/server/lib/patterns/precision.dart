double patternPrecision({
  required int useful,
  required int notUseful,
  required int notActionable,
  int duplicate = 0,
}) {
  final denom = useful + notUseful + notActionable;
  if (denom <= 0) return 0;
  return useful / denom;
}

bool patternEligible({
  required double precision,
  required int labeled,
  required int daysOnVersion,
}) =>
    precision >= 0.8 && labeled >= 10 && daysOnVersion >= 14;

bool sharedPromote({required int eligibleProjects}) => eligibleProjects >= 3;

bool sharedDemote({required List<double> projectPrecisions}) =>
    projectPrecisions.where((p) => p < 0.6).length >= 2;

bool patternNoisy(List<int> findingsPerDay) {
  if (findingsPerDay.isEmpty) return false;
  final slice = findingsPerDay.length <= 3 ? findingsPerDay : findingsPerDay.sublist(findingsPerDay.length - 3);
  final avg = slice.reduce((a, b) => a + b) / slice.length;
  return avg > 20;
}
