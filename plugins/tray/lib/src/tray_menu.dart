typedef TrayMenuItemSelectedCallback = void Function();

enum TrayStatusTone { neutral, busy, success, error }

sealed class TrayMenuItem {
  const TrayMenuItem({this.icon});

  /// Name of a template in the tray specification's menuIcons.
  final String? icon;
}

final class TrayMenuAction extends TrayMenuItem {
  const TrayMenuAction({
    required this.label,
    super.icon,
    this.detail,
    this.statusTone,
    this.enabled = true,
    this.onSelected,
  });

  /// A status header is rendered with a colored indicator and its detail.
  final TrayStatusTone? statusTone;
  final String label;
  final String? detail;
  final bool enabled;
  final TrayMenuItemSelectedCallback? onSelected;
}

final class TrayMenuCheckbox extends TrayMenuItem {
  const TrayMenuCheckbox({
    required this.label,
    super.icon,
    required this.checked,
    this.isSwitch = false,
    this.detail,
    this.enabled = true,
    this.onSelected,
  });

  final String label;
  final bool checked;
  final bool isSwitch;
  final String? detail;
  final bool enabled;
  final TrayMenuItemSelectedCallback? onSelected;
}

final class TrayMenuSubmenu extends TrayMenuItem {
  const TrayMenuSubmenu({
    required this.label,
    super.icon,
    required this.items,
    this.detail,
    this.enabled = true,
  });

  final String label;
  final List<TrayMenuItem> items;
  final String? detail;
  final bool enabled;
}

final class TrayMenuSeparator extends TrayMenuItem {
  const TrayMenuSeparator();
}
