import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'core_rpc.dart';

/// Process detected listening on a conflicting local port.
class PortOccupant {
  const PortOccupant({required this.name, this.pid});

  final String name;
  final int? pid;
}

/// Structured information about a local port conflict during core startup.
class PortConflictInfo {
  const PortConflictInfo({
    required this.port,
    required this.settingKey,
    this.processName,
    this.processId,
    this.suggestedPort,
    this.detail,
  });

  final int port;
  final String settingKey;
  final String? processName;
  final int? processId;
  final int? suggestedPort;
  final String? detail;

  bool get isControllerPort => settingKey == 'controllerPort';

  String? get formattedOccupant {
    final name = processName?.trim();
    if (name == null || name.isEmpty) return null;
    return processId != null ? '$name (PID $processId)' : name;
  }
}

/// Core error thrown when a required local proxy or controller port is in use.
class PortConflictException extends CoreException {
  PortConflictException(this.conflict, {String? message})
    : super('port_in_use', message ?? defaultMessage(conflict));

  final PortConflictInfo conflict;

  static String defaultMessage(PortConflictInfo conflict) {
    final occupant = conflict.formattedOccupant;
    final kind = conflict.isControllerPort ? 'Controller port' : 'Proxy port';
    if (occupant != null) {
      return '$kind ${conflict.port} is already in use by $occupant.';
    }
    return '$kind ${conflict.port} is already in use by another application.';
  }
}

abstract interface class PortInspector {
  Future<bool> isPortAvailable(
    int port, {
    bool allowLan = false,
    bool checkUdp = true,
  });

  Future<PortOccupant?> findOccupant(int port);

  Future<int?> findAvailablePort(
    int preferredPort, {
    bool allowLan = false,
    bool checkUdp = true,
    Set<int> exclude = const <int>{},
  });
}

/// No-op inspector used in preview mode or unit tests with fake runtimes.
class AlwaysAvailablePortInspector implements PortInspector {
  const AlwaysAvailablePortInspector();

  @override
  Future<bool> isPortAvailable(
    int port, {
    bool allowLan = false,
    bool checkUdp = true,
  }) async => true;

  @override
  Future<PortOccupant?> findOccupant(int port) async => null;

  @override
  Future<int?> findAvailablePort(
    int preferredPort, {
    bool allowLan = false,
    bool checkUdp = true,
    Set<int> exclude = const <int>{},
  }) async {
    for (
      var candidate = preferredPort + 1;
      candidate <= math.min(65535, preferredPort + 50);
      candidate++
    ) {
      if (!exclude.contains(candidate)) return candidate;
    }
    return null;
  }
}

/// Inspects local port availability, identifies occupying processes on desktop
/// platforms, and locates nearby free ports for one-click recovery.
class SystemPortInspector implements PortInspector {
  const SystemPortInspector();

  static const _connectTimeout = Duration(milliseconds: 120);
  static const _commandTimeout = Duration(milliseconds: 1500);

  @override
  Future<bool> isPortAvailable(
    int port, {
    bool allowLan = false,
    bool checkUdp = true,
  }) async {
    if (port < 1 || port > 65535) return false;

    // On macOS/BSD, SO_REUSEADDR can allow binding 127.0.0.1:port while another
    // process already listens on *:port (0.0.0.0 or ::). Probing an active TCP
    // connection on loopback first catches wildcard listeners reliably.
    if (await _hasActiveTcpListener(InternetAddress.loopbackIPv4, port)) {
      return false;
    }
    if (await _hasActiveTcpListener(InternetAddress.loopbackIPv6, port)) {
      return false;
    }

    final bindAddress = allowLan
        ? InternetAddress.anyIPv4
        : InternetAddress.loopbackIPv4;
    ServerSocket? tcp;
    try {
      tcp = await ServerSocket.bind(bindAddress, port, shared: false);
    } on SocketException {
      return false;
    } finally {
      await tcp?.close();
    }

    if (checkUdp) {
      RawDatagramSocket? udp;
      try {
        udp = await RawDatagramSocket.bind(
          bindAddress,
          port,
          reuseAddress: false,
        );
      } on SocketException {
        return false;
      } finally {
        udp?.close();
      }
    }

    return true;
  }

