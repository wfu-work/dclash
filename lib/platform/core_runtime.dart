import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:proxy/proxy.dart';
import 'package:rust_api/rust_api.dart';

import 'core_rpc.dart';
import 'helper_client.dart';

abstract interface class CoreRuntime {
  Stream<Map<String, dynamic>> get events;
  void cancelPendingStart();
  Future<void> open(String homeDirectory, Map<String, dynamic> fields);
  Future<dynamic> invoke(String method, [dynamic arguments]);
  Future<void> start(Map<String, dynamic> fields);
  Future<void> stop();
  Future<void> close();
  Future<void> setSystemProxy(bool enabled, Map<String, dynamic> fields);
}

CoreRuntime createCoreRuntime() {
  if (Platform.isAndroid) return AndroidCoreRuntime();
  if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
    return DesktopCoreRuntime();
  }
  throw const CoreException(
    'unsupported',
    'This platform does not support the DClash core',
  );
}

class DesktopCoreRuntime implements CoreRuntime {
  DesktopCoreRuntime({Proxy? proxy}) : _proxy = proxy ?? Proxy();
  IpcServer? _server;
  CoreRpc? _rpc;
  Process? _process;
  StreamSubscription<IpcEvent>? _subscription;
  StreamSubscription<Map<String, dynamic>>? _rpcEvents;
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final Proxy _proxy;
  bool _proxyOwned = false;
  int? _proxyPort;
  bool _closing = false;
  bool _cancelled = false;
  bool _processExitReported = false;
  Completer<void>? _connecting;
  HelperClient? _helper;
  String? _session;
  @override
  void cancelPendingStart() {
    _cancelled = true;
    final connecting = _connecting;
    if (connecting != null && !connecting.isCompleted) {
      connecting.completeError(
        const CoreException('cancelled', 'Core start was superseded'),
      );
    }
  }

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;

  static String get artifactDirectory {
    final executable = p.dirname(Platform.resolvedExecutable);
    return Platform.isMacOS
        ? executable
        : p.join(executable, Platform.isLinux ? 'lib' : '');
  }

  static String get corePath => p.join(
    artifactDirectory,
    Platform.isWindows ? 'DClashCore.exe' : 'DClashCore',
  );

  @override
  Future<void> open(String homeDirectory, Map<String, dynamic> fields) async {
    _closing = false;
    _cancelled = false;
    _processExitReported = false;
    _proxyPort = (fields['mixedPort'] as num?)?.toInt() ?? 7890;
    // A previous process may have been terminated before it could restore the
    // WinINet setting. Clear dead loopback proxies before starting a new core;
    // the same helper is also called from stop/close for crash recovery.
    if (Platform.isWindows) await _recoverStaleProxy();
    if (!await File(corePath).exists()) {
      throw const CoreException(
        'missing_core',
        'DClashCore is missing. Build the native core before connecting.',
      );
    }
    await ensureRustLibInitialized();
    if (_cancelled) {
      throw const CoreException('cancelled', 'Core start was superseded');
    }
    final random = Random.secure();
    final nonce = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final address = Platform.isWindows
        ? r'\\.\pipe\DClashCore_' + nonce
        : '/tmp/DClashSocket_${random.nextInt(2000000000)}.sock';
    final connected = _connecting = Completer<void>();
    final ready = connected.future.timeout(const Duration(seconds: 45));
    ready.ignore();
    final server = _server = await IpcServer.bind(address: address);
    final rpc = _rpc = CoreRpc(
      send: (frame) => server.send(message: frame),
      homeDirectory: homeDirectory,
    );
    _rpcEvents = rpc.events.listen(_events.add);
    _subscription = server.events().listen(
      (event) {
        switch (event.kind) {
          case IpcEventKind.connected:
            if (!connected.isCompleted) connected.complete();
          case IpcEventKind.message:
            unawaited(rpc.receive(event.payload));
          case IpcEventKind.disconnected:
          case IpcEventKind.failed:
            final failure = CoreException(
              'disconnected',
              event.error ?? 'Core process disconnected',
            );
            rpc.fail(failure);
            if (!connected.isCompleted) connected.completeError(failure);
            if (!_closing && !_processExitReported) {
              _processExitReported = true;
              _events.add({'type': 'crash', 'data': failure.toString()});
            }
        }
      },
      onError: (Object error, StackTrace stack) {
        rpc.fail(error, stack);
        if (!connected.isCompleted) connected.completeError(error, stack);
      },
    );
    // The connection listener is registered before launching the sidecar.
    // On macOS, prefer the installed LaunchDaemon helper when present and fall
    // back to one-shot `osascript` elevation otherwise.
    if (fields['tunEnabled'] == true &&
        (Platform.isLinux ||
            Platform.isWindows ||
            HelperClient.isInstalledOnMacOS)) {
      _helper = HelperClient(artifactDirectory);
      _session = nonce;
      await _helper!.start(nonce, address);
    } else {
      final elevated = Platform.isMacOS && fields['tunEnabled'] == true;
      final command = 'exec ${_shellQuote(corePath)} ${_shellQuote(address)}';
      final process = _process = elevated
          ? await Process.start('/usr/bin/osascript', [
              '-e',
              'do shell script ${jsonEncode(command)} with administrator privileges',
            ])
          : await Process.start(corePath, [address]);
      process.stdout.listen((_) {});
      process.stderr.transform(utf8.decoder).listen((text) {
        if (text.isNotEmpty && !_closing) {
          _events.add({
            'type': 'log',
            'data': {'LogLevel': 'warning', 'Payload': text.trim()},
          });
        }
      });
      unawaited(
        process.exitCode.then((code) {
          if (!connected.isCompleted) {
            connected.completeError(
              CoreException(
                'process_exit',
                'Core exited before connecting ($code)',
              ),
            );
          } else if (!_closing && !_processExitReported) {
            _processExitReported = true;
            _events.add({
              'type': 'crash',
              'data': 'Core process exited ($code)',
            });
          }
        }),
      );
    }
    await ready;
    await invoke('initClash', {'home-dir': homeDirectory, 'version': 0});
  }

