import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../configs/theme/app_theme.dart';
import '../../widgets/app_widgets.dart';
import 'settings_navigation.dart';

/// Desktop settings navigation matching the workspace's compact sidebar.
class SettingsSidebar extends StatelessWidget {
  const SettingsSidebar({
    required this.selected,
    required this.onSelected,
    required this.onBack,
    super.key,
  });

  final SettingsSection selected;
  final ValueChanged<SettingsSection> onSelected;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final surfaces = theme.extension<AppSurfaces>()!;
    return Material(
      color: surfaces.sidebar,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Tooltip(
              message: 'back'.tr,
              child: Semantics(
                button: true,
                label: 'backToApp'.tr,
                child: Material(
                  color: Colors.transparent,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(Radius.circular(8)),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: const ValueKey('settingsBackButton'),
                    onTap: onBack,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          AppIcon(
                            AppIcons.arrowLeft,
                            size: 15,
                            color: theme.colorScheme.onSurface,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'backToApp'.tr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurface,
                                fontSize: 13,
                                height: 1.3,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: ScrollConfiguration(
                // Keep wheel/trackpad scrolling while removing the desktop
                // thumb that competes with the sidebar's visual edge.
                behavior: ScrollConfiguration.of(
                  context,
                ).copyWith(scrollbars: false),
                child: ListView(
                  padding: EdgeInsets.zero,
                  children: [
                    for (
                      var groupIndex = 0;
                      groupIndex < SettingsNavigation.visibleGroups.length;
                      groupIndex++
                    ) ...[
                      if (groupIndex > 0) const SizedBox(height: 10),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
                        child: Text(
                          SettingsNavigation
                              .visibleGroups[groupIndex]
                              .titleKey
                              .tr,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 11,
                            height: 1.2,
                            color: theme.colorScheme.onSurfaceVariant
                                .withValues(alpha: 0.78),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      for (final section
                          in SettingsNavigation
                              .visibleGroups[groupIndex]
                              .sections) ...[
                        _MenuItem(
                          key: ValueKey('settingsMenu:${section.key}'),
                          section: section,
                          selected: section == selected,
                          onTap: () => onSelected(section),
                        ),
                        const SizedBox(height: 2),
                      ],
                    ],
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                'dclash 0.1.0',
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 11,
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: 0.78,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MenuItem extends StatelessWidget {
  const _MenuItem({
    super.key,
    required this.section,
    required this.selected,
    required this.onTap,
  });

  final SettingsSection section;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final motion = AppMotion.of(context);
    final foreground = selected ? colors.onSurface : colors.onSurfaceVariant;
    final duration = motion.duration(AppMotionTokens.row);
    return Semantics(
      selected: selected,
      button: true,
      label: section.titleKey.tr,
      child: Material(
        color: selected ? colors.surfaceContainerHighest : Colors.transparent,
        animationDuration: duration,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(8)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: duration,
                  curve: AppMotionTokens.enterCurve,
                  width: 2.5,
                  height: selected ? 14 : 0,
                  margin: const EdgeInsets.only(right: 6),
                  decoration: BoxDecoration(
                    color: selected ? colors.primary : Colors.transparent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                AppIcon(section.icon, size: 15, color: foreground),
                const SizedBox(width: 8),
                Expanded(
                  child: AnimatedDefaultTextStyle(
                    duration: duration,
                    curve: AppMotionTokens.enterCurve,
                    style:
                        (theme.textTheme.bodySmall ??
                                const TextStyle(fontSize: 13))
                            .copyWith(
                              fontSize: 13,
                              height: 1.3,
                              color: foreground,
                              fontWeight: selected
                                  ? FontWeight.w500
                                  : FontWeight.w400,
                            ),
                    child: Text(
                      section.titleKey.tr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
