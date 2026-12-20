import '../patterns/journey_event.dart';

List<String> sessionTokens({
  required List<JourneyEvent> events,
  required JourneyContext ctx,
  required Map<String, String> clusterByIssue,
  int cap = 200,
}) {
  final out = <String>[];
  final seen = <String>{};

  void add(String? token) {
    if (token == null || token.isEmpty) return;
    if (seen.add(token) && out.length < cap) out.add(token);
  }

  for (final e in events) {
    if (e.screen != null && e.screen!.isNotEmpty) add('screen:${e.screen}');
    if (e.offline || e.type == 'offline') add('offline');

    final failure = e.type == 'network' && e.isError;
    if (failure && !ctx.isProblemSignal(e)) continue;
    if ((e.type == 'error' || e.type == 'crash') && !ctx.isProblemSignal(e)) continue;

    if (e.type == 'crash') {
      add('crash@${e.screen ?? '/'}');
    } else if (e.type == 'error') {
      final cluster = e.issueId == null ? null : clusterByIssue[e.issueId!];
      add('err:${cluster ?? e.issueId ?? 'unknown'}');
    } else if (e.type == 'network' && e.isError) {
      final method = e.method ?? 'GET';
      final route = e.route ?? '/';
      if (e.failureKind != null && e.failureKind!.isNotEmpty && e.status == null) {
        add('fail:$method $route:${e.failureKind}');
      } else if (e.status != null) {
        add('http:$method $route:${_statusClass(e.status!)}');
      } else {
        add('fail:$method $route:${e.failureKind ?? 'failed'}');
      }
    }

    if (e.slow && e.route != null) add('slow:${e.route}');
    if (e.type == 'stuck' && e.screen != null) add('stuck@${e.screen}');
    if (e.type == 'empty' && e.screen != null) add('empty@${e.screen}');
    if (e.type == 'repeat_request' && e.route != null) add('repeat:${e.route}');
    if (e.type == 'bounce' && e.screen != null) add('bounce@${e.screen}');
    if (e.type == 'flow_abandoned') add('flow_abandoned:${e.screen ?? 'unknown'}');
    if (e.type == 'span' || e.type == 'action') {
      // action tokens only when a name is present on route/screen fields reused by inference
    }
  }
  return out;
}

String _statusClass(int status) {
  if (status >= 500) return '5xx';
  if (status >= 400) return '4xx';
  return '$status';
}