  static String _shellQuote(String text) =>
      "'${text.replaceAll("'", "'\\''")}'";
  @override
  Future<dynamic> invoke(String method, [dynamic arguments]) {
    final rpc = _rpc;
    if (rpc == null) {
      throw const CoreException('not_ready', 'Core is not connected');
    }
    return rpc.invoke(method, arguments);
  }

  @override
  Future<void> start(Map<String, dynamic> fields) async {
    _proxyPort = (fields['mixedPort'] as num?)?.toInt() ?? 7890;
    await invoke('startListener');
    if (fields['systemProxy'] == true) await setSystemProxy(true, fields);
  }

  @override
  Future<void> setSystemProxy(bool enabled, Map<String, dynamic> fields) async {
    if (enabled) {
      final port = (fields['mixedPort'] as num?)?.toInt() ?? 7890;
      if (port < 1 || port > 65535) {
        throw const CoreException('system_proxy', 'Invalid system proxy port');
      }
      _proxyOwned = true;
      try {
        if (!await _proxy.startProxy(
          port,
          List<String>.from(fields['bypassDomains'] as List? ?? []),
        )) {
          throw const CoreException(
            'system_proxy',
            'Unable to enable the system proxy',
          );
        }
      } catch (e) {
        try {
          await setSystemProxy(false, const {});
        } catch (cleanup) {
          throw CoreException('system_proxy', '$e; proxy cleanup: $cleanup');
        }
        rethrow;
      }
      return;
    }
    // The native Windows plugin owns the snapshot of the user's original
    // WinINet settings.  Keep asking it to restore even when the Dart flag was
    // lost during an interrupted start/close; StopProxy is idempotent and is a
    // no-op when the plugin has no active snapshot.  Other platforms retain
    // their previous ownership guard because their stop implementations do
    // not have the same native session state.
    if (!_proxyOwned && !Platform.isWindows) return;
    if (!await _proxy.stopProxy()) {
      throw const CoreException(
        'system_proxy',
        'Unable to restore the system proxy',
      );
    }
    _proxyOwned = false;
  }

  @override
  Future<void> stop() async {
    await setSystemProxy(false, const {});
    if (_rpc != null) await invoke('stopListener');
    await _recoverStaleProxy();
  }

  Future<void> _recoverStaleProxy() async {
    final port = _proxyPort;
    if (port != null && !await _proxy.recoverStaleProxy(port)) {
      throw const CoreException('system_proxy', '无法清理残留的系统代理，请检查系统网络代理设置后重试。');
    }
  }

