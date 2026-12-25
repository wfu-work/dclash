import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:proxy/proxy.dart';
import 'package:tray/tray.dart';
import 'package:window/window.dart';

import '../configs/app_identity.dart';
import '../configs/theme/app_theme.dart';
import '../domains/clash_connection.dart';
import '../domains/core_status.dart';
import '../platform/core_rpc.dart';
import 'core_ports.dart';
import 'desktop_tray_icons.dart';
import 'settings_service.dart';

/// Labels used by the native tray menu.
///
/// The tray is owned by the operating system and can outlive the Flutter
/// widget tree. Keep its labels independent from the app locale so a stale
/// GetX translation (for example, the key itself) never leaks into the menu.
abstract final class DesktopTrayText {
  static const _values = <String, String>{
    'hideWindow': '隐藏窗口',
    'showWindow': '显示窗口',
    'status': '运行状态',
    'theme': '外观',
    'system': '跟随系统',
    'light': '浅色',
    'dark': '深色',
    'stopped': '未连接',
    'starting': '正在连接',
    'running': '运行中',
    'stopping': '正在断开',
    'failed': '连接失败',
    'start': '连接',
    'stop': '断开',
    'outboundMode': '出站模式',
    'rule': '规则',
    'global': '全局',
    'direct': '直连',
    'systemProxy': '系统代理',
    'tun': 'TUN 模式',
    'allowLan': '允许局域网连接',
    'minimizeToTray': '关闭窗口时最小化到托盘',
    'launchAtLogin': '开机启动',
    'quit': '退出 $appDisplayName',
  };

  static String label(String key) => _values[key] ?? key;
}

class DesktopIntegrationService extends GetxService with WindowListener {
  DesktopIntegrationService(
    this.core,
    this.settings, {
    this.preview = false,
    this.beforeExit,
    this.onError,
  });
  final CoreDesktopPort core;
  final SettingsService settings;
  final bool preview;
  final Future<void> Function()? beforeExit;
  final void Function(Object error)? onError;
  final _window = DesktopWindow.instance;
  StreamSubscription<TrayEvent>? _traySubscription;
  StreamSubscription<ProcessSignal>? _signalSubscription;
  Worker? _worker;
  Timer? _sizeTimer;
  bool _maximized = false, _fullScreen = false;
  bool _trayUpdateRunning = false;
  bool _trayUpdatePending = false;
  bool _quitting = false;
  bool _ready = false;
  bool _windowVisible = false;
  bool get supported =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  Future<void> initialize() async {
    if (!supported) return;
    await _window.ensureInitialized();
    await _window.setMinimumSize(const Size(390, 640));
    await _window.setSize(
      Size(
        settings.rawFields['rememberWindowSize'] == true
            ? (settings.rawFields['windowWidth'] as int).toDouble()
            : 1240,
        settings.rawFields['rememberWindowSize'] == true
            ? (settings.rawFields['windowHeight'] as int).toDouble()
            : 850,
      ),
    );
    await _window.center();
    await _window.setPreventClose(true);
    _window.addListener(this);
    _ready = true;
    await _window.show();
    _windowVisible = true;
    if (!Platform.isWindows) {
      _signalSubscription = ProcessSignal.sigterm.watch().listen(
        (_) => unawaited(quit()),
      );
    }
    if (preview) return;
    try {
      await _recoverSystemProxy();
    } on Object catch (error) {
      core.recordError(error);
      _report(error);
    }
    try {
      await _updateTray();
      if (settings.rawFields['startHidden'] == true &&
          Tray.instance.isVisible) {
        await _hideToTray();
      }
      _traySubscription = Tray.instance.events.listen((event) {
        if (event is TrayIconActivated) {
          unawaited(_show().catchError(_report));
        }
        if (event is TrayMenuRequested) {
          unawaited(Tray.instance.openMenu().catchError(_report));
        }
      });
      _worker = everAll([
        core.status,
        core.groups,
        settings.trayState,
      ], (_) => _requestTrayUpdate());
    } on Object catch (error) {
      _report(error);
    }
  }

  Future<void> showWindow() => _show();

