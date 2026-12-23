import 'dart:io';

import 'package:path/path.dart' as path;

import 'proxy_command.dart';

enum LinuxProxyBackend { gnome, mate, kde }

enum _ProxyType { http, https, socks }

const _fallbackBackends = [LinuxProxyBackend.gnome, LinuxProxyBackend.kde];

class LinuxProxy {
  final ProxyCommandRunner _commandRunner;
  final ProxyExecutableChecker _executableChecker;
  _LinuxProxySnapshot? _saved;

  LinuxProxy({
    required ProxyCommandRunner commandRunner,
    ProxyExecutableChecker? executableChecker,
  }) : _commandRunner = commandRunner,
       _executableChecker = executableChecker ?? _hasExecutable;

  Future<bool> start(
    int port,
    List<String> bypassDomain, {
    required String? desktop,
    required String? homeDir,
  }) async {
    if (homeDir == null || homeDir.isEmpty) {
      return false;
    }
    final selection = await _resolveBackend(desktop);
    if (selection == null) {
      return false;
    }
    _saved ??= await _captureSnapshot(selection, homeDir);
    final succeeded = await _commandRunner.run(
      LinuxProxyCommands.buildStartForBackend(
        port: port,
        bypassDomain: bypassDomain,
        homeDir: homeDir,
        backend: selection.backend,
        kdeConfigWriter: selection.executable,
      ),
    );
    if (!succeeded && _saved != null) {
      await stop(desktop: desktop, homeDir: homeDir);
    }
    return succeeded;
  }

  Future<bool> stop({
    required String? desktop,
    required String? homeDir,
  }) async {
    if (homeDir == null || homeDir.isEmpty) {
      return false;
    }
    final selection = await _resolveBackend(desktop);
    if (selection == null) {
      return false;
    }
    final snapshot = _saved;
    if (snapshot != null && snapshot.backend == selection.backend) {
      final restored = await _commandRunner.run(
        snapshot.restoreCommands(
          homeDir: homeDir,
          kdeConfigWriter: selection.executable,
        ),
        continueOnError: true,
      );
      if (restored) _saved = null;
      return restored;
    }
    return _commandRunner.run(
      LinuxProxyCommands.buildStopForBackend(
        homeDir: homeDir,
        backend: selection.backend,
        kdeConfigWriter: selection.executable,
      ),
      continueOnError: true,
    );
  }

  Future<_LinuxProxySnapshot?> _captureSnapshot(
    _LinuxBackendSelection selection,
    String homeDir,
  ) async {
    switch (selection.backend) {
      case LinuxProxyBackend.gnome:
      case LinuxProxyBackend.mate:
        final schema = selection.backend == LinuxProxyBackend.gnome
            ? 'org.gnome.system.proxy'
            : 'org.mate.system.proxy';
        return _snapshotGSettings(selection.backend, schema);
      case LinuxProxyBackend.kde:
        return _snapshotKde(homeDir);
    }
  }

  Future<_GSettingsSnapshot?> _snapshotGSettings(
    LinuxProxyBackend backend,
    String schema,
  ) async {
    Future<String?> readKey(String subSchema, String key) async {
      try {
        final result = await _commandRunner.process('gsettings', [
          'get',
          subSchema,
          key,
        ]);
        if (result.exitCode != 0) return null;
        final text = result.stdout.toString().trim();
        return text.isEmpty ? null : text;
      } on ProcessException {
        return null;
      }
    }

    final modeRaw = await readKey(schema, 'mode');
    final ignoreHostsRaw = await readKey(schema, 'ignore-hosts');
    if (modeRaw == null || ignoreHostsRaw == null) return null;
    final hosts = <_ProxyType, String>{};
    final ports = <_ProxyType, String>{};
    for (final type in _ProxyType.values) {
      final host = await readKey('$schema.${type.name}', 'host');
      final port = await readKey('$schema.${type.name}', 'port');
      if (host == null || port == null) return null;
      hosts[type] = host;
      ports[type] = port;
    }
    return _GSettingsSnapshot(
      backend: backend,
      schema: schema,
      mode: _stripGSettingsQuotes(modeRaw),
      ignoreHosts: ignoreHostsRaw == '@as []' ? '[]' : ignoreHostsRaw,
      hosts: {
        for (final entry in hosts.entries)
          entry.key: _stripGSettingsQuotes(entry.value),
      },
      ports: ports,
    );
  }