  @override
  Future<void> close() async {
    _closing = true;
    cancelPendingStart();
    Object? failure;
    try {
      await setSystemProxy(false, const {});
    } catch (e) {
      failure = e;
    }
    try {
      if (_rpc != null) await invoke('shutdown');
    } catch (_) {
      /* A crashed process cannot acknowledge shutdown. */
    }
    await _rpc?.close();
    await _server?.close();
    await _subscription?.cancel();
    await _rpcEvents?.cancel();
    final helper = _helper;
    if (helper != null && _session != null) {
      try {
        await helper.stop(_session!);
        helper.close();
        _helper = null;
      } catch (e) {
        failure ??= e;
      }
    }
    final process = _process;
    if (process != null) {
      try {
        await process.exitCode.timeout(const Duration(seconds: 4));
      } on TimeoutException {
        process.kill();
        try {
          await process.exitCode.timeout(const Duration(seconds: 2));
        } on TimeoutException {
          failure ??= const CoreException(
            'process_exit',
            'Owned core process did not exit',
          );
        }
      }
    }
    try {
      await _recoverStaleProxy();
    } catch (e) {
      failure ??= e;
    }
    _rpc = null;
    _server = null;
    if (failure == null) {
      _process = null;
      await _events.close();
    }
    if (failure != null) throw failure;
  }
}

class AndroidCoreRuntime implements CoreRuntime {
  static const _service = MethodChannel('com.cloudrift.dclash/service');
  static const _core = MethodChannel('com.cloudrift.dclash/core');
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  CoreRpc? _rpc;
  StreamSubscription<Map<String, dynamic>>? _rpcEvents;
  // The Android plugin outlives individual runtime instances.
  static int _nextRevision = 0;
  int _revision = 0;
  bool _wanted = false;
  Completer<void>? _startAbort;
  Future<void>? _stopOperation;
  static const _cancelled = CoreException(
    'cancelled',
    'Core start was superseded',
  );

  @override
  void cancelPendingStart() {
    if (_startAbort != null && _wanted) {
      // Teardown awaits the same operation and reports any stop failure.
      stop().ignore();
    }
  }

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;
  @override
  Future<void> open(String homeDirectory, Map<String, dynamic> fields) async {
    final rpc = _rpc = CoreRpc(
      homeDirectory: homeDirectory,
      send: (bytes) {
        unawaited(
          _core
              .invokeMethod<Uint8List>('invokeMethod', utf8.decode(bytes))
              .then((reply) {
                if (reply == null) {
                  throw const CoreException(
                    'empty_response',
                    'Android core returned no response',
                  );
                }
                return rpcReceive(reply);
              })
              .catchError((Object error, StackTrace stack) {
                _rpc?.fail(error, stack);
              }),
        );
      },
    );
    _rpcEvents = rpc.events.listen(_events.add);
    _service.setMethodCallHandler((call) async {
      if (call.method == 'event' && call.arguments is Uint8List) {
        await rpc.receive(call.arguments as Uint8List);
      }
      final details = call.arguments;
      final revision = details is Map ? details['revision'] : details;
      if (call.method == 'stopped' && _wanted && revision == _revision) {
        if (details is Map && details['requested'] == true) {
          _wanted = false;
          _events.add({'type': 'stopped'});
          return;
        }
        final failure = details is Map && details['code'] is String
            ? CoreException(
                details['code'] as String,
                details['message']?.toString() ?? 'Android listener failed',
              )
            : null;
        final abort = _startAbort;
        if (abort != null) {
          if (!abort.isCompleted) {
            abort.completeError(
              failure ??
                  const CoreException(
                    'vpn_permission',
                    'VPN permission was denied or the Android service could not start',
                  ),
            );
          }
          return;
        }
        _wanted = false;
        _events.add({
          'type': 'crash',
          if (failure != null) 'code': failure.code,
          'data': failure?.message ?? 'Android VPN service stopped',
        });
      }
    });
    final error = await _service.invokeMethod<String>('init');
    if (error != null && error.isNotEmpty) {
      throw CoreException('android_init', error);
    }
    var sdkInt = 0;
    try {
      sdkInt = await _service.invokeMethod<int>('getSdkInt') ?? 0;
    } on MissingPluginException {
      sdkInt = 0;
    }
    await invoke('initClash', {'home-dir': homeDirectory, 'version': sdkInt});
  }

  Future<void> rpcReceive(Uint8List bytes) async => _rpc?.receive(bytes);
  @override
  Future<dynamic> invoke(String method, [dynamic arguments]) {
    final rpc = _rpc;
    if (rpc == null) {
      throw const CoreException('not_ready', 'Android core is not connected');
    }
    return rpc.invoke(method, arguments);
  }

