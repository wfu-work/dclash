import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../domains/core_status.dart';
import '../../../../platform/port_conflict.dart';
import '../../../../services/core_ports.dart';
import '../../../widgets/app_widgets.dart';
import '../dashboard_controller.dart';
import '../../workspace/workspace_controller.dart';

class StatusCard extends StatelessWidget {
  const StatusCard({
    super.key,
    required this.controller,
    required this.compact,
    this.onOpenProfiles,
  });
  final DashboardController controller;
  final bool compact;
  final VoidCallback? onOpenProfiles;

  void _openProfiles() {
    final callback = onOpenProfiles;
    if (callback != null) {
      callback();
    } else {
      Get.find<WorkspaceController>().select(2);
    }
  }

  @override
  Widget build(BuildContext context) => Obx(() {
    final core = controller.core;
    final status = core.status.value;
    final active = core.running;
    return AppCard(
      key: const ValueKey('dashboardStatusCard'),
      child: _layout(context, core, status, active),
    );
  });

  Widget _layout(
    BuildContext context,
    CoreDashboardPort core,
    CoreStatus status,
    bool active,
  ) {
    final hasProfile = controller.profiles.active != null;
    final trailing = !hasProfile
        ? TextButton.icon(
            onPressed: _openProfiles,
            icon: const AppIcon(AppIcons.addLink, size: 18),
            label: Text('browseProfiles'.tr),
          )
        : _connectionControls(context, active: active, status: status);
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _statusLine(context, status, active),
          const SizedBox(height: 18),
          _identity(context, core, active, includeUptime: false),
          const SizedBox(height: 20),
          _compactControls(context, hasProfile: hasProfile, trailing: trailing),
          if (!hasProfile) ...[const SizedBox(height: 14)],
        ],
      );
    }
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _statusLine(context, status, active),
              const SizedBox(height: 20),
              _identity(context, core, active, includeUptime: true),
            ],
          ),
        ),
        const SizedBox(width: 16),
        trailing,
      ],
    );
  }

  Widget _statusLine(BuildContext context, CoreStatus status, bool active) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text('status'.tr, style: Theme.of(context).textTheme.titleSmall),
              AppPill(
                label: status.name.tr,
                color: status == CoreStatus.failed
                    ? Theme.of(context).colorScheme.error
                    : active
                    ? const Color(0xFF23944D)
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ],
      );

  Widget _identity(
    BuildContext context,
    CoreDashboardPort core,
    bool active, {
    required bool includeUptime,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        active ? 'appTagline'.tr : 'appName'.tr,
        style: Theme.of(
          context,
        ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w500),
      ),
      const SizedBox(height: 6),
      Text(
        active
            ? controller.profiles.active?.name ?? 'appName'.tr
            : 'localMode'.tr,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall,
      ),
      AppAnimatedReveal(
        visible: core.error.value != null || core.portConflict.value != null,
        child: core.portConflict.value != null
            ? Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _portConflictPanel(
                  context,
                  core.portConflict.value!,
                  busy:
                      core.status.value == CoreStatus.starting ||
                      core.status.value == CoreStatus.stopping,
                ),
              )
            : core.error.value == null
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _errorPanel(
                  context,
                  core.error.value!,
                  categoryKey: core.errorCategoryLabel,
                  recovering: core.recovering.value,
                  recoveryAttempt: core.recoveryAttempt.value,
                  recoveryExhausted: core.recoveryExhausted.value,
                ),
              ),
      ),
      if (includeUptime) ...[const SizedBox(height: 22), _uptime(context)],
    ],
  );

  Widget _uptime(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text('uptime'.tr, style: Theme.of(context).textTheme.labelSmall),
      const SizedBox(height: 3),
      Text(
        formatDuration(controller.elapsed.value),
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w400,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    ],
  );

  Widget _compactControls(
    BuildContext context, {
    required bool hasProfile,
    required Widget trailing,
  }) => LayoutBuilder(
    builder: (context, box) {
      final stacked =
          !hasProfile ||
          box.maxWidth < 290 ||
          MediaQuery.textScalerOf(context).scale(14) > 18;
      if (stacked) {
        return Column(
          key: const ValueKey('dashboardStatusControls'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _uptime(context),
            const SizedBox(height: 10),
            Align(alignment: Alignment.centerRight, child: trailing),
          ],
        );
      }
      return Row(
        key: const ValueKey('dashboardStatusControls'),
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [_uptime(context), const Spacer(), trailing],
      );
    },
  );

  Widget _connectionControls(
    BuildContext context, {
    required bool active,
    required CoreStatus status,
  }) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      ConnectButton(
        size: compact ? 68 : 80,
        status: status,
        onPressed:
            status == CoreStatus.starting || status == CoreStatus.stopping
            ? null
            : () => _toggle(context),
      ),
    ],
  );

  Widget _portConflictPanel(
    BuildContext context,
    PortConflictInfo conflict, {
    required bool busy,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final titleKey = conflict.isControllerPort
        ? 'portConflictControllerTitle'
        : 'portConflictMixedTitle';
    final occupant = conflict.formattedOccupant;
    final detail = occupant != null
        ? 'portConflictMessageWithProcess'.trParams({
            'process': occupant,
            'port': '${conflict.port}',
          })
        : 'portConflictMessageGeneric'.trParams({'port': '${conflict.port}'});
    final suggested = conflict.suggestedPort;
    return Container(
      key: const ValueKey('dashboardPortConflictPanel'),
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.error.withValues(alpha: .3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIcon(AppIcons.warning, size: 18, color: colors.error),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  titleKey.trParams({'port': '${conflict.port}'}),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onErrorContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  detail,
                  maxLines: 5,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onErrorContainer,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (suggested != null)
                      FilledButton.icon(
                        key: const ValueKey('dashboardSwitchPortAction'),
                        onPressed: busy
                            ? null
                            : () => _switchPort(context, conflict, suggested),
                        icon: const AppIcon(AppIcons.refresh, size: 15),
                        label: Text(
                          'portConflictSwitchTo'.trParams({
                            'port': '$suggested',
                          }),
                        ),
                      ),
                    OutlinedButton(
                      key: const ValueKey('dashboardCustomPortAction'),
                      onPressed: busy
                          ? null
                          : () => _promptCustomPort(context, conflict),
                      child: Text('portConflictCustomPort'.tr),
                    ),
                    TextButton(
                      key: const ValueKey('dashboardRetryConnectAction'),
                      onPressed: busy ? null : () => _retryConnect(context),
                      child: Text('portConflictRetry'.tr),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorPanel(
    BuildContext context,
    String message, {
    String? categoryKey,
    bool recovering = false,
    int recoveryAttempt = 0,
    bool recoveryExhausted = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.error.withValues(alpha: .3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIcon(AppIcons.error, size: 18, color: colors.error),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (categoryKey ?? 'connectionError').tr,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: colors.onErrorContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                SelectableText(
                  message,
                  maxLines: 5,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.onErrorContainer,
                  ),
                ),
                if (recovering) ...[
                  const SizedBox(height: 6),
                  Text(
                    'coreRecoveryAttempt'.trParams({
                      'attempt': '$recoveryAttempt',
                      'max': '3',
                    }),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ] else if (recoveryExhausted) ...[
                  const SizedBox(height: 6),
                  Text(
                    'coreRecoveryStopped'.tr,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggle(BuildContext context) async {
    try {
      await controller.toggle();
    } on Object catch (error) {
      if (context.mounted) showAppError(context, error);
    }
  }

  Future<void> _retryConnect(BuildContext context) async {
    try {
      await controller.retryConnect();
    } on Object catch (error) {
      if (context.mounted) showAppError(context, error);
    }
  }

  Future<void> _switchPort(
    BuildContext context,
    PortConflictInfo conflict,
    int newPort,
  ) async {
    try {
      await controller.switchConflictPort(conflict, newPort);
      if (context.mounted) {
        AppMessage.success(
          context,
          'portConflictSwitched'.trParams({'port': '$newPort'}),
        );
      }
    } on Object catch (error) {
      if (context.mounted) showAppError(context, error);
    }
  }

  Future<void> _promptCustomPort(
    BuildContext context,
    PortConflictInfo conflict,
  ) async {
    final fallback =
        conflict.suggestedPort ??
        (conflict.port < 65535 ? conflict.port + 1 : 7891);
    final raw = await AppDialogs.prompt(
      context,
      title: 'portConflictPromptTitle'.tr,
      initialValue: '$fallback',
      hint: 'portConflictPromptHint'.tr,
    );
    if (raw == null || !context.mounted) return;
    final parsed = int.tryParse(raw.trim());
    if (parsed == null || parsed < 1 || parsed > 65535) {
      AppMessage.error(context, 'portConflictInvalidPort'.tr);
      return;
    }
    await _switchPort(context, conflict, parsed);
  }
}
