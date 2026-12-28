import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';

class ScoutSearchField extends StatefulWidget {
  const ScoutSearchField({
    super.key,
    required this.hint,
    required this.onSubmitted,
    this.initialValue,
    this.width,
    this.onChanged,
    this.controller,
  });

  final String hint;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String>? onChanged;
  final TextEditingController? controller;
  final String? initialValue;
  final double? width;

  @override
  State<ScoutSearchField> createState() => _ScoutSearchFieldState();
}

class _ScoutSearchFieldState extends State<ScoutSearchField> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final field = Container(
      height: ScoutSpace.controlHeight,
      decoration: BoxDecoration(
        color: t.card,
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
        boxShadow: t.sh1,
      ),
      padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s16),
      child: Row(
        children: [
          Icon(Icons.search_rounded, size: 18, color: t.muted),
          const SizedBox(width: ScoutSpace.s8),
          Expanded(
            child: TextField(
              controller: _controller,
              onSubmitted: widget.onSubmitted,
              onChanged: widget.onChanged,
              style: ScoutType.body(color: t.ink),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: widget.hint,
                hintStyle: ScoutType.body(color: t.muted),
              ),
            ),
          ),
        ],
      ),
    );
    if (widget.width == null) return field;
    return SizedBox(width: widget.width, child: field);
  }
}