  Future<_KdeSnapshot?> _snapshotKde(String homeDir) async {
    final file = File(path.join(homeDir, '.config', 'kioslaverc'));
    if (!await file.exists()) return null;
    try {
      final lines = await file.readAsLines();
      var inProxySection = false;
      final values = <String, String>{};
      for (final raw in lines) {
        final line = raw.trim();
        if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
          continue;
        }
        if (line.startsWith('[') && line.endsWith(']')) {
          inProxySection = line == '[Proxy Settings]';
          continue;
        }
        if (!inProxySection) continue;
        final eq = line.indexOf('=');
        if (eq <= 0) continue;
        final key = line.substring(0, eq).trim();
        final value = line.substring(eq + 1).trim();
        if (const {
          'ProxyType',
          'NoProxyFor',
          'httpProxy',
          'httpsProxy',
          'socksProxy',
        }.contains(key)) {
          values[key] = value;
        }
      }
      return _KdeSnapshot(values);
    } on FileSystemException {
      return null;
    }
  }

  static String _stripGSettingsQuotes(String value) {
    if (value.length >= 2 && value.startsWith("'") && value.endsWith("'")) {
      return value.substring(1, value.length - 1);
    }
    return value;
  }

  Future<_LinuxBackendSelection?> _resolveBackend(String? desktop) async {
    final preferredBackend = LinuxProxyCommands.preferredBackend(desktop);
    if (preferredBackend != null) {
      return _resolveSelection(preferredBackend);
    }
    for (final backend in _fallbackBackends) {
      final selection = await _resolveSelection(backend);
      if (selection != null) {
        return selection;
      }
    }
    return null;
  }

  Future<_LinuxBackendSelection?> _resolveSelection(
    LinuxProxyBackend backend,
  ) async {
    switch (backend) {
      case LinuxProxyBackend.gnome:
      case LinuxProxyBackend.mate:
        if (await _executableChecker('gsettings')) {
          return _LinuxBackendSelection(backend, 'gsettings');
        }
        return null;
      case LinuxProxyBackend.kde:
        for (final executable in const ['kwriteconfig6', 'kwriteconfig5']) {
          if (await _executableChecker(executable)) {
            return _LinuxBackendSelection(backend, executable);
          }
        }
    }
    return null;
  }

  static Future<bool> _hasExecutable(String executable) async {
    try {
      final result = await Process.run('which', [executable]);
      return result.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }
}

class LinuxProxyCommands {
  static LinuxProxyBackend? preferredBackend(String? desktop) {
    final desktops = _desktops(desktop);
    if (desktops.contains('KDE')) {
      return LinuxProxyBackend.kde;
    }
    if (desktops.contains('MATE')) {
      return LinuxProxyBackend.mate;
    }
    if (desktops.any(
      (desktop) =>
          const {'GNOME', 'CINNAMON', 'BUDGIE', 'UNITY'}.contains(desktop),
    )) {
      return LinuxProxyBackend.gnome;
    }
    return null;
  }

  static List<ProxyCommand> buildStart({
    required int port,
    required List<String> bypassDomain,
    required String? desktop,
    required String homeDir,
    Set<String>? availableExecutables,
  }) {
    final backend = _resolveBackend(
      desktop: desktop,
      availableExecutables: availableExecutables,
    );
    if (backend == null) {
      return [];
    }
    return buildStartForBackend(
      port: port,
      bypassDomain: bypassDomain,
      homeDir: homeDir,
      backend: backend,
      kdeConfigWriter: _resolveKdeConfigWriter(availableExecutables),
    );
  }

  static List<ProxyCommand> buildStop({
    required String? desktop,
    required String homeDir,
    Set<String>? availableExecutables,
  }) {
    final backend = _resolveBackend(
      desktop: desktop,
      availableExecutables: availableExecutables,
    );
    if (backend == null) {
      return [];
    }
    return buildStopForBackend(
      homeDir: homeDir,
      backend: backend,
      kdeConfigWriter: _resolveKdeConfigWriter(availableExecutables),
    );
  }