  Future<bool> _hasActiveTcpListener(InternetAddress address, int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(address, port, timeout: _connectTimeout);
      return true;
    } on Object {
      return false;
    } finally {
      socket?.destroy();
    }
  }

  @override
  Future<PortOccupant?> findOccupant(int port) async {
    try {
      if (Platform.isMacOS) {
        return await _findUnixLsofOccupant(port);
      }
      if (Platform.isLinux) {
        return await _findUnixLsofOccupant(port) ??
            await _findLinuxSsOccupant(port);
      }
      if (Platform.isWindows) {
        return await _findWindowsOccupant(port);
      }
    } on Object {
      // Best-effort diagnostics must never break startup error reporting.
    }
    return null;
  }

  Future<PortOccupant?> _findUnixLsofOccupant(int port) async {
    for (final args in [
      ['-nP', '-iTCP:$port', '-sTCP:LISTEN', '-F', 'pc'],
      ['-nP', '-iUDP:$port', '-F', 'pc'],
    ]) {
      try {
        final result = await Process.run('lsof', args).timeout(_commandTimeout);
        final occupant = parseLsofOutput('${result.stdout}', ignorePid: pid);
        if (occupant != null) return occupant;
      } on Object {
        continue;
      }
    }
    return null;
  }

  Future<PortOccupant?> _findLinuxSsOccupant(int port) async {
    try {
      final result = await Process.run('ss', [
        '-ltnp',
        'sport',
        '=',
        ':$port',
      ]).timeout(_commandTimeout);
      return parseSsOutput('${result.stdout}', ignorePid: pid);
    } on Object {
      return null;
    }
  }

  Future<PortOccupant?> _findWindowsOccupant(int port) async {
    final netstat = await Process.run('netstat', [
      '-ano',
      '-p',
      'TCP',
    ]).timeout(_commandTimeout);
    final ownerPid = parseWindowsNetstatPid(
      '${netstat.stdout}',
      port,
      ignorePid: pid,
    );
    if (ownerPid == null) return null;
    try {
      final tasklist = await Process.run('tasklist', [
        '/FI',
        'PID eq $ownerPid',
        '/FO',
        'CSV',
        '/NH',
      ]).timeout(_commandTimeout);
      final name = parseWindowsTasklistName('${tasklist.stdout}');
      if (name != null) return PortOccupant(name: name, pid: ownerPid);
    } on Object {
      // Fall back to PID-only display below.
    }
    return PortOccupant(name: 'PID $ownerPid', pid: ownerPid);
  }

  @override
  Future<int?> findAvailablePort(
    int preferredPort, {
    bool allowLan = false,
    bool checkUdp = true,
    Set<int> exclude = const <int>{},
  }) async {
    final upper = math.min(65535, preferredPort + 50);
    for (var candidate = preferredPort + 1; candidate <= upper; candidate++) {
      if (exclude.contains(candidate)) continue;
      if (await isPortAvailable(
        candidate,
        allowLan: allowLan,
        checkUdp: checkUdp,
      )) {
        return candidate;
      }
    }
    ServerSocket? probe;
    try {
      probe = await ServerSocket.bind(
        allowLan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
        0,
        shared: false,
      );
      final port = probe.port;
      await probe.close();
      probe = null;
      if (!exclude.contains(port) &&
          await isPortAvailable(port, allowLan: allowLan, checkUdp: checkUdp)) {
        return port;
      }
    } on Object {
      // Ignore fallback failures.
    } finally {
      await probe?.close();
    }
    return null;
  }

  /// Parses `lsof -F pc` output into the first matching process entry.
  static PortOccupant? parseLsofOutput(String output, {int? ignorePid}) {
    int? currentPid;
    for (final rawLine in output.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('p')) {
        currentPid = int.tryParse(line.substring(1));
      } else if (line.startsWith('c')) {
        if (ignorePid != null && currentPid == ignorePid) continue;
        final name = _unescapeLsofCommand(line.substring(1)).trim();
        if (name.isNotEmpty) {
          return PortOccupant(name: name, pid: currentPid);
        }
      }
    }
    return null;
  }

  static String _unescapeLsofCommand(String raw) => raw.replaceAllMapped(
    RegExp(r'\\x([0-9a-fA-F]{2})'),
    (match) => String.fromCharCode(int.parse(match.group(1)!, radix: 16)),
  );

  /// Parses `ss -ltnp` output such as `users:(("mihomo",pid=1234,fd=12))`.
  static PortOccupant? parseSsOutput(String output, {int? ignorePid}) {
    final pattern = RegExp(r'\("([^"]+)",pid=(\d+)');
    for (final match in pattern.allMatches(output)) {
      final name = match.group(1)?.trim() ?? '';
      final parsedPid = int.tryParse(match.group(2) ?? '');
      if (ignorePid != null && parsedPid == ignorePid) continue;
      if (name.isNotEmpty) return PortOccupant(name: name, pid: parsedPid);
    }
    return null;
  }

  /// Parses `netstat -ano -p TCP` output for a listening entry on [port].
  static int? parseWindowsNetstatPid(
    String output,
    int port, {
    int? ignorePid,
  }) {
    final suffix = ':$port';
    for (final rawLine in output.split(RegExp(r'\r?\n'))) {
      final parts = rawLine.trim().split(RegExp(r'\s+'));
      if (parts.length < 5) continue;
      if (parts[0].toUpperCase() != 'TCP') continue;
      if (!parts[1].endsWith(suffix)) continue;
      if (parts[3].toUpperCase() != 'LISTENING') continue;
      final parsedPid = int.tryParse(parts[4]);
      if (parsedPid == null || parsedPid <= 0) continue;
      if (ignorePid != null && parsedPid == ignorePid) continue;
      return parsedPid;
    }
    return null;
  }

  /// Parses `tasklist /FO CSV /NH` output and returns the executable name.
  static String? parseWindowsTasklistName(String output) {
    for (final rawLine in output.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (!line.startsWith('"')) continue;
      final end = line.indexOf('"', 1);
      if (end <= 1) continue;
      final name = line.substring(1, end).trim();
      if (name.isNotEmpty) return name;
    }
    return null;
  }
}
