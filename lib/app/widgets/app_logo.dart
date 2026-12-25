import 'package:flutter/material.dart';

import '../../configs/app_identity.dart';

class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 40});
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final iconSize = size * .82;
    final radius = BorderRadius.circular(size * .24);
    final badgeBackground = isDark ? const Color(0xFF111827) : Colors.white;
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: badgeBackground,
          borderRadius: radius,
          border: Border.all(
            color: theme.colorScheme.outlineVariant.withValues(alpha: .85),
            width: .75,
          ),
          boxShadow: isDark
              ? const []
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: .06),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Center(
            child: SizedBox.square(
              dimension: iconSize,
              child: Image.asset(
                isDark
                    ? 'assets/brand/app_logo_dark.png'
                    : 'assets/brand/app_logo.png',
                semanticLabel: appDisplayName,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.high,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
