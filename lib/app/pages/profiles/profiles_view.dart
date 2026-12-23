import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../configs/theme/app_theme.dart';
import '../../../domains/clash_profile.dart';
import '../../../services/file_export_service.dart';
import '../../widgets/app_widgets.dart';
import 'profile_builder_view.dart';
import 'profiles_controller.dart';
import 'profiles_dependencies.dart';
import 'widgets/effective_config_view.dart';
import 'widgets/profile_card.dart';
import 'widgets/profile_editor.dart';
import 'widgets/profile_settings_dialog.dart';

class ProfilesView extends GetView<ProfilesController> {
  const ProfilesView({super.key, this.dependencies});

  final ProfilesDependencies? dependencies;

  ProfilesDependencies get _dependencies =>
      dependencies ?? ProfilesDependencies.fromGetX();

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (error) {
      if (context.mounted) showAppError(context, error);
    }
  }

  Future<void> _import(BuildContext context, String source) =>
      _run(context, () async {
        switch (source) {
          case 'url':
            final url = await AppDialogs.prompt(
              context,
              title: 'profileImportUrl'.tr,
              hint: 'https://example.com/subscribe',
            );
            if (url != null && url.trim().isNotEmpty) {
              await controller.importUrl(url.trim(), '');
            }
          case 'file':
            await controller.importFile();
          case 'clipboard':
            await controller.importClipboard();
          case 'custom':
            final draft = await showDialog<ProfileDraft>(
              context: context,
              builder: (_) => ProfileEditor(
                title: 'profileCreate'.tr,
                name: '',
                content:
                    'proxies: []\nproxy-groups: []\nrules:\n  - MATCH,DIRECT\n',
              ),
            );
            if (draft != null) {
              await controller.save(name: draft.name, content: draft.content);
            }
        }
      });

  Future<void> _action(
    BuildContext context,
    ClashProfile profile,
    String action,
  ) => _run(context, () async {
    switch (action) {
      case 'refresh':
        await controller.refreshProfile(profile);
      case 'duplicate':
        await controller.duplicate(profile);
      case 'builder':
        final content = await controller.profiles.readContent(profile);
        if (!context.mounted) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => ProfileBuilderView(
              profile: profile,
              initialContent: content,
              resources: _dependencies.resources,
              onSave: (content) => controller.save(
                id: profile.id,
                name: profile.name,
                content: content,
              ),
            ),
          ),
        );
      case 'edit':
        final content = await controller.profiles.readContent(profile);
        if (!context.mounted) return;
        final draft = await showDialog<ProfileDraft>(
          context: context,
          builder: (_) => ProfileEditor(
            title: 'profileAction_edit'.tr,
            name: profile.name,
            content: content,
          ),
        );
        if (draft != null) {
          await controller.save(
            id: profile.id,
            name: draft.name,
            content: draft.content,
          );
        }
      case 'script':
        final draft = await showDialog<ProfileDraft>(
          context: context,
          builder: (_) => ProfileEditor(
            title: 'profileAction_script'.tr,
            name: profile.name,
            content: profile.script,
            script: true,
          ),
        );
        if (draft != null) {
          await controller.updateProfile(
            profile.copyWith(script: draft.content),
          );
        }
      case 'settings':
        final updated = await showDialog<ClashProfile>(
          context: context,
          builder: (_) => ProfileSettingsDialog(
            profile: profile,
            scripts: _dependencies.scripts?.scripts.toList() ?? const [],
          ),
        );
        if (updated != null) await controller.updateProfile(updated);
      case 'effective':
        final effective = await controller.effectiveConfig(profile);
        if (!context.mounted) return;
        await showDialog<void>(
          context: context,
          builder: (_) => EffectiveConfigView(
            name: profile.name,
            displayContent: effective.displayContent,
            exportContent: effective.exportContent,
            onExport: () =>
                controller.exportEffectiveConfig(profile, effective),
          ),
        );
      case 'effectiveExport':
        final effective = await controller.effectiveConfig(profile);
        final exported = await controller.exportEffectiveConfig(
          profile,
          effective,
        );
        if (exported && context.mounted) {
          _message(context, 'featureExported'.tr);
        }
      case 'export':
        final content = await controller.profiles.readContent(profile);
        final exported = await const FileExportService().saveText(
          dialogTitle: 'profileAction_export'.tr,
          fileName: '${FileExportService.sanitizeFileName(profile.name)}.yaml',
          content: content,
          extension: 'yaml',
        );
        if (exported && context.mounted) {
          _message(context, 'featureExported'.tr);
        }
      case 'copy':
        final content = await controller.profiles.readContent(profile);
        await Clipboard.setData(ClipboardData(text: content));
        if (context.mounted) _message(context, 'featureCopied'.tr);
      case 'remove':
        final active = controller.profiles.activeId.value == profile.id;
        final confirmed = await AppDialogs.confirm(
          context,
          title: 'profileAction_remove'.tr,
          message:
              (active && controller.coreActive
                      ? 'profileRemoveActiveConfirm'
                      : 'profileRemoveConfirm')
                  .trParams({'name': profile.name}),
        );
        if (confirmed) await controller.remove(profile);
    }
  });

  void _message(BuildContext context, String text) =>
      AppMessage.success(context, text);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final border = BorderSide(color: colors.outlineVariant, width: .6);
    final menuShadow = colors.brightness == Brightness.dark
        ? Colors.black.withValues(alpha: .30)
        : Colors.black.withValues(alpha: .10);
    final menuItemStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
      alignment: AlignmentDirectional.centerStart,
      shape: const WidgetStatePropertyAll(AppShapes.control),
      textStyle: WidgetStatePropertyAll(theme.textTheme.bodyMedium),
      foregroundColor: WidgetStatePropertyAll(colors.onSurface),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.hovered) ||
                states.contains(WidgetState.focused)
            ? colors.surfaceContainer
            : Colors.transparent,
      ),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return AppPage(
      title: 'featureProfiles'.tr,
      subtitle: 'profileSubtitle'.tr,
      scroll: false,
      actions: [
        Obx(() {
          final busy = controller.busy.contains('import');
          return MenuAnchor(
            alignmentOffset: const Offset(0, 4),
            consumeOutsideTap: true,
            style: MenuStyle(
              backgroundColor: WidgetStatePropertyAll(
                colors.surfaceContainerHigh,
              ),
              surfaceTintColor: const WidgetStatePropertyAll(
                Colors.transparent,
              ),
              elevation: const WidgetStatePropertyAll(3),
              shadowColor: WidgetStatePropertyAll(menuShadow),
              shape: WidgetStatePropertyAll(
                AppShapes.card.copyWith(side: border),
              ),
              padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
            ),
            menuChildren: [
              MenuItemButton(
                style: menuItemStyle,
                leadingIcon: const AppIcon(AppIcons.link, size: 16),
                onPressed: () => _import(context, 'url'),
                child: Text('profileImportUrl'.tr),
              ),
              MenuItemButton(
                style: menuItemStyle,
                leadingIcon: const AppIcon(AppIcons.fileOpen, size: 16),
                onPressed: () => _import(context, 'file'),
                child: Text('profileImportFile'.tr),
              ),
              MenuItemButton(
                style: menuItemStyle,
                leadingIcon: const AppIcon(AppIcons.copy, size: 16),
                onPressed: () => _import(context, 'clipboard'),
                child: Text('profileImportClipboard'.tr),
              ),
              MenuItemButton(
                style: menuItemStyle,
                leadingIcon: const AppIcon(AppIcons.edit, size: 16),
                onPressed: () => _import(context, 'custom'),
                child: Text('profileCreate'.tr),
              ),
            ],
            builder: (context, menuController, child) => Tooltip(
              message: 'profileAdd'.tr,
              child: FilledButton.icon(
                key: const ValueKey('profileAddAction'),
                onPressed: busy
                    ? null
                    : () => menuController.isOpen
                          ? menuController.close()
                          : menuController.open(),
                icon: busy
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const AppIcon(AppIcons.add, size: 16),
                label: Text(
                  'profileAdd'.tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          );
        }),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppSearchField(
            onChanged: (value) => controller.query.value = value,
            hint: 'profileSearch'.tr,
          ),
          const SizedBox(height: 20),
          Expanded(
            child: Obx(() {
              final profiles = controller.visibleProfiles;
              if (profiles.isEmpty) {
                return AppEmpty(
                  icon: AppIcons.layers,
                  title: controller.query.value.isNotEmpty
                      ? 'featureNoResults'.tr
                      : 'profileEmpty'.tr,
                  message: 'profileEmptyHint'.tr,
                  action: TextButton.icon(
                    onPressed: () => _import(context, 'url'),
                    icon: const AppIcon(AppIcons.addLink),
                    label: Text('profileImportUrl'.tr),
                  ),
                );
              }
              return LayoutBuilder(
                builder: (context, constraints) {
                  Widget card(BuildContext context, int index) {
                    final profile = profiles[index];
                    return Obx(
                      () => ProfileCard(
                        profile: profile,
                        active:
                            controller.profiles.activeId.value == profile.id,
                        busy:
                            controller.busy.contains(profile.id) ||
                            controller.profiles.updating.contains(profile.id),
                        onActivate: () =>
                            _run(context, () => controller.activate(profile)),
                        onAction: (action) => _action(context, profile, action),
                      ),
                    );
                  }

                  if (constraints.maxWidth < 600 ||
                      MediaQuery.textScalerOf(context).scale(14) > 17.5) {
                    return ListView.separated(
                      itemCount: profiles.length,
                      itemBuilder: card,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                    );
                  }
                  return GridView.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: (constraints.maxWidth / 360)
                          .floor()
                          .clamp(1, 4),
                      mainAxisExtent: 300,
                      crossAxisSpacing: 16,
                      mainAxisSpacing: 16,
                    ),
                    itemCount: profiles.length,
                    itemBuilder: card,
                  );
                },
              );
            }),
          ),
        ],
      ),
    );
  }
}
