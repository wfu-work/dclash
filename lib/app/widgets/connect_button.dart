import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../domains/core_status.dart';
import 'app_icon.dart';
import 'app_motion.dart';

class ConnectButton extends StatelessWidget {
  const ConnectButton({
    super.key,
    required this.status,
    required this.onPressed,
    this.size = 80,
  });
  final CoreStatus status;
  final VoidCallback? onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final motion = AppMotion.of(context);
    final busy = status == CoreStatus.starting || status == CoreStatus.stopping;
    final running = status == CoreStatus.running;
    final enabled = onPressed != null && !busy;
    final foreground = !enabled
        ? colors.onSurfaceVariant
        : running
        ? colors.onPrimary
        : colors.primary;
    final background = !enabled
        ? colors.surfaceContainerHighest
        : running
        ? colors.primary
        : colors.primaryContainer;
    return Semantics(
      button: true,
      enabled: enabled,
      label: (running ? 'stop' : 'start').tr,
      child: Tooltip(
        message: (running ? 'stop' : 'start').tr,
        child: AppPressScale(
          enabled: enabled,
          pressedScale: 0.94,
          child: AnimatedContainer(
            duration: motion.duration(AppMotionTokens.expandEnter),
            curve: AppMotionTokens.enterCurve,
            width: size,
            height: size,
            decoration: ShapeDecoration(
              shape: const CircleBorder(),
              shadows: running && enabled
                  ? [
                      BoxShadow(
                        color: colors.primary.withValues(alpha: 0.28),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : const [],
            ),
            child: Material(
              color: background,
              animationDuration: motion.duration(AppMotionTokens.expandEnter),
              shape: CircleBorder(
                side: BorderSide(
                  color: colors.primary.withValues(alpha: running ? .28 : .16),
                  width: .5,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onPressed,
                child: Center(
                  child: AnimatedSwitcher(
                    duration: motion.duration(AppMotionTokens.popupEnter),
                    switchInCurve: AppMotionTokens.enterCurve,
                    switchOutCurve: AppMotionTokens.exitCurve,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: ScaleTransition(
                        scale: Tween<double>(
                          begin: 0.86,
                          end: 1.0,
                        ).animate(animation),
                        child: child,
                      ),
                    ),
                    child: busy
                        ? SizedBox.square(
                            key: const ValueKey('connectBusy'),
                            dimension: 26,
                            child: CircularProgressIndicator(
                              color: foreground,
                              strokeWidth: 1.5,
                            ),
                          )
                        : AppIcon(
                            AppIcons.power,
                            key: ValueKey('connectPower:$running'),
                            size: size * .4,
                            color: foreground,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
