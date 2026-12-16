import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';

enum ScoutButtonVariant { primary, secondary, onHero, ghost, ghostLink }

class ScoutButton extends StatelessWidget {
  const ScoutButton({
    super.key,
    required this.label,
    this.onPressed,
    this.variant = ScoutButtonVariant.primary,
    this.icon,
    this.expanded = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final ScoutButtonVariant variant;
  final IconData? icon;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final child = Row(
      mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[
          Icon(icon, size: variant == ScoutButtonVariant.ghostLink ? 16 : 18),
          const SizedBox(width: ScoutSpace.s8),
        ],
        Text(label),
      ],
    );

    final button = switch (variant) {
      ScoutButtonVariant.primary => _primary(child, enabled),
      ScoutButtonVariant.secondary => _secondary(child, enabled),
      ScoutButtonVariant.onHero => _onHero(child, enabled),
      ScoutButtonVariant.ghost => _ghost(child, enabled),
      ScoutButtonVariant.ghostLink => _ghostLink(child, enabled),
    };

    return FocusableActionDetector(
      enabled: enabled,
      onShowFocusHighlight: (_) {},
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
          onPressed?.call();
          return null;
        }),
      },
      child: Builder(
        builder: (context) {
          final focused = Focus.of(context).hasFocus;
          return AnimatedContainer(
            duration: ScoutMotion.duration,
            curve: ScoutMotion.curve,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(ScoutRadii.pill),
              boxShadow: focused ? ScoutTokens.light.focusRing : null,
            ),
            child: button,
          );
        },
      ),
    );
  }

  Widget _primary(Widget child, bool enabled) {
    const t = ScoutTokens.light;
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: Material(
        color: t.blue,
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
        elevation: 0,
        shadowColor: const Color(0xB31E4DFF),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
          child: Container(
            height: ScoutSpace.controlHeight,
            padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s24),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(ScoutRadii.pill),
              boxShadow: enabled
                  ? const [
                      BoxShadow(
                        color: Color(0xB31E4DFF),
                        offset: Offset(0, 12),
                        blurRadius: 24,
                        spreadRadius: -12,
                      ),
                    ]
                  : null,
            ),
            child: DefaultTextStyle(
              style: ScoutType.body(color: Colors.white).copyWith(fontWeight: FontWeight.w700),
              child: IconTheme(
                data: const IconThemeData(color: Colors.white),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _secondary(Widget child, bool enabled) {
    const t = ScoutTokens.light;
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: Material(
        color: t.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
          side: BorderSide(color: t.line),
        ),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
          child: Container(
            height: ScoutSpace.controlHeight,
            padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s16),
            alignment: Alignment.center,
            child: DefaultTextStyle(
              style: ScoutType.uiLabel(color: t.ink).copyWith(fontWeight: FontWeight.w700),
              child: IconTheme(data: IconThemeData(color: t.ink), child: child),
            ),
          ),
        ),
      ),
    );
  }

  Widget _onHero(Widget child, bool enabled) {
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
          child: Container(
            height: ScoutSpace.controlHeight,
            padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s24),
            alignment: Alignment.center,
            child: DefaultTextStyle(
              style: ScoutType.body(color: const Color(0xFF1432C8)).copyWith(fontWeight: FontWeight.w700),
              child: IconTheme(
                data: const IconThemeData(color: Color(0xFF1432C8)),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _ghost(Widget child, bool enabled) {
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: Material(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
          child: Container(
            height: ScoutSpace.controlHeight,
            padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s16),
            alignment: Alignment.center,
            child: DefaultTextStyle(
              style: ScoutType.uiLabel(color: Colors.white).copyWith(fontWeight: FontWeight.w600),
              child: IconTheme(data: const IconThemeData(color: Colors.white), child: child),
            ),
          ),
        ),
      ),
    );
  }

  Widget _ghostLink(Widget child, bool enabled) {
    const t = ScoutTokens.light;
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
          side: BorderSide(color: t.line),
        ),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s16),
            alignment: Alignment.center,
            child: DefaultTextStyle(
              style: ScoutType.uiLabel(color: t.blueInk),
              child: IconTheme(data: IconThemeData(color: t.blueInk), child: child),
            ),
          ),
        ),
      ),
    );
  }
}