  @override
  Future<void> start(Map<String, dynamic> fields) async {
    final selectedMap = fields['selectedMap'] is Map
        ? {
            for (final entry in (fields['selectedMap'] as Map).entries)
              if (entry.key is String && entry.value is String)
                entry.key as String: entry.value as String,
          }
        : <String, String>{};
    final state = {
      'currentProfileName': fields['profileName'] ?? 'DClash',
      'setupParams': {
        'test-url': fields['testUrl'] ?? 'https://www.gstatic.com/generate_204',
        'selected-map': selectedMap,
      },
      'vpnOptions': {
        'enable': fields['tunEnabled'] == true,
        'port': fields['mixedPort'] ?? 7890,
        'ipv6': fields['ipv6'] == true,
        'dnsHijacking': true,
        'accessControlProps': {
          'enable': fields['accessControlEnabled'] == true,
          'mode': fields['accessControlMode'] ?? 'rejectSelected',
          'acceptList': fields['accessControlMode'] == 'acceptSelected'
              ? fields['accessControlPackages'] ?? <String>[]
              : <String>[],
          'rejectList': fields['accessControlMode'] == 'rejectSelected'
              ? fields['accessControlPackages'] ?? <String>[]
              : <String>[],
        },
        'allowBypass': fields['allowBypass'] == true,
        'systemProxy': fields['systemProxy'] == true,
        'bypassDomain': fields['bypassDomains'] ?? <String>[],
        'stack': fields['stack'] ?? 'mixed',
        'routeAddress': <String>[],
      },
    };
    final previous = _startAbort;
    if (previous != null && !previous.isCompleted) {
      previous.completeError(_cancelled);
    }
    final revision = _revision = ++_nextRevision;
    _stopOperation = null;
    _wanted = true;
    final abort = _startAbort = Completer<void>();
    try {
      await Future.any<void>([
        abort.future,
        _startService(state, revision),
      ]).timeout(
        const Duration(seconds: 60),
        onTimeout: () => throw const CoreException(
          'timeout',
          'Android service did not start',
        ),
      );
      if (!_wanted || revision != _revision) throw _cancelled;
    } catch (_) {
      if (revision == _revision) _wanted = false;
      rethrow;
    } finally {
      if (identical(_startAbort, abort)) _startAbort = null;
    }
  }

  Future<void> _startService(Map<String, dynamic> state, int revision) async {
    final syncError = await _service.invokeMethod<String>(
      'syncState',
      jsonEncode(state),
    );
    if (!_wanted || revision != _revision) throw _cancelled;
    if (syncError != null && syncError.isNotEmpty) {
      throw CoreException('android_state', syncError);
    }
    await _command(revision, start: true);
  }

  Future<void> _command(int revision, {required bool start}) async {
    final action = start ? 'start' : 'stop';
    final reply = await _service.invokeMethod<Object?>(action, revision);
    if (revision != _revision || start != _wanted) throw _cancelled;
    final abort = _startAbort;
    if (start && abort != null && abort.isCompleted) return abort.future;
    if (reply is Map && reply['revision'] == revision) {
      final code = reply['code'];
      if (code is String && code.isNotEmpty) {
        throw CoreException(
          code,
          reply['message']?.toString() ?? 'Android service failed to $action',
        );
      }
      if (reply[start ? 'started' : 'stopped'] == true && code == null) return;
    }
    if (reply != true) {
      throw CoreException(
        'android_$action',
        'Android service did not confirm $action',
      );
    }
    // Older hosts only acknowledged receipt. Never poll a structured reply.
    while (revision == _revision && start == _wanted) {
      final time = await _service.invokeMethod<int>('getRunTime');
      if (time != null && (start ? time > 0 : time == 0)) return;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    throw _cancelled;
  }

  @override
  Future<void> setSystemProxy(bool enabled, Map<String, dynamic> fields) async {
    throw const CoreException(
      'restart_required',
      'Android VPN settings require a service restart',
    );
  }

  @override
  Future<void> stop() => _stopOperation ??= _stopService();

  Future<void> _stopService() async {
    _wanted = false;
    final revision = _revision = ++_nextRevision;
    final abort = _startAbort;
    if (abort != null && !abort.isCompleted) abort.completeError(_cancelled);
    try {
      await _command(revision, start: false).timeout(
        const Duration(seconds: 10),
        onTimeout: () => throw const CoreException(
          'android_stop',
          'Android service did not stop',
        ),
      );
    } catch (_) {
      if (revision == _revision) {
        _revision = ++_nextRevision;
        _stopOperation = null;
      }
      rethrow;
    }
  }

  @override
  Future<void> close() async {
    _wanted = false;
    _revision = ++_nextRevision;
    final abort = _startAbort;
    if (abort != null && !abort.isCompleted) abort.completeError(_cancelled);
    _service.setMethodCallHandler(null);
    await _service.invokeMethod<bool>('shutdown');
    await _rpcEvents?.cancel();
    await _rpc?.close();
    _rpc = null;
    await _events.close();
  }
}
