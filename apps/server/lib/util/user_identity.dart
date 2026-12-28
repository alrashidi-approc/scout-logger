/// SQL mirrors of the shared identity rules in `scout_models`.
library;

import 'package:scout_models/scout_models.dart' show uuidV4;

export 'package:scout_models/scout_models.dart'
    show installIdFromPayload, userEmailFromPayload, isIdentifiedAppUser, isGuestAppUser;

/// SQL predicate on [events] columns `user_id` and `install_id` (optional table alias).
String identifiedUserSql({String alias = ''}) {
  final p = alias.isEmpty ? '' : '$alias.';
  return '''
${p}user_id IS NOT NULL AND ${p}user_id <> ''
AND (
  (${p}install_id IS NOT NULL AND ${p}user_id <> ${p}install_id)
  OR (${p}install_id IS NULL AND ${p}user_id !~* '${uuidV4.pattern}')
)''';
}

/// Guest events on a device (pre-login anonymous id).
String guestUserSql({String alias = ''}) {
  final p = alias.isEmpty ? '' : '$alias.';
  return '''
${p}user_id IS NOT NULL AND ${p}install_id IS NOT NULL AND ${p}user_id = ${p}install_id''';
}

/// Install ids used by `@uid` in project `@pid`, as a text array.
const userInstallsSql = '''
ARRAY(
  SELECT DISTINCT ui.install_id FROM events ui
  WHERE ui.project_id = @pid AND ui.user_id = @uid::text
    AND ui.install_id IS NOT NULL AND ui.user_id <> ui.install_id
)''';

/// Events of `@uid` plus guest events on the same installs.
/// Guest events carry the install id as `user_id`, so one `= ANY` match
/// covers both and stays on the `(project_id, user_id)` index.
const userOrGuestEventsSql = '''
(user_id = ANY(ARRAY[@uid::text] || $userInstallsSql)
  AND (user_id = @uid::text OR user_id = install_id))''';
