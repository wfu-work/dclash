import 'package:flutter/material.dart';

import '../../configs/theme/app_theme.dart';
import 'app_icon.dart';
import 'app_motion.dart';

/// Compact desktop top status/breadcrumb bar that sits outside the floating
/// card in floating mode and merges into the docked canvas header when off.
class AppWorkspaceTopBar extends StatelessWidget {
  const AppWorkspaceTopBar({
    required this.icon,
    required this.items,
    this.trailing,
    this.floating = true,
    super.key,
  });

  final IconData icon;
  final List<String> items;
  final Widget? trailing;
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final baseStyle = theme.textTheme.labelMedium;
    final motion = AppMotion.of(context);
    final horizontalPadding = floating
        ? const EdgeInsets.fromLTRB(6, 6, 12, 6)
        : const EdgeInsets.fromLTRB(16, 6, 16, 6);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 38),
      child: AnimatedPadding(
        duration: motion.duration(AppMotionTokens.layout),
        curve: AppMotionTokens.enterCurve,
        padding: horizontalPadding,
        child: Row(
          children: [
            AppIcon(icon, size: 15, color: colors.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Row(
                children: [
                  for (var i = 0; i < items.length; i++) ...[
                    if (i > 0)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: AppIcon(
                          AppIcons.chevronRight,
                          size: 13,
                          color: colors.outline,
                        ),
                      ),
                    Flexible(
                      flex: i == items.length - 1 ? 2 : 1,
                      fit: FlexFit.loose,
                      child: Text(
                        items[i],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: baseStyle?.copyWith(
                          color: i == items.length - 1
                              ? colors.onSurface
                              : colors.onSurfaceVariant,
                          fontWeight: i == items.length - 1
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
          ],
        ),
      ),
    );
  }
}

class AppWorkspaceSurface extends StatelessWidget {
  const AppWorkspaceSurface({
    required this.child,
    required this.desktop,
    this.floating = true,
    this.topBar,
    super.key,
  });

  final Widget child;
  final bool desktop;
  final bool floating;
  final Widget? topBar;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final motion = AppMotion.of(context);
    final duration = motion.duration(AppMotionTokens.layout);
    if (!desktop) {
      return Material(
        key: const ValueKey('workspaceContentSurface'),
        color: colors.surface,
        clipBehavior: Clip.none,
        child: child,
      );
    }
    if (floating) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?topBar,
          Expanded(
            child: AnimatedPadding(
              duration: duration,
              curve: AppMotionTokens.enterCurve,
              padding: EdgeInsets.fromLTRB(0, topBar == null ? 8 : 0, 10, 10),
              child: Material(
                key: const ValueKey('workspaceContentSurface'),
                // In floating desktop mode, the rounded card sits over the
                // softer window backdrop with breathing margins on the right
                // and bottom, leaving the top status bar outside the card.
                color: colors.surfaceContainerHigh,
                animationDuration: duration,
                shape: AppShapes.workspace.copyWith(
                  side: BorderSide(color: colors.outlineVariant, width: .5),
                ),
                clipBehavior: Clip.antiAlias,
                child: child,
              ),
            ),
          ),
        ],
      );
    }
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: colors.outlineVariant, width: .5),
        ),
      ),
      child: Material(
        key: const ValueKey('workspaceContentSurface'),
        // In docked desktop mode, the content surface runs flush edge-to-edge
        // with a hairline sidebar divider and the top bar inside the surface.
        color: colors.surfaceContainerHigh,
        animationDuration: duration,
        clipBehavior: Clip.none,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (topBar != null) ...[
              topBar!,
              Divider(height: .5, thickness: .5, color: colors.outlineVariant),
            ],
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}
