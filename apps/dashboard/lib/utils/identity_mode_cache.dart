import '../services/api_client.dart';
import 'screen_load.dart';

final _identityModes = <String, String>{};
final _identityPending = <String, Future<String>>{};

void invalidateIdentityMode([String? projectId]) {
  if (projectId == null) {
    _identityModes.clear();
    _identityPending.clear();
    return;
  }
  _identityModes.remove(projectId);
  _identityPending.remove(projectId);
}

String _normalizeMode(Object? mode) =>
    mode == 'off' || mode == 'full' || mode == 'hashed' ? '$mode' : 'hashed';

Future<String> loadIdentityMode(String projectId, {ScoutApi? api}) {
  final cached = _identityModes[projectId];
  if (cached != null) return Future.value(cached);
  return _identityPending.putIfAbsent(projectId, () async {
    try {
      final settings =
          await withScreenLoadTimeout((api ?? ScoutApi()).fetchProjectSettings(projectId));
      final mode = _normalizeMode(settings['identityMode']?.toString());
      _identityModes[projectId] = mode;
      return mode;
    } catch (_) {
      _identityModes[projectId] = 'hashed';
      return 'hashed';
    } finally {
      _identityPending.remove(projectId);
    }
  });
}
