import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../theme/app_theme.dart';

class RolesSettings extends StatefulWidget {
  const RolesSettings({super.key, required this.projectId});
  final String projectId;

  @override
  State<RolesSettings> createState() => _RolesSettingsState();
}

class _RolesSettingsState extends State<RolesSettings> {
  final _api = ScoutApi();
  List<Map<String, dynamic>> _roles = [];
  List<String> _roleList = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final body = await _api.fetchRoles(widget.projectId);
      if (!mounted) return;
      setState(() {
        _roles = [
          for (final r in (body['roles'] as List? ?? const [])) Map<String, dynamic>.from(r as Map),
        ];
        _roleList = [for (final r in (body['roleList'] as List? ?? const [])) r.toString()];
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator());
    return RolesPanel(
      roles: _roles,
      roleList: _roleList,
      onConfirm: (roles) async {
        await _api.saveRoles(widget.projectId, roles);
        await _load();
      },
    );
  }
}

class RolesPanel extends StatefulWidget {
  const RolesPanel({
    super.key,
    required this.roles,
    required this.roleList,
    required this.onConfirm,
  });

  final List<Map<String, dynamic>> roles;
  final List<String> roleList;
  final ValueChanged<List<Map<String, String>>> onConfirm;

  @override
  State<RolesPanel> createState() => _RolesPanelState();
}

class _RolesPanelState extends State<RolesPanel> {
  late Map<String, String> _picked = {
    for (final r in widget.roles) '${r['kind']}:${r['key']}': '${r['role'] ?? 'other'}',
  };

  @override
  void didUpdateWidget(covariant RolesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.roles != widget.roles) {
      _picked = {
        for (final r in widget.roles) '${r['kind']}:${r['key']}': '${r['role'] ?? 'other'}',
      };
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Suggestions only. Confirm a role before shared patterns can use it.',
          style: TextStyle(color: AppTheme.muted),
        ),
        const SizedBox(height: 12),
        for (final r in widget.roles)
          ListTile(
            dense: true,
            title: Text('${r['key']}'),
            subtitle: Text(
              '${r['kind']}${r['displayName'] != null ? ' · ${r['displayName']}' : ''}',
              style: const TextStyle(fontSize: 12, color: AppTheme.muted),
            ),
            trailing: DropdownButton<String>(
              value: widget.roleList.contains(_picked['${r['kind']}:${r['key']}'])
                  ? _picked['${r['kind']}:${r['key']}']
                  : (widget.roleList.isEmpty ? null : widget.roleList.first),
              items: [
                for (final role in widget.roleList) DropdownMenuItem(value: role, child: Text(role)),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() => _picked['${r['kind']}:${r['key']}'] = v);
              },
            ),
          ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(
            onPressed: () => widget.onConfirm([
              for (final r in widget.roles)
                {
                  'kind': '${r['kind']}',
                  'key': '${r['key']}',
                  'role': _picked['${r['kind']}:${r['key']}'] ?? '${r['role']}',
                },
            ]),
            child: const Text('Confirm roles'),
          ),
        ),
      ],
    );
  }
}
