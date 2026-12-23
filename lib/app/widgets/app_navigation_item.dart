import 'package:flutter/material.dart';

import '../../configs/theme/app_theme.dart';
import 'app_icon.dart';
import 'app_motion.dart';

class AppNavigationItem extends StatelessWidget {
  const AppNavigationItem({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.vertical = false,
    this.suppressSelectionFill = false,
    this.trailing,
  });

  final String label;
  final IconData icon;
  final bool selected, vertical, suppressSelectionFill;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final motion = AppMotion.of(context);
    final foreground = selected ? colors.onSurface : colors.onSurfaceVariant;
    final symbol = AppIcon(icon, size: vertical ? 22 : 18, color: foreground);
    final text = AnimatedDefaultTextStyle(
      duration: motion.duration(AppMotionTokens.row),
      curve: AppMotionTokens.enterCurve,
      style:
          (vertical ? theme.textTheme.labelSmall : theme.textTheme.bodyMedium)
              ?.copyWith(
                color: foreground,
                fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
              ) ??
          TextStyle(color: foreground),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    return Semantics(
      selected: selected,
      button: true,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Material(
          color: selected && !suppressSelectionFill
              ? colors.surfaceContainerHighest
              : Colors.transparent,
          animationDuration: motion.duration(AppMotionTokens.row),
          shape: AppShapes.control,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: vertical ? 4 : 12,
                vertical: vertical ? 8 : 12,
              ),
              child: ExcludeSemantics(
                child: vertical
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [symbol, const SizedBox(height: 4), text],
                      )
                    : Row(
                        children: [
                          symbol,
                          const SizedBox(width: 12),
                          Expanded(child: text),
                          if (trailing != null) ...[
                            const SizedBox(width: 8),
                            Flexible(fit: FlexFit.loose, child: trailing!),
                          ],
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
