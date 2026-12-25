import 'package:dclash_flutter/configs/theme/app_theme.dart';
import 'package:dclash_flutter/domains/core_status.dart';
import 'package:dclash_flutter/domains/proxy_group.dart';
import 'package:dclash_flutter/services/core_service.dart';
import 'package:dclash_flutter/services/desktop_integration_service.dart';
import 'package:dclash_flutter/services/desktop_tray_icons.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tray/tray.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SettingsService settings;
  late CoreService core;
  late DesktopIntegrationService desktop;

  setUp(() async {
    settings = SettingsService(memoryOnly: true);
    await settings.initialize();
    core = CoreService(ProfileService(), settings, preview: true);
    desktop = DesktopIntegrationService(core, settings, preview: true);
  });

  TrayMenuSubmenu submenu(String name) => desktop
      .buildTraySpec()
      .menu
      .whereType<TrayMenuSubmenu>()
      .singleWhere((item) => item.label == name);

  test('tray theme choice and app appearance stay synchronized', () async {
    final updated = <String>[];
    final sub = settings.trayState.listen(
      (value) => updated.add(value.themeMode),
    );
    addTearDown(sub.cancel);
    expect(desktop.buildTraySpec().menuTheme, TrayMenuTheme.system);
    expect(submenu('外观').detail, '跟随系统');
    final choices = submenu('外观').items.whereType<TrayMenuCheckbox>();
    final changed = settings.trayState.stream.firstWhere(
      (value) => value.themeMode == 'dark',
    );
    choices.singleWhere((item) => item.label == '深色').onSelected!();
    await changed.timeout(const Duration(seconds: 3));
    expect(settings.appearance.themeMode, 'dark');
    expect(desktop.buildTraySpec().menuTheme, TrayMenuTheme.dark);
    await settings.setAll({'themeMode': 'light', 'accent': 'green'});
    final light = desktop.buildTraySpec();
    expect(light.menuTheme, TrayMenuTheme.light);
    expect(light.menuAccent, AppTheme.accents['green']!.toARGB32() & 0xffffff);
    expect(submenu('外观').detail, '浅色');
    expect(
      submenu('外观').items
          .whereType<TrayMenuCheckbox>()
          .singleWhere((item) => item.checked)
          .label,
      '浅色',
    );
    await settings.set('accent', 'purple');
    await settings.set('windowHeight', 788);
    expect(updated, ['dark', 'light', 'light']);
  });

  test('status stays readable during transitions and toggle is disabled', () {
    for (final entry in {
      CoreStatus.stopped: TrayStatusTone.neutral,
      CoreStatus.starting: TrayStatusTone.busy,
      CoreStatus.running: TrayStatusTone.success,
      CoreStatus.stopping: TrayStatusTone.busy,
      CoreStatus.failed: TrayStatusTone.error,
    }.entries) {
      core.status.value = entry.key;
      final spec = desktop.buildTraySpec();
      expect(spec.toolTip, 'dclash · ${DesktopTrayText.label(entry.key.name)}');
      final items = spec.menu;
      final header = items.first as TrayMenuAction;
      expect(header.label, 'dclash');
      expect(header.statusTone, entry.value);
      expect(header.detail, DesktopTrayText.label(entry.key.name));
      expect(header.enabled, isFalse);
      expect(
        items
            .whereType<TrayMenuAction>()
            .singleWhere((item) => item.icon == 'power')
            .enabled,
        entry.value != TrayStatusTone.busy,
      );
      expect(
        items.whereType<TrayMenuCheckbox>().where((item) => item.isSwitch),
        hasLength(5),
      );
      expect(submenu('出站模式').detail, '规则');
      expect(
        submenu('出站模式').items
            .whereType<TrayMenuCheckbox>()
            .where((option) => option.checked)
            .single
            .isSwitch,
        isFalse,
      );
    }
  });

  test('templates are cached and shared by proxy groups', () async {
    const group = ProxyGroup(
      name: '节点',
      type: 'selector',
      selected: '节点 A',
      nodes: [ProxyNode(name: '节点 A', type: 'ss')],
    );
    core.groups.add(group);
    final icons = await DesktopTrayIcons.masks;
    expect(await DesktopTrayIcons.masks, same(icons));
    for (final item in desktop.buildTraySpec(menuIcons: icons).menu) {
      if (item is TrayMenuSeparator) continue;
      expect(icons[item.icon], hasLength(48 * 48));
      expect(icons[item.icon]!.any((a) => a > 0), isTrue);
    }
    expect(submenu('节点').detail, group.selected);
    expect((submenu('节点').items.single as TrayMenuCheckbox).checked, isTrue);
  });
}