  Future<void> toggleWindow() =>
      _windowVisible && Tray.instance.isVisible ? _hideToTray() : _show();

  Future<void> recoverSystemProxy() async {
    if (core.status.value != CoreStatus.stopped &&
        core.status.value != CoreStatus.failed) {
      throw StateError('helperStopFirst'.tr);
    }
    await _recoverSystemProxy();
  }

  Future<void> _saveSize() async {
    if (preview ||
        !_ready ||
        _maximized ||
        _fullScreen ||
        settings.rawFields['rememberWindowSize'] != true) {
      return;
    }
    final size = await _window.getSize();
    final width = size.width.round().clamp(390, 4096);
    final height = size.height.round().clamp(640, 4096);
    if (width != settings.rawFields['windowWidth'] ||
        height != settings.rawFields['windowHeight']) {
      await settings.setAll({'windowWidth': width, 'windowHeight': height});
    }
  }

  @override
  void onWindowGeometryChanged() {
    _sizeTimer?.cancel();
    _sizeTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_saveSize().catchError(_report)),
    );
  }

  @override
  void onWindowMaximize() => _maximized = true;
  @override
  void onWindowUnmaximize() => _maximized = false;
  @override
  void onWindowEnterFullScreen() => _fullScreen = true;
  @override
  void onWindowLeaveFullScreen() => _fullScreen = false;
  @override
  void onWindowMinimize() => core.setForeground(false);
  @override
  void onWindowRestore() => core.setForeground(true);

  Future<void> _show() async {
    if (_quitting) return;
    await _window.show();
    await _window.focus();
    _windowVisible = true;
    core.setForeground(true);
    _requestTrayUpdate();
  }

  Future<void> _hideToTray() async {
    if (_quitting) return;
    await _window.hide();
    _windowVisible = false;
    core.setForeground(false);
    _requestTrayUpdate();
  }

  /// Coalesces updates caused by core events and settings writes.
  /// Native tray menus are serialized too, but sending every intermediate
  /// state would leave a stale menu visible while a burst is in flight.
  void _requestTrayUpdate() {
    if (_quitting || preview || !_ready) return;
    _trayUpdatePending = true;
    if (_trayUpdateRunning) return;
    _trayUpdateRunning = true;
    unawaited(_drainTrayUpdates().catchError(_report));
  }

  Future<void> _drainTrayUpdates() async {
    try {
      do {
        _trayUpdatePending = false;
        await _updateTray();
      } while (_trayUpdatePending && !_quitting);
    } finally {
      _trayUpdateRunning = false;
      if (_trayUpdatePending && !_quitting) _requestTrayUpdate();
    }
  }

  Future<void> _updateTray() async {
    if (_quitting || preview) return;
    Map<String, Uint8List> icons = const {};
    if (Platform.isMacOS || Platform.isWindows) {
      try {
        icons = await DesktopTrayIcons.masks;
      } on Object catch (error) {
        // An unavailable decoration must never prevent restoring a hidden app.
        _report(error);
      }
    }
    if (_quitting || !_ready) return;
    await Tray.instance.show(buildTraySpec(menuIcons: icons));
  }

  @visibleForTesting
  TraySpec buildTraySpec({Map<String, Uint8List> menuIcons = const {}}) {
    final state = settings.trayState.value;
    final status = core.status.value;
    final accent = AppTheme.accents[state.accent] ?? AppTheme.accents['blue']!;
    return TraySpec(
      menuIcons: menuIcons,
      menuTheme: TrayMenuTheme.values.byName(state.themeMode),
      menuAccent: accent.toARGB32() & 0xffffff,
      icon: TrayIcon.asset(
        Platform.isWindows
            ? 'assets/brand/tray.ico'
            : Platform.isMacOS
            ? 'assets/brand/tray_template.png'
            : 'assets/brand/tray.png',
        isTemplate: Platform.isMacOS,
        size: Platform.isMacOS ? 17 : 20,
      ),
      toolTip: '$appDisplayName · ${DesktopTrayText.label(status.name)}',
      menu: [
        TrayMenuAction(
          icon: 'cloud',
          label: appDisplayName,
          detail: DesktopTrayText.label(status.name),
          statusTone: switch (status) {
            CoreStatus.running => TrayStatusTone.success,
            CoreStatus.starting || CoreStatus.stopping => TrayStatusTone.busy,
            CoreStatus.stopped => TrayStatusTone.neutral,
            CoreStatus.failed => TrayStatusTone.error,
          },
          enabled: false,
        ),
        const TrayMenuSeparator(),
        TrayMenuAction(
          icon: 'power',
          label: DesktopTrayText.label(core.running ? 'stop' : 'start'),
          enabled: !_busy,
          onSelected: () => unawaited(core.toggle().catchError(_report)),
        ),
        TrayMenuAction(
          icon: _windowVisible ? 'hide' : 'show',
          label: DesktopTrayText.label(
            _windowVisible ? 'hideWindow' : 'showWindow',
          ),
          onSelected: () => unawaited(
            (_windowVisible ? _hideToTray() : _show()).catchError(_report),
          ),
        ),
        const TrayMenuSeparator(),
        TrayMenuSubmenu(
          icon: 'route',
          label: DesktopTrayText.label('outboundMode'),
          detail: DesktopTrayText.label(state.mode),
          items: [
            for (final mode in ['rule', 'global', 'direct'])
              TrayMenuCheckbox(
                label: DesktopTrayText.label(mode),
                checked: state.mode == mode,
                enabled: !_busy,
                onSelected: () =>
                    unawaited(core.setMode(mode).catchError(_report)),
              ),
          ],
        ),
        for (final group in core.groups)
          if (group.selectable && group.nodes.isNotEmpty)
            TrayMenuSubmenu(
              icon: 'server',
              label: group.name,
              detail: group.selected,
              items: [
                for (final node in group.nodes)
                  TrayMenuCheckbox(
                    label: node.name,
                    checked: node.name == group.selected,
                    enabled: !_busy,
                    onSelected: () => unawaited(
                      core
                          .selectProxy(group.name, node.name)
                          .catchError(_report),
                    ),
                  ),
              ],
            ),
        const TrayMenuSeparator(),
        TrayMenuCheckbox(
          icon: 'globe',
          isSwitch: true,
          label: DesktopTrayText.label('systemProxy'),
          checked: state.systemProxy,
          enabled: !_busy,
          onSelected: () => unawaited(
            _setRuntimeSetting(
              'systemProxy',
              !settings.trayState.value.systemProxy,
            ),
          ),
        ),
        TrayMenuCheckbox(
          icon: 'shield',
          isSwitch: true,
          label: DesktopTrayText.label('tun'),
          checked: state.tunEnabled,
          enabled: !_busy,
          onSelected: () => unawaited(
            _setRuntimeSetting(
              'tunEnabled',
              !settings.trayState.value.tunEnabled,
            ),
          ),
        ),
        TrayMenuCheckbox(
          icon: 'network',
          isSwitch: true,
          label: DesktopTrayText.label('allowLan'),
          checked: state.allowLan,
          enabled: !_busy,
          onSelected: () => unawaited(
            _setRuntimeSetting('allowLan', !settings.trayState.value.allowLan),
          ),
        ),
        const TrayMenuSeparator(),
        TrayMenuSubmenu(
          icon: 'theme',
          label: DesktopTrayText.label('theme'),
          detail: DesktopTrayText.label(state.themeMode),
          items: [
            for (final theme in TrayMenuTheme.values)
              TrayMenuCheckbox(
                label: DesktopTrayText.label(theme.name),
                checked: state.themeMode == theme.name,
                onSelected: () => unawaited(
                  settings.set('themeMode', theme.name).catchError(_report),
                ),
              ),
          ],
        ),
        TrayMenuCheckbox(
          icon: 'minimize',
          isSwitch: true,
          label: DesktopTrayText.label('minimizeToTray'),
          checked: state.minimizeToTray,
          onSelected: () => unawaited(_setMinimizeToTray()),
        ),
        TrayMenuCheckbox(
          icon: 'startup',
          isSwitch: true,
          label: DesktopTrayText.label('launchAtLogin'),
          checked: state.launchAtLogin,
          onSelected: () => unawaited(_setLaunchAtLogin()),
        ),
        const TrayMenuSeparator(),
        TrayMenuAction(
          icon: 'quit',
          label: DesktopTrayText.label('quit'),
          onSelected: () => unawaited(quit()),
        ),
      ],
    );
  }

  bool get _busy => const [
    CoreStatus.starting,
    CoreStatus.stopping,
  ].contains(core.status.value);

  void _report(Object error) {
    core.logs.add(
      CoreLog(
        level: 'error',
        message: 'Desktop integration: $error',
        time: DateTime.now(),
      ),
    );
    if (core.logs.length > 1000) {
      core.logs.removeRange(0, core.logs.length - 1000);
    }
    onError?.call(error);
  }

  Future<void> _setMinimizeToTray() async {
    try {
      await settings.set(
        'minimizeToTray',
        !settings.trayState.value.minimizeToTray,
      );
    } on Object catch (error) {
      _report(error);
    }
  }

  Future<void> _setLaunchAtLogin() async {
    final value = !settings.trayState.value.launchAtLogin;
    final previous = settings.trayState.value.launchAtLogin;
    var startupChanged = false;
    try {
      await core.setLaunchAtLogin(value);
      startupChanged = true;
      await settings.set('launchAtLogin', value);
    } on Object catch (error) {
      if (startupChanged) {
        try {
          await core.setLaunchAtLogin(previous);
        } on Object catch (rollback) {
          _report('Could not restore launch-at-login state: $rollback');
        }
      }
      if (settings.trayState.value.launchAtLogin != previous) {
        try {
          await settings.set('launchAtLogin', previous);
        } on Object catch (rollback) {
          _report('Could not restore launch-at-login preference: $rollback');
        }
      }
      _report(error);
    }
  }

  Future<void> _setRuntimeSetting(String key, bool value) async {
    try {
      await core.runtimeSettings.set(key, value);
    } on Object catch (error) {
      _report(error);
    }
  }

  @override
  void onWindowClose() {
    if (!preview &&
        settings.trayState.value.minimizeToTray &&
        Tray.instance.isVisible) {
      unawaited(_hideToTray().catchError(_report));
    } else {
      unawaited(quit());
    }
  }

  @override
  void onWindowActivate() => unawaited(_show().catchError(_report));

  @override
  void onWindowShow() {
    _windowVisible = true;
    core.setForeground(true);
    _requestTrayUpdate();
  }

  @override
  void onWindowHide() {
    _windowVisible = false;
    core.setForeground(false);
    _requestTrayUpdate();
  }

  @override
  void onWindowShouldTerminate() => unawaited(quit());

  Future<void> _recoverSystemProxy() async {
    if (preview || !(Platform.isMacOS || Platform.isWindows)) return;
    final port = settings.network.mixedPort;
    if (!await Proxy().recoverStaleProxy(port)) {
      throw const CoreException('system_proxy', '无法恢复系统网络代理，请检查系统网络代理设置后重试。');
    }
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    try {
      _sizeTimer?.cancel();
      await _saveSize().catchError(_report);
      await core.stop();
      await _recoverSystemProxy();
      if (!preview) await Tray.instance.hide();
      await beforeExit?.call();
      await core.disposeRuntime();
      await _traySubscription?.cancel();
      await _signalSubscription?.cancel();
      _worker?.dispose();
      _window.removeListener(this);
      await _window.setPreventClose(false);
      exit(0);
    } on Object catch (error) {
      _quitting = false;
      _report(error);
      await _show();
    }
  }

  @override
  void onClose() {
    unawaited(disposeIntegration().catchError(_report));
    super.onClose();
  }

  Future<void> disposeIntegration() async {
    _sizeTimer?.cancel();
    if (_ready) _window.removeListener(this);
    _worker?.dispose();
    _worker = null;
    _trayUpdatePending = false;
    await _traySubscription?.cancel();
    _traySubscription = null;
    await _signalSubscription?.cancel();
    _signalSubscription = null;
    if (_ready) await _window.setPreventClose(false);
    _windowVisible = false;
    if (!preview && Tray.instance.isVisible) {
      await Tray.instance.hide();
    }
    _ready = false;
  }
}