  static List<ProxyCommand> buildStartForBackend({
    required int port,
    required List<String> bypassDomain,
    required String homeDir,
    required LinuxProxyBackend backend,
    required String kdeConfigWriter,
  }) {
    return switch (backend) {
      LinuxProxyBackend.gnome => _buildGSettingsStart(
        port: port,
        bypassDomain: bypassDomain,
        schemaPrefix: 'org.gnome.system.proxy',
      ),
      LinuxProxyBackend.mate => _buildGSettingsStart(
        port: port,
        bypassDomain: bypassDomain,
        schemaPrefix: 'org.mate.system.proxy',
      ),
      LinuxProxyBackend.kde => _buildKdeStart(
        port: port,
        bypassDomain: bypassDomain,
        homeDir: homeDir,
        executable: kdeConfigWriter,
      ),
    };
  }

  static List<ProxyCommand> buildStopForBackend({
    required String homeDir,
    required LinuxProxyBackend backend,
    required String kdeConfigWriter,
  }) {
    return switch (backend) {
      LinuxProxyBackend.gnome => _buildGSettingsStop(
        schemaPrefix: 'org.gnome.system.proxy',
      ),
      LinuxProxyBackend.mate => _buildGSettingsStop(
        schemaPrefix: 'org.mate.system.proxy',
      ),
      LinuxProxyBackend.kde => _buildKdeStop(
        homeDir: homeDir,
        executable: kdeConfigWriter,
      ),
    };
  }

  static LinuxProxyBackend? _resolveBackend({
    required String? desktop,
    required Set<String>? availableExecutables,
  }) {
    final preferred = preferredBackend(desktop);
    if (preferred != null) {
      if (availableExecutables == null ||
          _isBackendAvailable(preferred, availableExecutables)) {
        return preferred;
      }
      return null;
    }
    if (availableExecutables == null) {
      return LinuxProxyBackend.gnome;
    }
    for (final backend in _fallbackBackends) {
      if (_isBackendAvailable(backend, availableExecutables)) {
        return backend;
      }
    }
    return null;
  }

  static bool _isBackendAvailable(
    LinuxProxyBackend backend,
    Set<String> availableExecutables,
  ) {
    return switch (backend) {
      LinuxProxyBackend.gnome ||
      LinuxProxyBackend.mate => availableExecutables.contains('gsettings'),
      LinuxProxyBackend.kde =>
        availableExecutables.contains('kwriteconfig6') ||
            availableExecutables.contains('kwriteconfig5'),
    };
  }

  static String _resolveKdeConfigWriter(Set<String>? availableExecutables) {
    if (availableExecutables?.contains('kwriteconfig6') ?? false) {
      return 'kwriteconfig6';
    }
    return 'kwriteconfig5';
  }

  static List<ProxyCommand> _buildGSettingsStart({
    required int port,
    required List<String> bypassDomain,
    required String schemaPrefix,
  }) {
    final commands = <ProxyCommand>[
      ProxyCommand('gsettings', [
        'set',
        schemaPrefix,
        'ignore-hosts',
        _formatGSettingsStringList(bypassDomain),
      ]),
    ];
    for (final type in _ProxyType.values) {
      commands.addAll([
        ProxyCommand('gsettings', [
          'set',
          '$schemaPrefix.${type.name}',
          'host',
          proxyHost,
        ]),
        ProxyCommand('gsettings', [
          'set',
          '$schemaPrefix.${type.name}',
          'port',
          '$port',
        ]),
      ]);
    }
    commands.add(
      ProxyCommand('gsettings', ['set', schemaPrefix, 'mode', 'manual']),
    );
    return commands;
  }

  static List<ProxyCommand> _buildGSettingsStop({
    required String schemaPrefix,
  }) {
    return [
      ProxyCommand('gsettings', ['set', schemaPrefix, 'mode', 'none']),
    ];
  }

  static List<ProxyCommand> _buildKdeStart({
    required int port,
    required List<String> bypassDomain,
    required String homeDir,
    required String executable,
  }) {
    final configFile = path.join(homeDir, '.config', 'kioslaverc');
    return [
      ProxyCommand(executable, [
        '--file',
        configFile,
        '--group',
        'Proxy Settings',
        '--key',
        'NoProxyFor',
        bypassDomain.join(','),
      ]),
      for (final type in _ProxyType.values)
        ProxyCommand(executable, [
          '--file',
          configFile,
          '--group',
          'Proxy Settings',
          '--key',
          '${type.name}Proxy',
          '${type == _ProxyType.socks ? 'socks' : 'http'}://$proxyHost:$port',
        ]),
      ProxyCommand(executable, [
        '--file',
        configFile,
        '--group',
        'Proxy Settings',
        '--key',
        'ProxyType',
        '1',
      ]),
      _kdeReparseConfiguration,
    ];
  }

