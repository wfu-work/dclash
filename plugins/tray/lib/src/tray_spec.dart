import 'dart:typed_data';

import 'tray_menu.dart';

enum TrayMenuTheme { system, light, dark }

enum TrayIconPosition { leading, trailing }

final class TrayIcon {
  const TrayIcon.asset(
    this.asset, {
    this.isTemplate = false,
    this.size = 18,
    this.position = TrayIconPosition.leading,
  });

  final String asset;
  final bool isTemplate;
  final int size;
  final TrayIconPosition position;
}

final class TraySpec {
  const TraySpec({
    required this.icon,
    this.toolTip = '',
    this.menu = const [],
    this.menuTheme = TrayMenuTheme.system,
    this.menuAccent = 0x246fe5,
    this.menuIcons = const {},
  });

  final TrayMenuTheme menuTheme;

  /// RGB, without alpha. Native renderers adjust it for dark backgrounds.
  final int menuAccent;

  /// Immutable, named 48 × 48 alpha masks, shared by all menu levels.
  final Map<String, Uint8List> menuIcons;

  final TrayIcon icon;
  final String toolTip;
  final List<TrayMenuItem> menu;
}
