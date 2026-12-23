import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../configs/app_services.dart';
import '../../../configs/app_services_bridge.dart';
import '../../../configs/theme/app_theme.dart';
import '../../../services/core_service.dart';
import '../../widgets/app_navigation_item.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/app_workspace_surface.dart';
import '../dashboard/dashboard_view.dart';
import '../dashboard/dashboard_dependencies.dart';
import '../profiles/profiles_dependencies.dart';
import '../profiles/profiles_view.dart';
import '../proxies/proxies_dependencies.dart';
import '../proxies/proxies_view.dart';
import '../tools/tools_view.dart';
import '../tools/tools_dependencies.dart';
import 'workspace_controller.dart';

class WorkspaceView extends GetView<WorkspaceController> {
  const WorkspaceView({super.key, this.services});
  final AppServices? services;
  static const labels = ['home', 'proxies', 'profiles', 'tools'];
  static const icons = [
    AppIcons.dashboard,
    AppIcons.globe,
    // Keep the workspace navigation on the same open Lucide outline family.
    // Layers communicates assembled proxy configuration more clearly than a
    // document glyph, while terminal gives the tools area a distinct,
    // technical entry point without the heavier briefcase silhouette.
    AppIcons.layers,
    AppIcons.terminal,
  ];
  AppServices get _dependencies => services ?? appServicesFromGetX();

  List<Widget> get _pages => [
    DashboardView(
      dependencies: DashboardDependencies.fromAppServices(_dependencies),
      onOpenSettings: controller.openSettings,
      onOpenProfiles: () => controller.select(2),
      onOpenProxies: () => controller.select(1),
      onOpenConnections: () => controller.select(3),
    ),
    ProxiesView(
      dependencies: ProxiesDependencies.fromAppServices(_dependencies),
    ),
    ProfilesView(
      dependencies: ProfilesDependencies.fromAppServices(_dependencies),
    ),
    ToolsView(dependencies: ToolsDependencies.fromAppServices(_dependencies)),
  ];

  @override
  Widget build(BuildContext context) {
    final pages = _pages;
    final core = _dependencies.core;
    return CallbackShortcuts(
      bindings: {
        for (var i = 0; i < labels.length; i++) ...{
          SingleActivator(
            [
              LogicalKeyboardKey.digit1,
              LogicalKeyboardKey.digit2,
              LogicalKeyboardKey.digit3,
              LogicalKeyboardKey.digit4,
            ][i],
            meta: true,
          ): () =>
              controller.select(i),
          SingleActivator(
            [
              LogicalKeyboardKey.digit1,
              LogicalKeyboardKey.digit2,
              LogicalKeyboardKey.digit3,
              LogicalKeyboardKey.digit4,
            ][i],
            control: true,
          ): () =>
              controller.select(i),
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: LayoutBuilder(
            builder: (context, box) {
              final desktop = box.maxWidth >= 840;
              return SafeArea(
                // On desktop the main surface is allowed to paint beneath the
                // transparent macOS titlebar. The sidebar keeps its own safe
                // inset so the traffic lights remain unobstructed.
                top: !desktop,
                bottom: false,
                child: ColoredBox(
                  color: desktop
                      ? Theme.of(context).extension<AppSurfaces>()!.window
                      : Theme.of(context).colorScheme.surface,
                  child: Column(
                    children: [
                      if (const bool.fromEnvironment('DC_PREVIEW'))
                        Container(
                          color: Theme.of(context).colorScheme.primaryContainer,
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            vertical: 5,
                            horizontal: 16,
                          ),
                          child: Text(
                            'preview'.tr,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                      Expanded(
                        child: Row(
                          children: [
                            if (desktop)
                              SafeArea(
                                top: true,
                                bottom: false,
                                child: _sidebar(context, core),
                              ),
                            Expanded(
                              child: Obx(() {
                                final index = controller.index.value;
                                final floating =
                                    _dependencies
                                        .settings
                                        .fields['floatingCardLayout'] !=
                                    false;
                                final activeProfile =
                                    _dependencies.profiles.active?.name;
                                return AppWorkspaceSurface(
                                  desktop: desktop,
                                  floating: floating,
                                  topBar: desktop
                                      ? AppWorkspaceTopBar(
                                          key: const ValueKey(
                                            'workspaceTopBar',
                                          ),
                                          icon: icons[index],
                                          items: [
                                            'brandName'.tr,
                                            labels[index].tr,
                                          ],
                                          floating: floating,
                                          trailing: _topBarStatus(
                                            context,
                                            core: core,
                                            profileName: activeProfile,
                                          ),
                                        )
                                      : null,
                                  child: AppContentTransition(
                                    transitionKey: index,
                                    child: IndexedStack(
                                      index: index,
                                      children: [
                                        for (var i = 0; i < pages.length; i++)
                                          controller.visited.contains(i)
                                              ? pages[i]
                                              : const SizedBox.shrink(),
                                      ],
                                    ),
                                  ),
                                );
                              }),
                            ),
                          ],
                        ),
                      ),
                      if (!desktop) _dock(context),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _topBarStatus(
    BuildContext context, {
    required CoreService core,
    required String? profileName,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final summary = profileName != null && profileName.trim().isNotEmpty
        ? '${core.status.value.name.tr} · $profileName'
        : core.status.value.name.tr;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 260),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DecoratedBox(
            decoration: ShapeDecoration(
              shape: const CircleBorder(),
              color: core.running ? const Color(0xFF239464) : colors.outline,
            ),
            child: const SizedBox.square(dimension: 6),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sidebar(BuildContext context, CoreService core) => Container(
    width: 208,
    color: Theme.of(context).extension<AppSurfaces>()!.sidebar,
    padding: const EdgeInsets.fromLTRB(12, 28, 12, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              const AppLogo(size: 36),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'brandName'.tr,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      'dclash',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 30),
        Obx(
          () => AppSlidingNavTrack(
            selectedIndex: controller.index.value,
            itemCount: labels.length,
            itemSpacing: 4,
            child: Column(
              children: [
                for (var i = 0; i < labels.length; i++) ...[
                  if (i > 0) const SizedBox(height: 4),
                  AppNavigationItem(
                    label: labels[i].tr,
                    icon: icons[i],
                    selected: controller.index.value == i,
                    suppressSelectionFill: true,
                    onTap: () => controller.select(i),
                  ),
                ],
              ],
            ),
          ),
        ),
        const Spacer(),
        Obx(() {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
            child: Row(
              children: [
                DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: const CircleBorder(),
                    color: core.running
                        ? const Color(0xFF239464)
                        : Theme.of(context).colorScheme.outline,
                  ),
                  child: const SizedBox.square(dimension: 6),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    core.status.value.name.tr,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          );
        }),
        const Divider(),
        const SizedBox(height: 8),
        AppNavigationItem(
          label: 'settings'.tr,
          icon: AppIcons.settings,
          selected: false,
          onTap: () => controller.openSettings(context),
        ),
      ],
    ),
  );

  Widget _dock(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      border: Border(
        top: BorderSide(
          color: Theme.of(context).colorScheme.outlineVariant,
          width: .5,
        ),
      ),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Obx(
          () => Row(
            children: [
              for (var i = 0; i < labels.length; i++) ...[
                if (i > 0) const SizedBox(width: 4),
                Expanded(
                  child: AppNavigationItem(
                    label: labels[i].tr,
                    icon: icons[i],
                    selected: controller.index.value == i,
                    vertical: true,
                    onTap: () => controller.select(i),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
