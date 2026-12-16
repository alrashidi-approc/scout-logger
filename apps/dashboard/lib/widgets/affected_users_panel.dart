import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../services/api_client.dart';
import '../theme/app_theme.dart';
import '../utils/user_identity.dart';

/// First N affected users with masked labels; Reveal for owner + Identity=Full.
class AffectedUsersPanel extends StatefulWidget {
  const AffectedUsersPanel({
    super.key,
    required this.projectId,
    required this.users,
    this.totalCount,
    this.shared = false,
  });

  final String projectId;
  final List<Map<String, String?>> users;
  final int? totalCount;
  final bool shared;

  @override
  State<AffectedUsersPanel> createState() => _AffectedUsersPanelState();
}

class _AffectedUsersPanelState extends State<AffectedUsersPanel> {
  String? _identityMode;
  final Set<String> _revealed = {};
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _loadIdentity();
  }

  Future<void> _loadIdentity() async {
    try {
      final settings = await ScoutApi().fetchProjectSettings(widget.projectId);
      final mode = settings['identityMode']?.toString();
      if (!mounted) return;
      setState(() {
        _identityMode = mode == 'off' || mode == 'full' || mode == 'hashed' ? mode : 'hashed';
        _ready = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _identityMode = 'hashed';
        _ready = true;
      });
    }
  }

  bool get _canReveal =>
      !widget.shared && canRevealUserIdentity(widget.projectId, _identityMode);

  Future<void> _reveal(String userId) async {
    if (!_canReveal || _revealed.contains(userId)) return;
    await logIdentityReveal(projectId: widget.projectId, userId: userId);
    if (!mounted) return;
    setState(() => _revealed.add(userId));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.users.isEmpty) return const SizedBox.shrink();
    final total = widget.totalCount ?? widget.users.length;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Affected users',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            const SizedBox(height: 4),
            Text(
              total > widget.users.length
                  ? 'Showing ${widget.users.length} of $total identified accounts'
                  : '$total identified · identity masked by default',
              style: const TextStyle(fontSize: 12, color: AppTheme.muted),
            ),
            const SizedBox(height: 12),
            if (!_ready)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else
              for (final u in widget.users) _row(context, u),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, Map<String, String?> u) {
    final id = u['userId'] ?? '';
    final revealed = _revealed.contains(id);
    final label = revealed
        ? revealUserLabel(
            displayName: u['displayName'],
            email: u['email'],
            username: u['username'],
            phone: u['phone'],
            userId: id,
          )
        : maskUserLabel(
            displayName: u['displayName'],
            email: u['email'],
            username: u['username'],
            phone: u['phone'],
            userId: id,
          );
    final sub = revealed
        ? [
            if (u['email'] != null) u['email'],
            if (u['phone'] != null) u['phone'],
            if (id.isNotEmpty) id,
          ].whereType<String>().join(' · ')
        : shortUserId(id);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          CircleAvatar(
            radius: 14,
            backgroundColor: AppTheme.primary.withValues(alpha: 0.12),
            child: Text(
              (label.isNotEmpty ? label[0] : '?').toUpperCase(),
              style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w800, fontSize: 12),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              onTap: widget.shared || id.isEmpty
                  ? null
                  : () => context.push('/p/${widget.projectId}/users/${Uri.encodeComponent(id)}'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  Text(sub, style: const TextStyle(fontSize: 11, color: AppTheme.muted, fontFamily: 'monospace')),
                ],
              ),
            ),
          ),
          if (_canReveal && !revealed)
            TextButton(
              onPressed: () => _reveal(id),
              child: const Text('Reveal'),
            ),
        ],
      ),
    );
  }
}