  static List<ProxyCommand> _buildKdeStop({
    required String homeDir,
    required String executable,
  }) {
    return [
      ProxyCommand(executable, [
        '--file',
        path.join(homeDir, '.config', 'kioslaverc'),
        '--group',
        'Proxy Settings',
        '--key',
        'ProxyType',
        '0',
      ]),
      _kdeReparseConfiguration,
    ];
  }

  /// Running KIO programs keep the settings they read at startup until this
  /// signal, which is what the KDE proxy settings page sends after saving.
  static final _kdeReparseConfiguration = ProxyCommand('dbus-send', [
    '--session',
    '--type=signal',
    '/KIO/Scheduler',
    'org.kde.KIO.Scheduler.reparseSlaveConfiguration',
    'string:',
  ], optional: true);

  static String _formatGSettingsStringList(List<String> values) {
    final escaped = values.map((value) {
      return value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    });
    return "[${escaped.map((value) => "'$value'").join(', ')}]";
  }

  static Set<String> _desktops(String? desktop) {
    if (desktop == null || desktop.isEmpty) {
      return {};
    }
    return desktop
        .split(':')
        .map((value) => value.trim().toUpperCase())
        .where((value) => value.isNotEmpty)
        .toSet();
  }
}

class _LinuxBackendSelection {
  final LinuxProxyBackend backend;
  final String executable;

  const _LinuxBackendSelection(this.backend, this.executable);
}

sealed class _LinuxProxySnapshot {
  const _LinuxProxySnapshot(this.backend);
  final LinuxProxyBackend backend;

  List<ProxyCommand> restoreCommands({
    required String homeDir,
    required String kdeConfigWriter,
  });
}

class _GSettingsSnapshot extends _LinuxProxySnapshot {
  const _GSettingsSnapshot({
    required LinuxProxyBackend backend,
    required this.schema,
    required this.mode,
    required this.ignoreHosts,
    required this.hosts,
    required this.ports,
  }) : super(backend);

  final String schema;
  final String mode;
  final String ignoreHosts;
  final Map<_ProxyType, String> hosts;
  final Map<_ProxyType, String> ports;

  @override
  List<ProxyCommand> restoreCommands({
    required String homeDir,
    required String kdeConfigWriter,
  }) => [
    ProxyCommand('gsettings', ['set', schema, 'ignore-hosts', ignoreHosts]),
    for (final type in _ProxyType.values) ...[
      ProxyCommand('gsettings', [
        'set',
        '$schema.${type.name}',
        'host',
        hosts[type] ?? '',
      ]),
      ProxyCommand('gsettings', [
        'set',
        '$schema.${type.name}',
        'port',
        ports[type] ?? '0',
      ]),
    ],
    ProxyCommand('gsettings', ['set', schema, 'mode', mode]),
  ];
}

class _KdeSnapshot extends _LinuxProxySnapshot {
  const _KdeSnapshot(this.values) : super(LinuxProxyBackend.kde);

  final Map<String, String> values;

  static const _keys = [
    'NoProxyFor',
    'httpProxy',
    'httpsProxy',
    'socksProxy',
    'ProxyType',
  ];

  @override
  List<ProxyCommand> restoreCommands({
    required String homeDir,
    required String kdeConfigWriter,
  }) {
    final configFile = path.join(homeDir, '.config', 'kioslaverc');
    return [
      for (final key in _keys)
        if (values.containsKey(key))
          ProxyCommand(kdeConfigWriter, [
            '--file',
            configFile,
            '--group',
            'Proxy Settings',
            '--key',
            key,
            values[key]!,
          ])
        else
          ProxyCommand(kdeConfigWriter, [
            '--file',
            configFile,
            '--group',
            'Proxy Settings',
            '--key',
            key,
            '--delete',
          ]),
      LinuxProxyCommands._kdeReparseConfiguration,
    ];
  }
}
